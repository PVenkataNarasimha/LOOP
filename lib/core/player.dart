import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import 'device.dart';
import 'jam.dart';
import 'library.dart';
import 'models.dart';
import 'pc_link.dart';
import 'plugins.dart';

enum Repeat { off, all, one }

/// What Android's media session is told about the player.
///
/// Android keeps LOOP as a foreground service, with a wake lock, only while
/// this says "playing". So a song that is about to start ([starting]) counts as
/// playing, as does one a phone call has [interrupted], and the session never
/// reports idle while a queue exists: idle makes audio_service stop the service,
/// and a stopped service may not be started again from the background on
/// Android 12 and later.
({bool playing, AudioProcessingState state}) systemState({
  required bool audioPlaying,
  required bool starting,
  required bool interrupted,
  required bool resolving,
  required bool hasTrack,
  required bool failed,
  required ProcessingState audio,
}) => (
  playing: audioPlaying || starting || interrupted,
  state: resolving
      ? AudioProcessingState.loading
      : interrupted
      ? AudioProcessingState.buffering
      : switch (audio) {
          ProcessingState.idle =>
            !hasTrack
                ? AudioProcessingState.idle
                : failed
                ? AudioProcessingState.error
                : AudioProcessingState.ready,
          ProcessingState.loading => AudioProcessingState.loading,
          ProcessingState.buffering => AudioProcessingState.buffering,
          ProcessingState.ready => AudioProcessingState.ready,
          ProcessingState.completed => AudioProcessingState.completed,
        },
);

/// Owns the queue. Streams are resolved when a song starts, because links expire.
class LoopPlayer extends BaseAudioHandler with SeekHandler implements JamPlayer, PcPlayer {
  LoopPlayer(this.plugins, this.library) {
    _audio.playbackEventStream.listen((e) {
      if (e.processingState != ProcessingState.idle) _lastEvent = e;
      _publish();
    });
    // just_audio 0.10 reports a song that breaks midway only here.
    _audio.errorStream.listen(_onError);
    _audio.playingStream.listen((on) {
      _account();
      if (on) {
        _starting = false;
        _endInterruption();
        _startClock();
      }
      _publish();
      _bump.value++;
    });
    _audio.processingStateStream.listen((s) {
      if (s == ProcessingState.completed && !resolving.value) _finished();
      _watchStall(s);
    });
    // Keeps the saved position fresh in case Android ends the app while playing.
    Timer.periodic(const Duration(seconds: 30), (_) {
      if (!_audio.playing) return;
      _saveSoon();
      _account();
      _startClock();
    });
  }

  /// True from the moment a song should start until its audio plays, while the
  /// next link is fetched. See [systemState].
  bool _starting = false;

  // ---- Calls and other apps' sound ----------------------------------------------

  /// Set while a call, voice message or navigation prompt has paused the music
  /// for a moment; the music goes on when it ends. See [systemState].
  Timer? _interruption;

  /// How long that may last. Android keeps LOOP awake meanwhile, so an app that
  /// never gives the sound back must not hold it forever.
  static const interruptionLimit = Duration(minutes: 30);

  void _endInterruption() {
    _interruption?.cancel();
    _interruption = null;
  }

  void _onInterruption(AudioInterruptionEvent e) {
    // Android lowers the volume by itself.
    if (e.type == AudioInterruptionType.duck) return;
    if (!e.begin) {
      if (_interruption == null || e.type != AudioInterruptionType.pause) return;
      if (_remote != null) {
        _audio.play();
      } else {
        play();
      }
      return;
    }
    if (!_audio.playing && !_starting) {
      // Another app took the sound for good while a call had paused LOOP.
      if (e.type == AudioInterruptionType.unknown) _endInterruption();
    } else if (e.type == AudioInterruptionType.pause) {
      _interruption ??= Timer(interruptionLimit, () {
        _interruption = null;
        _publish();
      });
    }
    // Not [pause]: a LAN guest pauses only this phone.
    _starting = false;
    _audio.pause();
    _publish();
  }

  /// Where a restored song resumes; used until it is loaded.
  Duration _resumeAt = Duration.zero;

  final PluginManager plugins;
  final Library library;

  /// The saved file of a song, when it was downloaded; set by the app.
  String? Function(Track)? offlineFile;

  /// Songs to add when the queue runs out, and whether to add them; set by
  /// the app from the recommendation settings.
  Future<List<Track>> Function(Track current, List<Track> queue, {int want, bool radio})? suggest;
  bool Function() autoQueue = () => false;

  // ---- Recovery ---------------------------------------------------------------

  /// Where the song playing now comes from, when that is not its own source:
  /// "Downloaded", or the name of a source standing in for a broken one.
  final playingFrom = ValueNotifier<String?>(null);

