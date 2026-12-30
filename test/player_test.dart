import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:loop/core/models.dart';
import 'package:loop/core/player.dart';

void main() {
  ({bool playing, AudioProcessingState state}) state({
    bool audioPlaying = false,
    bool starting = false,
    bool interrupted = false,
    bool resolving = false,
    bool hasTrack = true,
    bool failed = false,
    ProcessingState audio = ProcessingState.ready,
  }) => systemState(
    audioPlaying: audioPlaying,
    starting: starting,
    interrupted: interrupted,
    resolving: resolving,
    hasTrack: hasTrack,
    failed: failed,
    audio: audio,
  );

  group('Android media session state', () {
    test('stays playing while the next song is fetched', () {
      // The old song is paused and the next link is loading: Android must not
      // drop the foreground service here, or a locked phone goes quiet.
      final s = state(starting: true, resolving: true, audio: ProcessingState.idle);
      expect(s.playing, isTrue);
      expect(s.state, AudioProcessingState.loading);
    });

    test('a phone call does not cost the foreground service', () {
      // Android 12+ would refuse to give it back while the phone is locked.
      final s = state(interrupted: true);
      expect(s.playing, isTrue);
      expect(s.state, AudioProcessingState.buffering);
    });

    test('a paused song is not playing', () {
      expect(state().playing, isFalse);
      expect(state(audioPlaying: true).playing, isTrue);
    });

    test('never reports idle while a queue exists', () {
      // Idle makes audio_service stop the service.
      expect(state(audio: ProcessingState.idle).state, AudioProcessingState.ready);
      expect(state(audio: ProcessingState.idle, failed: true).state, AudioProcessingState.error);
      expect(state(audio: ProcessingState.idle, hasTrack: false).state, AudioProcessingState.idle);
    });
  });

  test('a song that breaks midway resumes where it was heard last', () {
    final t = DateTime(2026);
    PlaybackEvent event(ProcessingState s) => PlaybackEvent(
      processingState: s,
      updateTime: t,
      updatePosition: const Duration(seconds: 10),
      duration: const Duration(minutes: 4),
    );
    Duration at(ProcessingState s, int seconds, {bool playing = true}) => positionAt(
      event(s),
      playing: playing,
      now: t.add(Duration(seconds: seconds)),
    );
    expect(at(ProcessingState.ready, 92), const Duration(seconds: 102));
    expect(at(ProcessingState.buffering, 92), const Duration(seconds: 10));
    expect(at(ProcessingState.ready, 92, playing: false), const Duration(seconds: 10));
    expect(at(ProcessingState.ready, 900), const Duration(minutes: 4));
    expect(positionAt(null, playing: true, now: t), Duration.zero);
  });

  group('saved queue', () {
    final a = const Track(id: 'p::a', title: 'A'), b = const Track(id: 'p::b', title: 'B');

    test('round trips', () {
      final s = readSession(
        sessionJson(
          tracks: [b, a],
          ordered: [a, b],
          index: 1,
          position: const Duration(seconds: 42),
          shuffled: true,
          repeat: Repeat.all,
        ),
      )!;
      expect(s.tracks.map((t) => t.id), ['p::b', 'p::a']);
      expect(s.ordered.map((t) => t.id), ['p::a', 'p::b']);
      expect(
        (s.index, s.position, s.shuffled, s.repeat),
        (1, const Duration(seconds: 42), true, Repeat.all),
      );
    });

    test('ignores broken or empty files', () {
      expect(readSession({}), isNull);
      expect(readSession({'tracks': <dynamic>[], 'index': 0}), isNull);
      expect(
        readSession({
          'tracks': [a.toJson()],
          'index': 3,
        }),
        isNull,
      );
      final s = readSession({
        'tracks': [a.toJson()],
        'index': 0,
        'positionMs': -5,
        'repeat': 'nonsense',
      })!;
      expect((s.position, s.repeat, s.ordered.length), (Duration.zero, Repeat.off, 1));
    });
  });
}
