import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/library.dart';
import 'package:loop/core/models.dart';
import 'package:loop/core/recommend.dart';

Track song(String id, String artist, {int? ms}) =>
    Track(id: 'src::$id', title: 'Song $id', artist: artist, durationMs: ms);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.now();
  const quick = Duration(seconds: 3), short = Duration(seconds: 20);
  Taste taste(Library l) => Taste.of(l, now);

  // A library that was not opened from a file is never saved.
  void check(String name, void Function(Library l) body) => test(name, () => body(Library()));

  check('a quick skip counts more than a short listen, a play clears both', (l) {
    final a = song('a', 'X'), b = song('b', 'Y'), c = song('c', 'Z');
    l
      ..addSkip(a, quick)
      ..addSkip(b, short);
    final t = taste(l);
    expect(t.score(a), lessThan(t.score(b)));
    expect(t.score(b), lessThan(t.score(c)));
    l
      ..addPlay(a, now)
      ..addPlay(b, now);
    expect(l.skips, isEmpty);
    expect(l.shortListens, isEmpty);
  });

  check('one skip never lowers an artist, several songs do, a play or like undoes it', (l) {
    final other = song('other', 'X');
    final start = taste(l).score(other);
    l
      ..addSkip(song('1', 'X'), quick)
      ..addSkip(song('1', 'X'), quick)
      ..addSkip(song('1', 'X'), quick);
    expect(taste(l).score(other), start, reason: 'the same song three times');
    l.addSkip(song('2', 'X'), quick);
    expect(taste(l).score(other), start);
    l.addSkip(song('3', 'X'), quick);
    expect(taste(l).score(other), lessThan(start));
    l.addPlay(song('4', 'X'), now);
    expect(taste(l).score(other), greaterThan(start));
    for (final i in ['1', '2', '3']) {
      l.addSkip(song(i, 'W'), quick);
    }
    expect(l.artistSkips['w'], hasLength(3));
    l.toggleLike(song('9', 'W'));
    expect(l.artistSkips['w'], isNull);
  });

  check('songs finished and replayed say more about an artist', (l) {
    final halfway = song('a', 'Halfway'), finished = song('b', 'Finished');
    final again = song('c', 'Again');
    l
      ..addPlay(halfway, now)
      ..addPlay(finished, now)
      ..addFinished(finished)
      ..addPlay(again, now.subtract(const Duration(hours: 1)))
      ..addPlay(again, now);
    final w = taste(l).artists;
    expect(w['finished'], greaterThan(w['halfway']!));
    expect(w['again'], greaterThan(2 * w['halfway']!));
    expect(l.plays[again.id]!.again, 1);
    // The next day it is simply played again.
    l.addPlay(finished, now.add(const Duration(days: 1)));
    expect(l.plays[finished.id]!.again, 0);
  });

  check('adding to a playlist counts like a like, an imported playlist does not', (l) {
    final picked = song('a', 'Picked'), liked = song('b', 'Liked');
    final p = Playlist('1', 'Mine', []);
    l
      ..playlists = [
        p,
        Playlist('2', 'Imported', [song('c', 'Imported')]),
      ]
      ..addTo(p, picked)
      ..toggleLike(liked);
    final w = taste(l).artists;
    expect(w['picked'], w['liked']);
    expect(w.containsKey('imported'), isFalse);
    l.removeFrom(p, picked);
    expect(taste(l).artists.containsKey('picked'), isFalse);
  });

  check('songs suggested again and again without being played fall behind', (l) {
    final a = song('a', 'X'), b = song('b', 'Y');
    l
      ..addOffered([a])
      ..addOffered([a]);
    expect(taste(l).score(a), taste(l).score(b));
    l.addOffered([a]);
    expect(taste(l).score(a), lessThan(taste(l).score(b)));
    l.addPlay(a, now);
    expect(l.offered, isEmpty);
  });

  check('new artists ease off while they are skipped, and come back', (l) {
    final songs = [for (var i = 0; i < 12; i++) song('$i', 'New $i')];
    l.addOffered(songs);
    for (final s in songs.take(3)) {
      l.addSkip(s, quick);
    }
    expect(l.openness(now), 1, reason: 'too few to tell');
    for (final s in songs.skip(3).take(3)) {
      l.addSkip(s, quick);
    }
    final low = l.openness(DateTime.now());
    expect(low, closeTo(0.3, 0.001));
    for (final s in songs.skip(6).take(5)) {
      l.addPlay(s);
    }
    expect(l.openness(DateTime.now()), greaterThan(low));
    // A week later it is forgotten.
    expect(l.openness(now.add(const Duration(days: 8))), 1);
    // Songs the listener chose, and artists they know, are no trial.
    final before = l.trials.length;
    l
      ..addSkip(song('chosen', 'Nobody'), quick)
      ..addSkip(songs[6], quick);
    expect(l.trials.length, before);
  });

  check('blocked songs are never suggested, from any source, until liked', (l) {
    final a = song('a', 'X, Y'), copy = Track(id: 'other::1', title: 'Song a', artist: 'Y, X');
    l.block(a);
    expect(l.isBlocked(copy), isTrue);
    expect(taste(l).rank([a, copy, song('b', 'X')]).map((t) => t.title), ['Song b']);
    l.toggleLike(copy);
    expect(l.isBlocked(a), isFalse);
  });

  check('a reset forgets what was learned and keeps the rest', (l) {
    final played = song('a', 'Played'), liked = song('b', 'Liked'), no = song('c', 'No');
    l
      ..addPlay(played, now)
      ..addListened(played, const Duration(minutes: 3), now)
      ..toggleLike(liked)
      ..addSkip(song('d', 'Z'), quick)
      ..block(no)
      ..resetTaste();
    expect(taste(l).artists.keys, ['liked']);
    expect(l.skips, isEmpty);
    expect(l.isBlocked(no), isTrue);
    final w = Wrapped(l.plays.values, l.months);
    expect((w.totalPlays, w.totalMs), (1, 180000));
    l.addPlay(played, now);
    expect(taste(l).artists['played'], greaterThan(0));
  });

  check('everything learned is saved, and older libraries load', (l) {
    final a = song('a', 'X'), b = song('b', 'Y');
    l
      ..addPlay(a, now)
      ..addPlay(a, now)
      ..addFinished(a)
      ..addSkip(b, quick)
      ..addSkip(song('c', 'Y'), short)
      ..addOffered([b])
      ..addTo(Playlist('1', 'P', []), a)
      ..block(b);
    final text = jsonEncode(l.toJson());
    final r = Library()..fromJson(jsonDecode(text) as Map<String, dynamic>);
    expect(jsonEncode(r.toJson()), text);
    expect((r.plays[a.id]!.done, r.plays[a.id]!.again), (1, 1));
    expect(r.artistSkips['y'], hasLength(2));
    expect(r.isBlocked(b), isTrue);

    final old = Library()
      ..fromJson({
        'liked': [a.toJson()],
        'plays': [
          {'track': a.toJson(), 'count': 3, 'last': now.millisecondsSinceEpoch, 'ms': 5},
        ],
        'skips': {'y|song b': 2},
      });
    expect((old.plays[a.id]!.learned, old.skips['y|song b']), (3, 2));
    expect([...old.blocked, ...old.trials, ...old.picked], isEmpty);
    old
      ..block(b)
      ..addSkip(b, quick)
      ..addOffered([b]);
  });

  test('video titles tell what is not a song', () {
    for (final t in ['Back-to-Back Comedy Scenes', 'Hit Songs | Songs Playlist', 'X - Trailer']) {
      expect(notASong(t), isTrue, reason: t);
    }
    for (final t in ['Maate Vinadhuga Full Video Song', 'Scenery', 'Snowman (Lyrics)']) {
      expect(notASong(t), isFalse, reason: t);
    }
  });

  test('a video and its song are the same song', () {
    const video = Track(
      id: 'v::1',
      title: 'Sia - Snowman [Official Video]',
      artist: 'Sia',
      durationMs: 262000,
    );
    final set = SongSet([video]);
    expect(
      set.contains(const Track(id: 'm::1', title: 'Snowman', artist: 'Sia', durationMs: 200000)),
      isTrue,
    );
    expect(set.contains(const Track(id: 'm::2', title: 'Snowman', artist: 'Other')), isFalse);
  });

  test('clips and compilations are not songs', () {
    final seed = song('s', 'X', ms: 200000);
    expect(songLength(song('a', 'X', ms: 20000), like: seed), isFalse);
    expect(songLength(song('a', 'X', ms: 3600000), like: seed), isFalse);
    expect(songLength(song('a', 'X', ms: 240000), like: seed), isTrue);
    expect(songLength(song('a', 'X'), like: seed), isTrue);
    expect(songLength(song('a', 'X', ms: 1500000), like: song('s', 'X', ms: 1600000)), isTrue);
  });
}