  /// The last event before a song broke. The error's own event carries an old
  /// position (just_audio on Android), so [_onError] works it out from this.
  PlaybackEvent? _lastEvent;

  /// What has been tried for the song that is failing.
  _Recovery? _rec;

  /// Songs found in another source after their own failed, by original id.
  /// Kept for the session, so the queue does not search again.
  final Map<String, Track> _standIns = {};

  Timer? _stall;

  /// A stream that keeps loading or buffering this long is treated as broken.
  static const stallLimit = Duration(seconds: 25);

  void _watchStall(ProcessingState s) {
    final waiting = s == ProcessingState.loading || s == ProcessingState.buffering;
    if (!waiting || resolving.value || !(_audio.playing || _starting)) {
      _stall?.cancel();
      _stall = null;
      return;
    }
    final gen = _generation;
    _stall ??= Timer(stallLimit, () {
      _stall = null;
      final now = _audio.processingState;
      if (gen != _generation || resolving.value) return;
      if (now == ProcessingState.loading || now == ProcessingState.buffering) {
        _onError(TimeoutException('The song stopped loading'));
      }
    });
  }

  /// Android's equalizer, applied to everything LOOP plays.
  final equalizer = AndroidEqualizer();
  late final _audio = AudioPlayer(
    useProxyForRequestHeaders: false,
    handleInterruptions: false, // See [_onInterruption].
    audioPipeline: AudioPipeline(androidAudioEffects: [equalizer]),
  );

  /// Android's id for LOOP's audio output, used by the visualizer.
  Stream<int?> get audioSessionId => _audio.androidAudioSessionIdStream;

  // ---- Listening time ---------------------------------------------------------

  DateTime? _since;
  Track? _sinceTrack;

  /// Time heard of the song playing now, and whether it was counted as a play.
  Duration _heard = Duration.zero;
  bool _counted = false;
  Timer? _countTimer;

  /// Starts timing the song that is playing now.
  void _startClock() {
    _countTimer?.cancel();
    if (!_audio.playing || !_loaded || _remote != null && _audio.volume == 0) return;
    _since = DateTime.now();
    _sinceTrack = current.value;
    // Checks again when 30 seconds will have been heard.
    if (!_counted) {
      final left = const Duration(seconds: 30) - _heard;
      _countTimer = Timer(
        left < const Duration(seconds: 1) ? const Duration(seconds: 1) : left,
        () {
          _account();
          _startClock();
        },
      );
    }
  }

  /// Adds the time since [_startClock] to the song's listening time, and
  /// counts a play once [heardEnough] of it was heard.
  void _account() {
    final since = _since, t = _sinceTrack;
    _since = null;
    _sinceTrack = null;
    if (since == null || t == null) return;
    final d = DateTime.now().difference(since);
    if (t.id == current.value?.id) {
      _heard += d;
      if (!_counted && heardEnough(_heard, _audio.duration ?? _length(t))) {
        _counted = true;
        library.addPlay(t, since);
      }
    }
    library.addListened(t, d, since);
  }

  Duration? _length(Track t) => t.durationMs == null ? null : Duration(milliseconds: t.durationMs!);

  /// Called before moving away from the song playing now: a song left early
  /// counts as skipped, which recommendations take into account.
  void _leaving() {
    final t = current.value;
    if (t == null || !_loaded || _remote != null) return;
    _account();
    if (!_counted && _heard > const Duration(seconds: 1)) library.addSkip(t, _heard);
    if (_audio.playing) _startClock();
  }

  final current = ValueNotifier<Track?>(null);
  final resolving = ValueNotifier<bool>(false);
  final error = ValueNotifier<String?>(null);
  final repeat = ValueNotifier<Repeat>(Repeat.off);
  final shuffled = ValueNotifier<bool>(false);
  final tracks = ValueNotifier<List<Track>>([]);
  int index = -1;
  int _generation = 0;
  int _failures = 0;
  List<Track> _ordered = [];
  final _bump = ValueNotifier<int>(0);
  String? _loadedId;

  // ---- Sleep timer ----------------------------------------------------------

  final sleepAt = ValueNotifier<DateTime?>(null);
  Timer? _sleep;

  /// Leaves the LAN session, so a guest can sleep without pausing everyone.
  void Function()? leaveLan;

  /// True when music should pause as soon as the current song ends.
  final sleepAtEnd = ValueNotifier<bool>(false);

  /// Pauses when the current song ends, instead of after a set time.
  void sleepAfterSong() {
    sleepFor(Duration.zero);
    sleepAtEnd.value = true;
  }

