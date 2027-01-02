import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/library.dart';
import 'package:loop/core/models.dart';
import 'package:loop/core/plugins.dart';
import 'package:loop/core/recommend.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track song(String id, String title, String artist) =>
    Track(id: 'src::$id', title: title, artist: artist);

/// Answers radio from a table; songs missing from it fail, like a source
/// that is down.
class FakeSources extends PluginManager {
  FakeSources(this.answers) {
    loaded['src'] = 'content-resolver';
  }
  final Map<String, List<Track>> answers;
  final Map<String, Duration> slow = {};
  final asked = <String>[];

  @override
  Future<Track?> alternative(
    Track t, {
    Set<String> exclude = const {},
    bool Function(String source)? only,
  }) async => only!('src') ? copies[t.id] : null;
  final Map<String, Track> copies = {};

  @override
  Future<List<Track>> radio(Track t, {int want = 30, bool quick = false}) async {
    asked.add(quick ? '${t.title} (quick)' : t.title);
    if (slow[t.id] case final d?) await Future<void>.delayed(d);
    return answers[t.id] ?? (throw Exception('source down'));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime.now();
  final a = song('a', 'Now', 'Artist A');
  final b = song('b', 'Before', 'Artist B');
  final c = song('c', 'Earlier', 'Artist C');
  List<Track> some(String prefix, int n, [String? artist]) => [
    for (var i = 0; i < n; i++) song('$prefix$i', 'Song $prefix$i', artist ?? 'Artist $prefix$i'),
  ];
  void heard(Library l, Track t, Duration ago, [int count = 1]) =>
      l.plays[t.id] = PlayCount(t, count, now.subtract(ago));

  Future<Recommender> recommender(FakeSources sources, Library library) async {
    final r = Recommender(sources, library);
    await r.init();
    return r;
  }

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('songs heard lately', () {
    test('are the last two counted plays, newest first', () {
      final l = Library();
      heard(l, a, Duration.zero);
      heard(l, c, const Duration(minutes: 20));
      heard(l, b, const Duration(minutes: 5));
      heard(l, song('d', 'Oldest', 'Artist D'), const Duration(minutes: 40));
      expect(heardLately(l, now, besides: a).map((t) => t.title), ['Before', 'Earlier']);
    });

    test('leave out skipped songs and earlier sittings', () {
      final l = Library();
      heard(l, b, const Duration(minutes: 5));
      heard(l, c, const Duration(hours: 3));
      l.skips[songKey(b)] = 1;
      expect(heardLately(l, now, besides: a), isEmpty);
    });
  });

  group('blending', () {
    Taste taste(Iterable<String> artists, {Map<String, int> skips = const {}}) => Taste(
      artists: {for (final x in artists) x.toLowerCase(): 1},
      albums: {},
      recent: {},
      liked: {},
      skips: skips,
    );

    test('a song like several of the seeds comes first', () {
      final shared = song('s', 'Shared', 'Artist S');
      final out = taste([]).blend(
        [
          [...some('x', 4), shared],
          [...some('y', 4), shared],
        ],
        seeds: [a, b],
      );
      expect(out.first.title, 'Shared');
    });

    test('a source listing a song twice does not count as two seeds', () {
      final twice = song('t', 'Twice', 'Artist T');
      final out = taste([]).blend(
        [
          [...some('x', 4), twice, twice],
        ],
        seeds: [a],
      );
      expect(out.last.title, 'Twice');
    });

    test('3 in 10 are by new artists, spread out', () {
      final known = some('k', 20), fresh = some('f', 20);
      final out = taste(known.map((t) => t.artist)).blend(
        [
          [...fresh, ...known],
        ],
        seeds: [a],
      );
      expect(out.length, 10);
      final at = [
        for (final (i, t) in out.indexed)
          if (fresh.contains(t)) i,
      ];
      expect(at, [3, 6, 9]);
    });

    test('either kind fills in when the other runs short', () {
      final known = some('k', 12), fresh = some('f', 12);
      final t = taste(known.map((t) => t.artist));
      expect(t.blend([known], seeds: [a]).length, 10);
      expect(t.blend([fresh], seeds: [a]).length, 10);
      final two = t.blend(
        [
          [...known.take(2), ...fresh],
        ],
        seeds: [a],
      );
      expect(two.length, 10);
      expect(two.where(known.contains).length, 2);
    });

    test('the artist playing now is not a discovery', () {
      final same = some('s', 2, 'Artist A');
      final out = taste(['Artist K']).blend(
        [
          [...some('f', 8), ...same],
        ],
        seeds: [a],
      );
      expect(same, contains(out.first));
    });

    test('variety gives way only when there is nothing else', () {
      final mono = some('m', 10, 'Artist M');
      expect(taste([]).blend([mono], seeds: [a]).length, 10);
      final mixed = taste([]).blend(
        [
          [...mono, ...some('x', 10)],
        ],
        seeds: [a],
      );
      expect(mixed.where((t) => t.artist == 'Artist M').length, lessThanOrEqualTo(3));
    });

    test('never brings back seeds, queued songs or songs often skipped', () {
      final queued = song('q', 'Queued', 'Artist Q'), skipped = song('z', 'Bad', 'Artist Z');
      final out = taste([], skips: {songKey(skipped): 3}).blend(
        [
          [a, b, queued, skipped, song('ok', 'Fine', 'Artist O')],
        ],
        seeds: [a, b],
        exclude: {songKey(queued)},
      );
      expect(out.map((t) => t.title), ['Fine']);
    });
  });

  group('the queue', () {
    test('follows the song playing and the last two heard', () async {
      final l = Library();
      heard(l, b, const Duration(minutes: 5));
      heard(l, c, const Duration(minutes: 9));
      final s = FakeSources({a.id: some('x', 9), b.id: some('y', 9), c.id: some('z', 9)});
      final out = await (await recommender(s, l)).nextFor(a, [c, b, a]);
      expect(s.asked, ['Now (quick)', 'Before (quick)', 'Earlier (quick)']);
      expect(out.length, 10);
      for (final p in ['x', 'y', 'z']) {
        expect(out.any((t) => t.id.startsWith('src::$p')), isTrue, reason: p);
      }
    });

    test('searches further only when the quick answers are too few', () async {
      final l = Library();
      heard(l, b, const Duration(minutes: 5));
      final s = FakeSources({a.id: some('x', 3), b.id: some('y', 3)});
      await (await recommender(s, l)).nextFor(a, [a]);
      expect(s.asked, ['Now (quick)', 'Before (quick)', 'Now']);
    });

    test('one failing or slow request does not lose the others', () async {
      final l = Library();
      heard(l, b, const Duration(minutes: 5));
      heard(l, c, const Duration(minutes: 9));
      final s = FakeSources({b.id: some('y', 9), c.id: some('z', 9)});
      s.slow[c.id] = const Duration(milliseconds: 300);
      final r = (await recommender(s, l))..seedTimeout = const Duration(milliseconds: 50);
      final out = await r.nextFor(a, [a]);
      expect(out, isNotEmpty);
      expect(out.every((t) => t.id.startsWith('src::y')), isTrue);
    });

    test('reports the failure when every request fails', () async {
      final r = await recommender(FakeSources({}), Library());
      await expectLater(r.nextFor(a, [a]), throwsException);
    });

    test('a new radio ignores what played before it', () async {
      final l = Library();
      heard(l, b, const Duration(minutes: 5));
      heard(l, c, const Duration(minutes: 9));
      final s = FakeSources({a.id: some('x', 9), b.id: some('y', 9), c.id: some('z', 9)});
      final r = await recommender(s, l);
      await r.nextFor(a, [a], radio: true);
      expect(s.asked, ['Now']);
      // Later on it follows its own songs.
      r.forget();
      s.asked.clear();
      await r.nextFor(a, [b, a], radio: true);
      expect(s.asked, ['Now (quick)', 'Before (quick)']);
    });

    test('the same song with its artists in another order is added once', () async {
      final one = song('1', 'Zara Sa', 'Pritam, KK'), two = song('2', 'Zara Sa', 'KK, Pritam');
      final other = song('3', 'Zara Sa', 'Someone Else');
      final s = FakeSources({
        a.id: [one, two, other, song('4', 'Queued', 'KK, Pritam')],
      });
      final out = await (await recommender(
        s,
        Library(),
      )).nextFor(a, [a, song('5', 'Queued', 'Pritam, KK')]);
      expect(out, [one, other]);
    });

    test('a video is followed by songs like its music copy', () async {
      const video = Track(id: 'some.ytvideo::1', title: 'Now (Official Video)', artist: 'Artist A');
      final s = FakeSources({
        a.id: some('x', 12),
        video.id: [song('v', 'A film', 'Studio')],
      })..loaded['some.ytvideo'] = 'content-resolver';
      final r = await recommender(s, Library());
      expect((await r.nextFor(video, [video])).map((t) => t.title), ['A film']);
      s.copies[video.id] = a;
      final later = await recommender(s, Library());
      expect((await later.nextFor(video, [video])).every((t) => t.title != 'A film'), isTrue);
    });

    test('the slider decides how many artists are new', () async {
      final l = Library();
      final known = some('k', 20), fresh = some('f', 20);
      for (final t in known) {
        heard(l, t, const Duration(days: 2));
      }
      final s = FakeSources({
        a.id: [...known, ...fresh],
      });
      final r = await recommender(s, l);
      Future<int> news() async => (await r.nextFor(a, [a])).where(fresh.contains).length;
      expect(await news(), 3);
      await r.setDiscovery(0);
      expect(await news(), 0);
      await r.setDiscovery(0.6);
      expect(await news(), 6);
    });

    test('keeps the source order when listening history is off', () async {
      SharedPreferences.setMockInitialValues({'recs.personal': false});
      final l = Library();
      heard(l, b, const Duration(minutes: 5));
      final list = [...some('x', 5), ...some('same', 5, 'Artist A')];
      final s = FakeSources({a.id: list, b.id: some('y', 9)});
      final out = await (await recommender(s, l)).nextFor(a, [a, list[1]]);
      expect(out, [...list]..removeAt(1));
      expect(s.asked, ['Now']);
    });
  });
}
