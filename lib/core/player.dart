import 'dart:async';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import 'jam.dart';
import 'library.dart';
import 'models.dart';
import 'plugins.dart';

enum Repeat { off, all, one }

/// Owns the queue. Streams are resolved when a song starts, because links expire.
class LoopPlayer extends BaseAudioHandler with SeekHandler implements JamPlayer {
  LoopPlayer(this.plugins, this.library) {
    _audio.playbackEventStream.listen((_) => _publish(), onError: (Object e, _) => _onError(e));
    _audio.playingStream.listen((_) {
      _publish();
      _bump.value++;
    });
    _audio.processingStateStream.listen((s) {
      if (s == ProcessingState.completed && !resolving.value) _finished();
    });
  }

  final PluginManager plugins;
  final Library library;
  final _audio = AudioPlayer(useProxyForRequestHeaders: false);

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

  /// Pauses this phone after [d]; zero turns the timer off.
  void sleepFor(Duration d) {
    _sleep?.cancel();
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
  Duration get position => _audio.position;
  Duration get duration =>
      _audio.duration ?? Duration(milliseconds: current.value?.durationMs ?? 0);
  late final Stream<Duration> positions = _audio
      .createPositionStream(
        steps: 4000,
        minPeriod: const Duration(milliseconds: 60),
        maxPeriod: const Duration(milliseconds: 120),
      )
      .asBroadcastStream();

  Future<void> setup() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
  }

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
    final gen = ++_generation;
    final t = tracks.value[i];
    index = i;
    _loadedId = null;
    if (at == Duration.zero) _retried = false;
    current.value = t;
    error.value = null;
    resolving.value = true;
    mediaItem.add(
      MediaItem(
        id: t.id,
        title: t.title,
        artist: t.artist,
        album: t.album,
        artUri: t.art == null ? null : Uri.tryParse(t.art!),
        duration: t.durationMs == null ? null : Duration(milliseconds: t.durationMs!),
      ),
    );
    _publish();
    try {
      await _audio.pause();
      if (t.isLocal) {
        await _audio.setFilePath(t.id.substring('local::'.length));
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
      if (autoplay) unawaited(_audio.play());
      unawaited(_keepGoing());
    } catch (e) {
      if (gen != _generation || e is PlayerInterruptedException) return;
      resolving.value = false;
      error.value = e is PluginException ? '$e' : 'Could not play "${t.title}"';
      _publish();
      // Skip a broken song, but stop instead of racing through the queue.
      if (_remote == null && ++_failures < 3 && i + 1 < tracks.value.length) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (gen == _generation) await _start(i + 1);
      }
    }
  }

  void _onError(Object e) {
    // Most mid-song errors are expired links: fetch a new one once.
    if (resolving.value || _retried || current.value == null) return;
    _retried = true;
    _start(index, at: _audio.position + const Duration(milliseconds: 1));
  }

  void _finished() {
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
    if (!_sent('play')) unawaited(_audio.play());
  }

  @override
  Future<void> pause() async {
    if (!_sent('pause')) await _audio.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_sent('seek', {'ms': position.inMilliseconds})) return;
    await _audio.seek(position);
    _bump.value++;
  }

  @override
  Future<void> skipToNext() async {
    if (_sent('next')) return;
    if (index + 1 < tracks.value.length) {
      await _start(index + 1);
    } else if (repeat.value == Repeat.all && tracks.value.isNotEmpty) {
      await _start(0);
    } else {
      await _audio.pause();
      await _audio.seek(Duration.zero);
    }
  }

  @override
  Future<void> skipToPrevious() async {
    if (_sent('previous')) return;
    if (_audio.position > const Duration(seconds: 4) || index <= 0) {
      await _audio.seek(Duration.zero);
    } else {
      await _start(index - 1);
    }
  }

  @override
  Future<void> stop() async {
    _generation++;
    await _audio.stop();
    await super.stop();
  }

  void _publish() {
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          _audio.playing ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek},
        androidCompactActionIndices: const [0, 1, 2],
        processingState: resolving.value
            ? AudioProcessingState.loading
            : switch (_audio.processingState) {
                ProcessingState.idle => AudioProcessingState.idle,
                ProcessingState.loading => AudioProcessingState.loading,
                ProcessingState.buffering => AudioProcessingState.buffering,
                ProcessingState.ready => AudioProcessingState.ready,
                ProcessingState.completed => AudioProcessingState.completed,
              },
        playing: _audio.playing,
        updatePosition: _audio.position,
        bufferedPosition: _audio.bufferedPosition,
        queueIndex: index < 0 ? null : index,
      ),
    );
  }
}