  /// Pauses this phone after [d]; zero turns the timer off.
  void sleepFor(Duration d) {
    _sleep?.cancel();
    sleepAtEnd.value = false;
    if (d <= Duration.zero) {
      sleepAt.value = null;
      return;
    }
    sleepAt.value = DateTime.now().add(d);
    _sleep = Timer(d, () {
      sleepAt.value = null;
      if (_remote != null) leaveLan?.call();
      _endInterruption(); // Sleep during a call: do not start again after it.
      _starting = false;
      _audio.pause();
      _publish();
    });
  }

  // ---- Messages -------------------------------------------------------------

  /// Short messages for the screen; the number makes repeats count as new.
  final notice = ValueNotifier<(int, String)>((0, ''));
  void _say(String text) => notice.value = (notice.value.$1 + 1, text);

  /// Shows a short message on screen.
  void say(String text) => _say(text);

  String? _localName;
  @override
  set localName(String? name) => _localName = name;
  Track _mine(Track t) => t.by == null && _localName != null ? t.addedBy(_localName) : t;
  void _sayAdded(Track t) => _say(
    t.by != null && t.by != _localName ? '${t.by} added ${t.title}' : 'Added to queue: ${t.title}',
  );

  // ---- Jam -------------------------------------------------------------------

  void Function(String op, Json data)? _remote;

  /// Sends a button press to the Jam host; false when not a guest.
  bool _sent(String op, [Json data = const {}]) {
    final send = _remote;
    if (send == null) return false;
    send(op, data);
    return true;
  }

  @override
  set remote(void Function(String op, Json data)? send) {
    _remote = send;
    if (send == null) _ordered = List.of(tracks.value);
  }

  @override
  List<Track> get jamQueue => tracks.value;
  @override
  int get jamIndex => index;
  @override
  bool get jamPlaying => _audio.playing && !resolving.value;
  @override
  int get positionMs => resolving.value ? 0 : _audio.position.inMilliseconds;
  @override
  late final Listenable changes = Listenable.merge([current, tracks, resolving, _bump]);
  @override
  void mute(bool value) => _audio.setVolume(value ? 0 : 1);

  @override
  void run(String op, Json data) {
    switch (op) {
      case 'add':
        addLast(data['track'] as Track);
      case 'addNext':
        addNext(data['track'] as Track);
      case 'jump':
        jumpTo(data['index'] as int);
      case 'remove':
        removeAt(data['index'] as int);
      case 'seek':
        seek(Duration(milliseconds: data['ms'] as int));
      case 'play':
        play();
      case 'pause':
        pause();
      case 'next':
        skipToNext();
      case 'previous':
        skipToPrevious();
    }
  }

  @override
  void follow(List<Track>? list, int i, bool playing, int ms) {
    if (list != null) tracks.value = List.of(list);
    if (i < 0 || i >= tracks.value.length) return;
    final t = tracks.value[i];
    index = i;
    if (current.value?.id != t.id) {
      _start(
        i,
        at: Duration(milliseconds: ms),
        autoplay: playing,
      );
      return;
    }
    if (resolving.value || _loadedId != t.id) return;
    if (playing != _audio.playing) playing ? _audio.play() : _audio.pause();
    if ((_audio.position.inMilliseconds - ms).abs() > 1200) {
      _audio.seek(Duration(milliseconds: ms));
    }
  }

  Stream<bool> get playing => _audio.playingStream;
  bool get isPlaying => _audio.playing;
  Duration get position => _loaded ? _audio.position : _resumeAt;
  bool get _loaded => _loadedId != null && _loadedId == current.value?.id;
  Duration get duration =>
      _audio.duration ?? Duration(milliseconds: current.value?.durationMs ?? 0);
  late final Stream<Duration> positions = _audio
      .createPositionStream(
        steps: 4000,
        minPeriod: const Duration(milliseconds: 60),
        maxPeriod: const Duration(milliseconds: 120),
      )
      .asBroadcastStream();

  final Map<Duration, Stream<Duration>> _every = {};

  /// Position about once per [period]; for small progress lines that need no more.
  Stream<Duration> positionEvery(Duration period) => _every[period] ??= _audio
      .createPositionStream(steps: 1000, minPeriod: period, maxPeriod: period)
      .asBroadcastStream();

