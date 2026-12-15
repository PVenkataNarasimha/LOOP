import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import 'library.dart';
import 'models.dart';
import 'plugins.dart';

/// What the listener likes, worked out on the phone from play counts,
/// listening time, likes and skips. Nothing leaves the phone.
class Taste {
  Taste({
    required this.artists,
    required this.albums,
    required this.recent,
    required this.liked,
    required this.skips,
  });

  /// Weight of each artist and album (lower case), recent listening counting more.
  final Map<String, double> artists, albums;

  /// Songs heard lately, by [songKey]; suggested again only after a while.
  final Set<String> recent;

  /// Liked songs by [songKey].
  final Set<String> liked;

  /// Early skips by [songKey].
  final Map<String, int> skips;

  factory Taste.of(Library library, DateTime now) {
    final artists = <String, double>{}, albums = <String, double>{};
    // A play a month ago counts half as much as one today.
    double decay(DateTime at) => pow(0.5, now.difference(at).inHours / (24 * 30)).toDouble();
    void add(Map<String, double> m, String? key, double w) {
      final k = key?.trim().toLowerCase();
      if (k == null || k.isEmpty || w <= 0) return;
      m[k] = (m[k] ?? 0) + w;
    }

    for (final c in mergedPlays(library.plays.values)) {
      // Long listens weigh more than many short ones.
      final minutes = c.ms / 60000;
      final w = (c.count + min(minutes / 4, c.count.toDouble())) * decay(c.last);
      add(artists, mainArtist(c.track), w);
      add(albums, c.track.album, w);
    }
    for (final t in library.liked) {
      add(artists, mainArtist(t), 3);
      add(albums, t.album, 1.5);
    }
    return Taste(
      artists: artists,
      albums: albums,
      recent: {for (final t in library.recent.take(25)) songKey(t)},
      liked: {for (final t in library.liked) songKey(t)},
      skips: Map.of(library.skips),
    );
  }

  bool get isEmpty => artists.isEmpty;

  /// Artists by weight, heaviest first.
  List<String> get topArtists =>
      (artists.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
          .map((e) => e.key)
          .toList();

  double _share(Map<String, double> m, String? key) {
    if (m.isEmpty || key == null) return 0;
    final top = m.values.reduce(max);
    return (m[key.trim().toLowerCase()] ?? 0) / top;
  }

  /// How well [t] suits the listener, near [seed] when one is given.
  double score(Track t, {Track? seed}) {
    final key = songKey(t);
    var s = 3 * _share(artists, mainArtist(t)) + _share(albums, t.album);
    if (seed != null) {
      final a = mainArtist(seed)?.toLowerCase();
      if (a != null && a.isNotEmpty && a == mainArtist(t)?.toLowerCase()) s += 1.5;
      if (seed.album != null && seed.album == t.album) s += 0.5;
    }
    if (liked.contains(key)) s += 1;
    if (recent.contains(key)) s -= 2.5;
    s -= 1.5 * (skips[key] ?? 0);
    return s;
  }

  /// [candidates] best first: one copy of each song, none in [exclude]
  /// (song keys), none skipped three times, and at most [perArtist] songs by
  /// one artist so the list does not repeat itself. Candidates that came
  /// first from the source keep a small head start, since the source ranked
  /// them as most similar.
  List<Track> rank(
    Iterable<Track> candidates, {
    Track? seed,
    Set<String> exclude = const {},
    int take = 20,
    int perArtist = 3,
  }) {
    final list = <(Track, double)>[];
    final seen = <String>{...exclude};
    if (seed != null) seen.add(songKey(seed));
    var i = 0;
    for (final t in candidates) {
      final key = songKey(t);
      if (!seen.add(key) || (skips[key] ?? 0) >= 3) continue;
      list.add((t, score(t, seed: seed) + 1 / (1 + i++ / 5)));
    }
    list.sort((a, b) => b.$2.compareTo(a.$2));
    final perCount = <String, int>{};
    final out = <Track>[];
    for (final (t, _) in list) {
      final a = (mainArtist(t) ?? '').toLowerCase();
      if ((perCount[a] = (perCount[a] ?? 0) + 1) > perArtist) continue;
      out.add(t);
      if (out.length >= take) break;
    }
    return out;
  }
}

/// Finds songs to suggest and to keep the queue going, from installed music
/// sources, ranked by [Taste]. Results are kept for a while so screens and
/// the queue do not ask the sources again and again.
class Recommender {
  Recommender(this.plugins, this.library);
  final PluginManager plugins;
  final Library library;
  SharedPreferences? _prefs;

  Future<void> init() async => _prefs = await SharedPreferences.getInstance();

