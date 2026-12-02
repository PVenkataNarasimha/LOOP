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

import 'jam.dart';
import 'library.dart';
import 'models.dart';
import 'plugins.dart';

enum Repeat { off, all, one }

/// What Android's media session is told about the player.
///
/// Android keeps LOOP as a foreground service, with a wake lock, only while
/// this says "playing". So a song that is about to start ([starting]) counts as
/// playing, and the session never reports idle while a queue exists: idle makes
/// audio_service stop the service, and a stopped service may not be started
/// again from the background on Android 12 and later.
({bool playing, AudioProcessingState state}) systemState({
  required bool audioPlaying,
  required bool starting,
  required bool resolving,
  required bool hasTrack,
  required bool failed,
  required ProcessingState audio,
}) => (
  playing: audioPlaying || starting,
  state: resolving
      ? AudioProcessingState.loading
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
class LoopPlayer extends BaseAudioHandler with SeekHandler implements JamPlayer {
  LoopPlayer(this.plugins, this.library) {
    _audio.playbackEventStream.listen((_) => _publish(), onError: (Object e, _) => _onError(e));
    _audio.playingStream.listen((on) {
      _account();
      if (on) {
        _starting = false;
        _startClock();
      }
      _publish();
      _bump.value++;
    });
    _audio.processingStateStream.listen((s) {
      if (s == ProcessingState.completed && !resolving.value) _finished();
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

  /// Where a restored song resumes; used until it is loaded.
  Duration _resumeAt = Duration.zero;

  final PluginManager plugins;
  final Library library;

  /// Android's equalizer, applied to everything LOOP plays.
  final equalizer = AndroidEqualizer();
  late final _audio = AudioPlayer(
    useProxyForRequestHeaders: false,
    audioPipeline: AudioPipeline(androidAudioEffects: [equalizer]),
  );

  /// Android's id for LOOP's audio output, used by the visualizer.
  Stream<int?> get audioSessionId => _audio.androidAudioSessionIdStream;

  // ---- Listening time ---------------------------------------------------------

  DateTime? _since;
  Track? _sinceTrack;

  /// Starts timing the song that is playing now.
  void _startClock() {
    if (!_audio.playing || !_loaded || _remote != null && _audio.volume == 0) return;
    _since = DateTime.now();
    _sinceTrack = current.value;
  }

  /// Adds the time since [_startClock] to the song's listening time.
  void _account() {
    final since = _since, t = _sinceTrack;
    _since = null;
    _sinceTrack = null;
    if (since != null && t != null) library.addListened(t, DateTime.now().difference(since), since);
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
  bool _retried = false;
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
      _audio.pause();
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
    artUri: t.art == null ? null : Uri.tryParse(t.art!),
    duration: t.durationMs == null ? null : Duration(milliseconds: t.durationMs!),
  );

  Future<void> playAll(List<Track> list, [int start = 0]) async {
    if (list.isEmpty) return;
    if (_sent('add', {'track': shareTrack(list[start])})) {
      _say('Added to the LAN queue: ${list[start].title}');
      return;
    }
    list = list.map(_mine).toList();
    _radio = false;
    _ordered = List.of(list);
    shuffled.value = false;
    tracks.value = List.of(list);
    _failures = 0;
    await _start(start);
  }

  /// Plays one song, then fills the queue with similar ones.
  Future<void> playWithRadio(Track t) async {
    await playAll([t]);
    if (_remote != null) return;
    _radio = true;
    try {
      final more = await plugins.radio(t);
      // Songs added meanwhile stay ahead of the similar ones.
      if (tracks.value.firstOrNull?.id == t.id && current.value?.id == t.id) _append(more);
    } catch (_) {
      // Radio is a bonus; the chosen song still plays.
    }
  }

  /// True while the queue came from radio, so it keeps itself going.
  bool _radio = false;
  bool _extending = false;

  void _append(List<Track> more) {
    final have = {for (final q in tracks.value) q.id};
    final extra = more.where((m) => have.add(m.id)).map(_mine).toList();
    if (extra.isEmpty) return;
    tracks.value = [...tracks.value, ...extra];
    _ordered = [..._ordered, ...extra];
    _publish();
  }

  /// Adds more similar songs when a radio queue is nearly finished.
  Future<void> _keepGoing() async {
    if (!_radio || _extending || _remote != null || repeat.value != Repeat.off) return;
    if (index < tracks.value.length - 3) return;
    _extending = true;
    try {
      final seed = tracks.value.last;
      _append(await plugins.radio(seed, want: 20));
    } catch (_) {
      // Try again at the next song.
    } finally {
      _extending = false;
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
    if (i < index) index--;
    _publish();
  }

  Future<void> jumpTo(int i) async {
    if (i < 0 || i >= tracks.value.length) return;
    if (_sent('jump', {'id': tracks.value[i].id})) return;
    _failures = 0;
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

  Future<void> _start(int i, {Duration at = Duration.zero, bool autoplay = true}) async {
    if (i < 0 || i >= tracks.value.length) return;
    _account();
    final gen = ++_generation;
    final t = tracks.value[i];
    index = i;
    _loadedId = null;
    _resumeAt = at;
    // Set before the pause below, so Android never sees a gap between songs.
    _starting = autoplay;
    if (at == Duration.zero) _retried = false;
    current.value = t;
    error.value = null;
    resolving.value = true;
    mediaItem.add(_item(t));
    _publish();
    try {
      await _audio.pause();
      if (t.isLocal) {
        await _audio.setFilePath(t.id.substring('local::'.length), initialPosition: at);
      } else {
        final s = await plugins.stream(t);
        if (gen != _generation) return;
        await _audio.setUrl(
          s.url,
          headers: s.headers.isEmpty ? null : s.headers,
          initialPosition: at,
        );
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
    } catch (e) {
      if (gen != _generation || e is PlayerInterruptedException) return;
      resolving.value = false;
      error.value = e is PluginException ? '$e' : 'Could not play "${t.title}"';
      debugPrint('LOOP: ${t.id} failed: $e');
      // Skip a broken song, but stop instead of racing through the queue.
      final skip = _starting && _remote == null && ++_failures < 3 && i + 1 < tracks.value.length;
      if (!skip) _starting = false;
      _publish();
      if (skip) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (gen == _generation) await _start(i + 1);
      }
    }
  }

  void _onError(Object e) {
    debugPrint('LOOP: playback error: $e');
    // Most mid-song errors are expired links: fetch a new one once.
    if (resolving.value || _retried || current.value == null) return;
    _retried = true;
    _start(index, at: _audio.position + const Duration(milliseconds: 1));
  }

  void _finished() {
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
        _failures = 0;
        await _start(index, at: _resumeAt);
      }
      return;
    }
    unawaited(_audio.play());
  }

  @override
  Future<void> pause() async {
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
      await _start(index - 1);
    }
  }

  @override
  Future<void> stop() async {
    _generation++;
    _starting = false;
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