  Future<void> setup() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
    session.interruptionEventStream.listen(_onInterruption);
    session.becomingNoisyEventStream.listen((_) {
      _endInterruption();
      _starting = false;
      _audio.pause();
      _publish();
    });
    final dir = await getApplicationSupportDirectory();
    _sessionFile = File('${dir.path}/session.json');
    await _restore();
  }

  // ---- Saved session ----------------------------------------------------------

  File? _sessionFile;
  Timer? _saveTimer;

  /// Saves at most every two seconds, however often things change.
  void _saveSoon() => _saveTimer ??= Timer(const Duration(seconds: 2), () {
    _saveTimer = null;
    _save();
  });

  /// Saves the queue and place, so the app reopens where it was.
  Future<void> _save() async {
    final f = _sessionFile;
    // A LAN guest's queue belongs to the host.
    if (f == null || _remote != null || index < 0 || tracks.value.isEmpty) return;
    try {
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(
        jsonEncode(
          sessionJson(
            tracks: tracks.value,
            ordered: _ordered,
            index: index,
            position: position,
            shuffled: shuffled.value,
            repeat: repeat.value,
          ),
        ),
      );
      await tmp.rename(f.path);
    } catch (e) {
      debugPrint('LOOP: could not save the queue: $e');
    }
  }

  /// Puts back the saved queue without playing; [play] loads it.
  Future<void> _restore() async {
    final f = _sessionFile;
    if (f == null || !await f.exists()) return;
    try {
      final s = readSession(jsonDecode(await f.readAsString()) as Json);
      if (s == null) return;
      tracks.value = s.tracks;
      _ordered = s.ordered;
      index = s.index;
      shuffled.value = s.shuffled;
      repeat.value = s.repeat;
      _resumeAt = s.position;
      current.value = s.tracks[s.index];
      mediaItem.add(_item(s.tracks[s.index]));
      _publish();
    } catch (e) {
      debugPrint('LOOP: saved queue ignored: $e');
    }
  }

  MediaItem _item(Track t) => MediaItem(
    id: t.id,
    title: t.title,
    artist: t.artist,
    album: t.album,
    artUri: artUri(t.art),
    duration: t.durationMs == null ? null : Duration(milliseconds: t.durationMs!),
  );

  Future<void> playAll(List<Track> list, [int start = 0]) => _playAll(list, start);

  Future<void> _playAll(List<Track> list, int start, {bool radio = false}) async {
    if (list.isEmpty) return;
    if (_sent('add', {'track': shareTrack(list[start])})) {
      _say('Added to the LAN queue: ${list[start].title}');
      return;
    }
    _leaving();
    _rec = null;
    list = list.map(_mine).toList();
    _radio = radio;
    _removed = {};
    _suggested = {};
    _ordered = List.of(list);
    shuffled.value = false;
    tracks.value = List.of(list);
    _failures = 0;
    await _start(start);
  }

  /// Plays a queue handed over by LOOP for Windows, from where it was there.
  @override
  Future<void> resume(List<Track> list, int start, int ms) async {
    if (list.isEmpty || start < 0 || start >= list.length) return;
    _leaving();
    _rec = null;
    list = list.map(_mine).toList();
    _radio = false;
    _removed = {};
    _suggested = {};
    _ordered = List.of(list);
    shuffled.value = false;
    tracks.value = List.of(list);
    _failures = 0;
    await _start(start, at: Duration(milliseconds: ms));
  }

  /// Plays one song, then fills the queue with similar ones.
  Future<void> playWithRadio(Track t) async {
    await _playAll([t], 0, radio: true);
    if (_remote != null) return;
    // Starting the song usually fills the queue: see [_keepGoing]. That does
    // not happen while repeat is on, or while songs for the queue before this
    // one were still being found.
    if (_extension case final running?) await running;
    final now = current.value;
    if (_extension != null || !_radio || now == null || now.id != tracks.value.first.id) return;
    if (tracks.value.length > 1) return;
    await (_extension = _extend(now).whenComplete(() => _extension = null));
  }

  /// True while the queue came from radio, so it keeps itself going.
  bool _radio = false;

  /// Songs taken out of this queue by hand, by [songKey]: not suggested for
  /// it again.
  var _removed = <String>{};

  /// Songs LOOP added to this queue by itself, by [songKey].
  var _suggested = <String>{};

  /// Takes [t] out of what is still to come, if LOOP put it there by itself.
  /// Returns what puts it back, or null when there was nothing to take out.
  VoidCallback? dropSuggestion(Track t) {
    final key = songKey(t);
    if (_remote != null || !_suggested.contains(key)) return null;
    final i = tracks.value.indexWhere((q) => songKey(q) == key, index + 1);
    if (i < 0) return null;
    final song = tracks.value[i];
    final ordered = _ordered.indexOf(song);
    removeAt(i);
    final queue = _removed;
    return () {
      // Another queue may have started since.
      if (!identical(queue, _removed) || !queue.remove(key)) return;
      tracks.value = List.of(tracks.value)..insert(i.clamp(index + 1, tracks.value.length), song);
      _ordered.insert(ordered.clamp(0, _ordered.length), song);
      _publish();
    };
  }

  /// Adds [more] to the end of the queue, leaving out songs already in it
  /// (by id, or the same song from another source) and songs taken out of it.
  void _append(List<Track> more) => appendSuggestions(more);

  @visibleForTesting
  void appendSuggestions(List<Track> more) {
    final have = {for (final q in tracks.value) q.id};
    final songs = SongSet(tracks.value);
    final extra = more
        .where((m) => !_removed.contains(songKey(m)) && have.add(m.id) && songs.add(m))
        .map(_mine)
        .toList();
    if (extra.isEmpty) return;
    _suggested.addAll(extra.map(songKey));
    library.addOffered(extra);
    tracks.value = [...tracks.value, ...extra];
    _ordered = [..._ordered, ...extra];
    _publish();
  }

  /// When the queue is nearly finished, adds songs like the one playing:
  /// always for a radio queue, otherwise when recommendations are turned on.
  /// Nothing is added while a song or the whole queue repeats.
  Future<void> _keepGoing() {
    if (_extension case final running?) return running;
    if (_remote != null || repeat.value != Repeat.off) return Future.value();
    if (!_radio && !(autoQueue() && suggest != null)) return Future.value();
    if (index < tracks.value.length - 2) return Future.value();
    final now = current.value;
    if (now == null) return Future.value();
    return _extension = _extend(now).whenComplete(() => _extension = null);
  }

  /// Finding more songs; skipping at the end of the queue waits for it.
  Future<void>? _extension;

  Future<void> _extend(Track now) async {
    try {
      final queue = tracks.value;
      final want = !_radio
          ? 10
          : queue.length == 1
          ? 30
          : 20;
      final more = suggest == null
          ? await plugins.radio(now, want: want)
          : await suggest!(now, queue, want: want, radio: _radio);
      // The queue may have changed while suggestions were found.
      if (current.value?.id == now.id) _append(more);
    } catch (e) {
      debugPrint('LOOP: no songs to add to the queue: $e');
    }
  }

  void addNext(Track t) {
    if (_sent('addNext', {'track': shareTrack(t)})) {
      _say('Added to the LAN queue: ${t.title}');
      return;
    }
    t = _mine(t);
    if (current.value == null) {
      playAll([t]);
      return;
    }
    _sayAdded(t);
    tracks.value = List.of(tracks.value)..insert(index + 1, t);
    _ordered.add(t);
    _publish();
  }

  void addLast(Track t) {
    if (_sent('add', {'track': shareTrack(t)})) {
      _say('Added to the LAN queue: ${t.title}');
      return;
    }
    t = _mine(t);
    if (current.value == null) {
      playAll([t]);
      return;
    }
    _sayAdded(t);
    tracks.value = [...tracks.value, t];
    _ordered.add(t);
    _publish();
  }

  void removeAt(int i) {
    if (i == index || i < 0 || i >= tracks.value.length) return;
    if (_sent('remove', {'id': tracks.value[i].id})) return;
    final removed = tracks.value[i];
    tracks.value = List.of(tracks.value)..removeAt(i);
    _ordered.remove(removed);
    _removed.add(songKey(removed));
    if (i < index) index--;
    _publish();
  }

  Future<void> jumpTo(int i) async {
    if (i < 0 || i >= tracks.value.length) return;
    if (_sent('jump', {'id': tracks.value[i].id})) return;
    if (i != index) _leaving();
    _failures = 0;
    _rec = null;
    await _start(i);
  }

  void toggleShuffle() {
    final now = current.value;
    // The host sets the order in a Jam.
    if (now == null || _remote != null) return;
    shuffled.value = !shuffled.value;
    if (shuffled.value) {
      final rest = List.of(tracks.value)..removeAt(index);
      rest.shuffle(Random());
      tracks.value = [now, ...rest];
      index = 0;
    } else {
      tracks.value = List.of(_ordered);
      index = max(0, tracks.value.indexWhere((t) => t.id == now.id));
    }
    _publish();
  }

  void cycleRepeat() =>
      repeat.value = Repeat.values[(repeat.value.index + 1) % Repeat.values.length];

  /// Loads song [i] and plays it when [autoplay]. [again] restarts the same
  /// song while recovering from a failure, keeping what was already tried.
  Future<void> _start(
    int i, {
    Duration at = Duration.zero,
    bool autoplay = true,
    bool again = false,
  }) async {
    if (i < 0 || i >= tracks.value.length) return;
    _account();
    final gen = ++_generation;
    final t = tracks.value[i];
    index = i;
    _loadedId = null;
    _resumeAt = at;
    _stall?.cancel();
    _stall = null;
    // Set before the pause below, so Android never sees a gap between songs.
    _starting = autoplay;
    if (!again) {
      _heard = Duration.zero;
      _counted = false;
      if (_rec?.id != t.id) _rec = null;
    }
    final rec = _rec ??= _Recovery(t.id);
    current.value = t;
    error.value = null;
    resolving.value = true;
    mediaItem.add(_item(t));
    _publish();
    try {
      await _audio.pause();
      final file = rec.noFile ? null : offlineFile?.call(t);
      rec.fromFile = false;
      if (t.isLocal) {
        playingFrom.value = null;
        await _audio
            .setFilePath(t.id.substring('local::'.length), initialPosition: at)
            .timeout(loadLimit);
      } else if (file != null) {
        // A downloaded song plays from its file, with or without internet.
        rec.fromFile = true;
        playingFrom.value = 'Downloaded';
        await _audio.setFilePath(file, initialPosition: at).timeout(loadLimit);
      } else {
        final stand = _standIns[t.id];
        final s = await plugins.stream(stand ?? t).timeout(resolveLimit);
        if (gen != _generation) return;
        playingFrom.value = stand == null ? null : plugins.nameOf(stand.source);
        await _audio
            .setUrl(s.url, headers: s.headers.isEmpty ? null : s.headers, initialPosition: at)
            .timeout(loadLimit);
      }
      if (gen != _generation) return;
      final d = _audio.duration;
      if (d != null) mediaItem.add(mediaItem.value!.copyWith(duration: d));
      _loadedId = t.id;
      resolving.value = false;
      _failures = 0;
      library.addRecent(t);
      // Play or pause pressed while the link was fetched decides this.
      if (_starting) unawaited(_audio.play());
      _publish();
      _saveSoon();
      unawaited(_keepGoing());
      if (t.art == null && !t.isLocal) unawaited(_findCover(t, gen));
    } catch (e) {
      if (gen != _generation || e is PlayerInterruptedException) return;
      await _recover(i, t, e, gen, at);
    }
  }

  /// A song that came without a cover gets the same song's cover from
  /// another source (checked title, artist and length by [PluginManager.artFor]),
  /// for the notification, lock screen and mini-player. Never a guess.
  Future<void> _findCover(Track t, int gen) async {
    final art = await plugins.artFor(t);
    if (art == null || gen != _generation || current.value?.id != t.id) return;
    mediaItem.add(mediaItem.value?.copyWith(artUri: artUri(art)));
  }

  /// How long a source may take to give a link, and the audio to load.
  static const resolveLimit = Duration(seconds: 30), loadLimit = Duration(seconds: 25);

  /// After song [i] failed: tries its source once more for a passing
  /// failure, then the same song from another enabled source (checked with
  /// [sameSong]), then moves on to the next song. Every step is limited, so
  /// a broken song never holds up the player.
  Future<void> _recover(int i, Track t, Object e, int gen, Duration at) async {
    final rec = _rec ??= _Recovery(t.id);
    final why = failureReason(e, t);
    debugPrint('LOOP: ${t.id} failed (${rec.steps}): $e');
    rec.steps++;
    // A saved file that does not play: use the source instead.
    if (rec.fromFile && !rec.noFile) {
      rec.noFile = true;
      return _start(i, at: at, autoplay: _starting, again: true);
    }
    // No connection: every other source and song would fail too, so wait for it
    // instead of using up the retries and stopping.
    if (!t.isLocal && _starting && await _waitOnline(gen)) {
      if (gen != _generation) return;
      return _start(i, at: at, autoplay: _starting, again: true);
    }
    if (gen != _generation) return;
    if (isTemporaryFailure(e) && rec.retries < 1) {
      rec.retries++;
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      if (gen != _generation) return;
      return _start(i, at: at, autoplay: _starting, again: true);
    }
    if (!t.isLocal && _remote == null && rec.lookups < 2) {
      rec.lookups++;
      rec.tried.add((_standIns[t.id] ?? t).source);
      Track? other;
      try {
        other = await plugins
            .alternative(t, exclude: rec.tried)
            .timeout(const Duration(seconds: 40));
      } catch (_) {
        other = null;
      }
      if (gen != _generation) return;
      if (other != null) {
        _standIns[t.id] = other;
        rec.tried.add(other.source);
        _say('Playing "${t.title}" from ${plugins.nameOf(other.source)}');
        return _start(i, at: at, autoplay: _starting, again: true);
      }
    }
    resolving.value = false;
    error.value = why;
    // Skip a broken song, but stop instead of racing through the queue.
    final skip = _starting && _remote == null && ++_failures < 4 && i + 1 < tracks.value.length;
    _say(skip ? 'Skipped "${t.title}": $why' : why);
    if (!skip) _starting = false;
    _publish();
    if (skip) {
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (gen == _generation) await _start(i + 1);
    }
  }

  /// How long music waits for a lost connection before it gives up.
  static const offlineLimit = Duration(minutes: 10);

  /// If the phone is offline, waits until it is back; true when it is.
  /// False when it was online all along, when paused meanwhile, or after
  /// [offlineLimit]. The session still says playing, so Android keeps LOOP awake.
  Future<bool> _waitOnline(int gen) async {
    Future<bool> offline() async => (await Device.network())?.online == false;
    if (!await offline()) return false;
    _say('No internet. The music continues when it is back');
    final end = DateTime.now().add(offlineLimit);
    while (gen == _generation && _starting && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (!await offline()) return _starting;
    }
    return false;
  }

  void _onError(Object e) {
    debugPrint('LOOP: playback error: $e');
    final t = current.value;
    if (resolving.value || t == null) return;
    final rec = _rec ??= _Recovery(t.id);
    final at = positionAt(_lastEvent, playing: _audio.playing, now: DateTime.now());
    // A long song may break more than once; it starts afresh once it got further.
    if (at - rec.brokeAt > const Duration(seconds: 30)) {
      rec
        ..midSong = 0
        ..retries = 0;
    }
    rec.brokeAt = at;
    // Most errors in the middle of a song are expired links: fetch a new one.
    if (rec.midSong < 2) {
      rec.midSong++;
      _start(index, at: at, autoplay: _audio.playing || _starting, again: true);
      return;
    }
    _starting = _audio.playing || _starting;
    _recover(index, t, e, _generation, at);
  }

  void _finished() {
    _account();
    if (current.value case final t? when _counted) library.addFinished(t);
    if (sleepAtEnd.value) {
      sleepAtEnd.value = false;
      if (_remote != null) {
        leaveLan?.call();
        _audio.pause();
      } else if (index + 1 < tracks.value.length) {
        _start(index + 1, autoplay: false);
      } else {
        _audio.pause();
        _audio.seek(Duration.zero);
      }
      return;
    }
    if (_remote != null) return; // The host moves on.
    if (repeat.value == Repeat.one) {
      // Each time round is its own play.
      _account();
      _heard = Duration.zero;
      _counted = false;
      _audio.seek(Duration.zero);
      _audio.play();
    } else {
      skipToNext();
    }
  }

  @override
  Future<void> play() async {
    if (_sent('play')) return;
    final t = current.value;
    if (t != null && !_loaded) {
      // A restored queue, or a song that failed: load it now.
      if (resolving.value) {
        _starting = true;
        _publish();
      } else {
        // Pressing play on a failed song tries everything again.
        _failures = 0;
        _rec = null;
        await _start(index, at: _resumeAt);
      }
      return;
    }
    unawaited(_audio.play());
  }

  @override
  Future<void> pause() async {
    _endInterruption();
    if (_sent('pause')) return;
    _starting = false;
    await _audio.pause();
    _publish();
    _saveSoon();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_sent('seek', {'ms': position.inMilliseconds})) return;
    if (!_loaded) {
      _resumeAt = position;
      _publish();
      _bump.value++;
      return;
    }
    await _audio.seek(position);
    _bump.value++;
    _saveSoon();
  }

  @override
  Future<void> skipToNext() async {
    if (_sent('next')) return;
    _leaving();
    _rec = null;
    if (index + 1 >= tracks.value.length && repeat.value == Repeat.off) {
      // The end of the queue: suggestions may still be on their way.
      await _keepGoing().timeout(const Duration(seconds: 15), onTimeout: () {});
    }
    if (index + 1 < tracks.value.length) {
      await _start(index + 1);
    } else if (repeat.value == Repeat.all && tracks.value.isNotEmpty) {
      await _start(0);
    } else {
      _starting = false;
      await _audio.pause();
      await _audio.seek(Duration.zero);
    }
  }

  @override
  Future<void> skipToPrevious() async {
    if (_sent('previous')) return;
    if (position > const Duration(seconds: 4) || index <= 0) {
      await seek(Duration.zero);
    } else {
      _leaving();
      _rec = null;
      await _start(index - 1);
    }
  }

  @override
  Future<void> stop() async {
    _generation++;
    _starting = false;
    _endInterruption();
    await _save();
    await _audio.stop();
    _holdWifi(false);
    await super.stop();
  }

  // ---- Android -----------------------------------------------------------------

  static const _power = MethodChannel('loop/power');
  bool _wifiHeld = false;

  /// Keeps Wi-Fi awake while streaming with the screen off, like ExoPlayer's
  /// network wake mode, which just_audio does not expose.
  void _holdWifi(bool want) {
    if (want == _wifiHeld) return;
    _wifiHeld = want;
    _power.invokeMethod<void>('wifiLock', want).catchError((Object e) {
      debugPrint('LOOP: Wi-Fi lock unavailable: $e');
    });
  }

  void _publish() {
    final s = systemState(
      audioPlaying: _audio.playing,
      starting: _starting,
      interrupted: _interruption != null,
      resolving: resolving.value,
      hasTrack: current.value != null,
      failed: error.value != null,
      audio: _audio.processingState,
    );
    _holdWifi(s.playing && !(current.value?.isLocal ?? true));
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          s.playing ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek, MediaAction.seekForward, MediaAction.seekBackward},
        androidCompactActionIndices: const [0, 1, 2],
        processingState: s.state,
        playing: s.playing,
        updatePosition: position,
        bufferedPosition: _audio.bufferedPosition,
        queueIndex: index < 0 ? null : index,
      ),
    );
    if (current.value != null) _saveSoon();
  }
}