  /// Adds suggested songs when the queue is about to run out.
  bool get autoQueue => _prefs?.getBool('recs.autoQueue') ?? true;

  /// Uses listening history to order suggestions; off gives the source's order.
  bool get personal => _prefs?.getBool('recs.personal') ?? true;

  Future<void> setAutoQueue(bool v) async => _prefs?.setBool('recs.autoQueue', v);
  Future<void> setPersonal(bool v) async {
    await _prefs?.setBool('recs.personal', v);
    _cache.clear();
  }

  Taste taste() => personal
      ? Taste.of(library, DateTime.now())
      : Taste(artists: {}, albums: {}, recent: {}, liked: {}, skips: {});

  final Map<String, (DateTime, List<Track>)> _cache = {};

  Future<List<Track>> _cached(String key, Future<List<Track>> Function() find) async {
    final hit = _cache[key];
    if (hit != null && DateTime.now().difference(hit.$1) < const Duration(minutes: 30)) {
      return hit.$2;
    }
    final found = await find();
    if (_cache.length > 30) _cache.remove(_cache.keys.first);
    _cache[key] = (DateTime.now(), found);
    return found;
  }

  bool _online(Track t) => plugins.loaded[t.source] == 'content-resolver';

  /// Songs like [seed]: the source's own similar songs, then more by the
  /// same artist, ranked for this listener.
  Future<List<Track>> similar(Track seed, {int want = 20, Set<String> exclude = const {}}) async {
    final found = await _cached('seed|${seed.id}', () async {
      if (_online(seed)) return plugins.radio(seed, want: 40);
      // A song on the phone: look for its artist in a music source.
      final artist = mainArtist(seed);
      final source = plugins.preferredSource;
      if (artist == null || artist.isEmpty || source == null) return const [];
      final r = await plugins.searchOne(source, artist, 'Track');
      return [for (final e in r.items) ?e.track];
    });
    return taste().rank(found, seed: seed, exclude: exclude, take: want);
  }

  /// A mix for the listener from their most played artists and liked songs.
  /// Empty while there is no listening history.
  Future<List<Track>> forYou({int want = 20}) async {
    final t = taste();
    final seeds = <Track>[];
    final keys = <String>{};
    // The most played song of each of the top artists, then recent likes.
    final byArtist = <String, PlayCount>{};
    for (final c in mergedPlays(library.plays.values)) {
      if (!_online(c.track)) continue;
      final a = (mainArtist(c.track) ?? '').toLowerCase();
      if (byArtist[a] == null || c.count > byArtist[a]!.count) byArtist[a] = c;
    }
    for (final a in t.topArtists.take(3)) {
      if (byArtist[a] case final c? when keys.add(songKey(c.track))) seeds.add(c.track);
    }
    for (final l in library.liked.where(_online).take(2)) {
      if (keys.add(songKey(l))) seeds.add(l);
    }
    if (seeds.isEmpty) return const [];
    final pool = <Track>[];
    for (final s in seeds) {
      try {
        pool.addAll(await _cached('seed|${s.id}', () => plugins.radio(s, want: 25)));
      } catch (_) {
        // One source failing leaves the others.
      }
    }
    // Two songs per artist at most, so every seed's neighbours get a place.
    return t.rank(pool, exclude: {...t.recent}, take: want, perArtist: 2);
  }

  /// Songs by the listener's most played artist that they have not played,
  /// with the artist's name; null without enough history.
  Future<(String, List<Track>)?> fromTopArtist({int want = 15}) async {
    final t = taste();
    final source = plugins.preferredSource;
    if (t.isEmpty || source == null) return null;
    // Use the artist name as it was shown, not the lower-case key.
    final name = mergedPlays(library.plays.values)
        .map((c) => mainArtist(c.track))
        .nonNulls
        .where((a) => a.toLowerCase() == t.topArtists.first)
        .firstOrNull;
    if (name == null) return null;
    final found = await _cached('artist|$name', () async {
      final r = await plugins.searchOne(source, name, 'Track');
      if (r.error != null) throw r.error!;
      return [for (final e in r.items) ?e.track];
    });
    final played = {for (final c in library.plays.values) songKey(c.track)};
    final fresh = t.rank(found, exclude: played, take: want, perArtist: want);
    return fresh.isEmpty ? null : (name, fresh);
  }

  /// Songs to add when the queue is nearly done: like the song playing,
  /// leaving out everything already in the queue.
  Future<List<Track>> nextFor(Track current, List<Track> queue, {int want = 10}) =>
      similar(current, want: want, exclude: {for (final q in queue) songKey(q)});

  void forget() => _cache.clear();
}
