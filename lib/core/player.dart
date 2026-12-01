import 'dart:async';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import 'library.dart';
import 'models.dart';
import 'plugins.dart';

enum Repeat { off, all, one }

/// Owns the queue. Streams are resolved when a song starts, because links expire.
class LoopPlayer extends BaseAudioHandler with SeekHandler {
  LoopPlayer(this.plugins, this.library) {
    _audio.playbackEventStream.listen((_) => _publish(), onError: (Object e, _) => _onError(e));
    _audio.playingStream.listen((_) => _publish());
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

  Stream<bool> get playing => _audio.playingStream;
  bool get isPlaying => _audio.playing;
  Duration get position => _audio.position;
  Duration get duration =>
      _audio.duration ?? Duration(milliseconds: current.value?.durationMs ?? 0);
  late final Stream<Duration> positions = _audio
      .createPositionStream(
          steps: 4000,
          minPeriod: const Duration(milliseconds: 60),
          maxPeriod: const Duration(milliseconds: 120))
      .asBroadcastStream();

  Future<void> setup() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
  }

  Future<void> playAll(List<Track> list, [int start = 0]) async {
    if (list.isEmpty) return;
    _ordered = List.of(list);
    shuffled.value = false;
    tracks.value = List.of(list);
    _failures = 0;
    await _start(start);
  }

  /// Plays one song, then fills the queue with similar ones.
  Future<void> playWithRadio(Track t) async {
    await playAll([t]);
    try {
      final more = await plugins.radio(t);
      if (tracks.value.length == 1 && current.value?.id == t.id) {
        tracks.value = [t, ...more.where((m) => m.id != t.id)];
        _ordered = List.of(tracks.value);
        _publish();
      }
    } catch (_) {
      // Radio is a bonus; the chosen song still plays.
    }
  }

  void addNext(Track t) {
    if (current.value == null) {
      playAll([t]);
      return;
    }
    tracks.value = List.of(tracks.value)..insert(index + 1, t);
    _ordered.add(t);
    _publish();
  }

  void addLast(Track t) {
    if (current.value == null) {
      playAll([t]);
      return;
    }
    tracks.value = [...tracks.value, t];
    _ordered.add(t);
    _publish();
  }

  void removeAt(int i) {
    if (i == index || i < 0 || i >= tracks.value.length) return;
    final removed = tracks.value[i];
    tracks.value = List.of(tracks.value)..removeAt(i);
    _ordered.remove(removed);
    if (i < index) index--;
    _publish();
  }

  Future<void> jumpTo(int i) {
    _failures = 0;
    return _start(i);
  }

  void toggleShuffle() {
    final now = current.value;
    if (now == null) return;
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

  Future<void> _start(int i, {Duration at = Duration.zero}) async {
    if (i < 0 || i >= tracks.value.length) return;
    final gen = ++_generation;
    final t = tracks.value[i];
    index = i;
    if (at == Duration.zero) _retried = false;
    current.value = t;
    error.value = null;
    resolving.value = true;
    mediaItem.add(MediaItem(
      id: t.id,
      title: t.title,
      artist: t.artist,
      album: t.album,
      artUri: t.art == null ? null : Uri.tryParse(t.art!),
      duration: t.durationMs == null ? null : Duration(milliseconds: t.durationMs!),
    ));
    _publish();
    try {
      await _audio.pause();
      if (t.isLocal) {
        await _audio.setFilePath(t.id.substring('local::'.length));
      } else {
        final s = await plugins.stream(t);
        if (gen != _generation) return;
        await _audio.setUrl(s.url,
            headers: s.headers.isEmpty ? null : s.headers, initialPosition: at);
      }
      if (gen != _generation) return;
      final d = _audio.duration;
      if (d != null) mediaItem.add(mediaItem.value!.copyWith(duration: d));
      resolving.value = false;
      _failures = 0;
      library.addRecent(t);
      unawaited(_audio.play());
    } catch (e) {
      if (gen != _generation || e is PlayerInterruptedException) return;
      resolving.value = false;
      error.value = e is PluginException ? '$e' : 'Could not play "${t.title}"';
      _publish();
      // Skip a broken song, but stop instead of racing through the queue.
      if (++_failures < 3 && i + 1 < tracks.value.length) {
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
    if (repeat.value == Repeat.one) {
      _audio.seek(Duration.zero);
      _audio.play();
    } else {
      skipToNext();
    }
  }

  @override
  Future<void> play() => _audio.play();
  @override
  Future<void> pause() => _audio.pause();
  @override
  Future<void> seek(Duration position) => _audio.seek(position);

  @override
  Future<void> skipToNext() async {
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
    playbackState.add(PlaybackState(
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
    ));
  }
}