/// How far a song had got at [now], going by its last event [e].
Duration positionAt(PlaybackEvent? e, {required bool playing, required DateTime now}) {
  if (e == null) return Duration.zero;
  if (!playing || e.processingState != ProcessingState.ready) return e.updatePosition;
  final at = e.updatePosition + now.difference(e.updateTime);
  final end = e.duration;
  return end != null && at > end ? end : at;
}

/// The saved queue, as written to session.json.
Json sessionJson({
  required List<Track> tracks,
  required List<Track> ordered,
  required int index,
  required Duration position,
  required bool shuffled,
  required Repeat repeat,
}) => {
  'version': 1,
  'tracks': [for (final t in tracks) t.toJson()],
  'ordered': [for (final t in ordered) t.toJson()],
  'index': index,
  'positionMs': position.inMilliseconds,
  'shuffled': shuffled,
  'repeat': repeat.name,
};

/// Reads [sessionJson]; null when it holds nothing playable.
({
  List<Track> tracks,
  List<Track> ordered,
  int index,
  Duration position,
  bool shuffled,
  Repeat repeat,
})?
readSession(Json j) {
  List<Track> read(Object? l) => [
    for (final t in (l as List?) ?? const []) Track.fromJson((t as Map).cast<String, dynamic>()),
  ];
  final tracks = read(j['tracks']);
  final index = j['index'];
  if (tracks.isEmpty || index is! int || index < 0 || index >= tracks.length) return null;
  final ordered = read(j['ordered']);
  final ms = j['positionMs'];
  return (
    tracks: tracks,
    ordered: ordered.isEmpty ? List.of(tracks) : ordered,
    index: index,
    position: Duration(milliseconds: ms is int && ms > 0 ? ms : 0),
    shuffled: j['shuffled'] == true,
    repeat: Repeat.values.asNameMap()[j['repeat']] ?? Repeat.off,
  );
}

/// What has been tried for one failing song.
class _Recovery {
  _Recovery(this.id);
  final String id;

  /// Sources tried so far, so none is asked twice.
  final Set<String> tried = {};
  int retries = 0, lookups = 0, midSong = 0, steps = 0;

  /// Where the song last broke off.
  Duration brokeAt = Duration.zero;

  /// Whether the failed attempt played a saved file, and whether to skip it.
  bool fromFile = false, noFile = false;
}

/// True for failures worth one more try with the same source: time-outs,
/// dropped connections and server errors, not "this song is not available".
bool isTemporaryFailure(Object e) {
  if (e is TimeoutException || e is SocketException || e is HttpException) return true;
  if (e is PlayerException) {
    // ExoPlayer's network trouble is 2000 to 2999, but just_audio reports
    // most of it on Android as 0 (ExoPlaybackException.TYPE_SOURCE).
    final c = e.code;
    return c == 0 || c >= 2000 && c < 3000;
  }
  final s = '$e'.toLowerCase();
  return s.contains('timed out') ||
      s.contains('timeout') ||
      s.contains('connection') ||
      s.contains('network') ||
      RegExp(r'\b5\d\d\b').hasMatch(s);
}

/// A short reason for the listener, from what went wrong with [t].
String failureReason(Object e, Track t) {
  if (e is TimeoutException) return '"${t.title}" took too long to load';
  if (e is SocketException) return 'No internet connection';
  if (e is PluginException) return '$e';
  if (e is PlayerException) {
    final c = e.code;
    if (c == 0 || c >= 2000 && c < 3000) return 'The connection failed while loading "${t.title}"';
    if (c >= 3000 && c < 5000) return 'The audio of "${t.title}" could not be read';
  }
  return 'Could not play "${t.title}"';
}

/// A cover's address for Android's media notification, which needs a URI.
Uri? artUri(String? art) {
  if (art == null || art.isEmpty) return null;
  if (art.startsWith('http')) return Uri.tryParse(art);
  return Uri.file(art);
}
