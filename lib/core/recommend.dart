import 'dart:math';

import 'package:flutter/foundation.dart';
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
    this.shortListens = const {},
    this.offered = const {},
    this.artistSkips = const {},
    SongSet? blocked,
    this.openness = 1,
  }) : blocked = blocked ?? SongSet();

  /// Weight of each artist and album (lower case), recent listening counting more.
  final Map<String, double> artists, albums;

  /// Songs heard lately, by [songKey]; suggested again only after a while.
  final Set<String> recent;

  /// Liked songs by [songKey].
  final Set<String> liked;

  /// Songs skipped at once, left after a short listen, and suggested without
  /// being played: how often, by [songKey].
  final Map<String, int> skips, shortListens, offered;

  /// How many different songs were skipped by an artist ([artistKey]) since
  /// one of theirs was last played or liked.
  final Map<String, int> artistSkips;

  /// Songs never to suggest.
  final SongSet blocked;

  /// How welcome new artists are now, from 0.3 to 1: see [Library.openness].
  final double openness;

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
      final n = c.learned;
      if (n <= 0) continue;
      // Long listens weigh more than many short ones, and songs heard to the
      // end or played again say more than songs left halfway.
      final minutes = c.learnedMs / 60000;
      final w =
          (n + min(minutes / 4, n.toDouble()) + 0.5 * min(c.done, n) + min(c.again, n)) *
          decay(c.last);
      add(artists, mainArtist(c.track), w);
      add(albums, c.track.album, w);
    }
    for (final t in library.liked) {
      add(artists, mainArtist(t), 3);
      add(albums, t.album, 1.5);
    }
    // Songs put in a playlist by hand count like liked ones, once each.
    final counted = {for (final t in library.liked) songKey(t)};
    for (final p in library.playlists) {
      for (final t in p.tracks) {
        final k = songKey(t);
        if (!library.picked.contains(k) || !counted.add(k)) continue;
        add(artists, mainArtist(t), 3);
        add(albums, t.album, 1.5);
      }
    }
    return Taste(
      artists: artists,
      albums: albums,
      recent: {for (final t in library.recent.take(25)) songKey(t)},
      liked: {for (final t in library.liked) songKey(t)},
      skips: Map.of(library.skips),
      shortListens: Map.of(library.shortListens),
      offered: Map.of(library.offered),
      artistSkips: {for (final e in library.artistSkips.entries) e.key: e.value.length},
      blocked: library.blockedSongs,
      openness: library.openness(now),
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
    s -= 1.5 * (skips[key] ?? 0) + 0.5 * min(shortListens[key] ?? 0, 3);
    // Suggested three times and still not played: let others have the place.
    s -= 0.5 * (min(offered[key] ?? 0, 6) - 2).clamp(0, 4);
    // One or two skipped songs say nothing about their artist.
    s -= 0.5 * (min(artistSkips[artistKey(t)] ?? 0, 6) - 2).clamp(0, 4);
    return s;
  }

  /// True when the listener has played or liked something by [t]'s main artist.
  bool knows(Track t) => artists.containsKey((mainArtist(t) ?? '').trim().toLowerCase());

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
  }) => _spread(_order([candidates], seed: seed, exclude: exclude), perArtist).take(take).toList();

  /// A queue from several lists of similar songs: one list for each song in
  /// [seeds], the song playing now first. Songs found in more than one list
  /// rank higher, and about [discovery] of the result is by artists the
  /// listener does not know yet, spread evenly. When either kind runs short
  /// the other fills its places, and the limit per artist gives way before
  /// the queue runs dry.
  List<Track> blend(
    List<Iterable<Track>> lists, {
    required List<Track> seeds,
    Set<String> exclude = const {},
    int take = 10,
    int perArtist = 3,
    double discovery = 0.3,
  }) {
    final ordered = _order(
      lists,
      seed: seeds.firstOrNull,
      exclude: {...exclude, for (final s in seeds) songKey(s)},
    );
    final spread = _spread(ordered, perArtist);
    if (spread.length < take) {
      final have = spread.toSet();
      spread.addAll(ordered.where((t) => !have.contains(t)).take(take - spread.length).toList());
    }
    final playing = {for (final s in seeds) (mainArtist(s) ?? '').toLowerCase()};
    bool familiar(Track t) => knows(t) || playing.contains((mainArtist(t) ?? '').toLowerCase());
    final known = spread.where(familiar).toList();
    final fresh = spread.where((t) => !familiar(t)).toList();
    final out = <Track>[];
    var k = 0, f = 0;
    while (out.length < take && (k < known.length || f < fresh.length)) {
      // The small extra keeps rounding from moving a place.
      final due = ((out.length + 1) * discovery + 1e-9).floor() > f;
      final useFresh = f < fresh.length && (due || k >= known.length);
      out.add(useFresh ? fresh[f++] : known[k++]);
    }
    return out;
  }

  /// Every usable song of [lists] once, best first.
  List<Track> _order(List<Iterable<Track>> lists, {Track? seed, Set<String> exclude = const {}}) {
    final skip = {...exclude, if (seed != null) songKey(seed)};
    final found = <String, ({Track track, double head, int lists, int at})>{};
    for (final (l, list) in lists.indexed) {
      final seen = <String>{};
      // Songs like the one playing count a little more than those before it.
      final weight = l == 0 ? 1.0 : 0.7;
      var i = 0;
      for (final t in list) {
        final key = songKey(t);
        if (skip.contains(key) || (skips[key] ?? 0) >= 3 || !seen.add(key)) continue;
        if (blocked.contains(t)) continue;
        final head = weight / (1 + i++ / 5);
        final have = found[key];
        found[key] = (
          track: have?.track ?? t,
          head: max(have?.head ?? 0, head),
          lists: (have?.lists ?? 0) + 1,
          at: have?.at ?? found.length,
        );
      }
    }
    final scored = [
      for (final c in found.values)
        (c.track, score(c.track, seed: seed) + c.head + 1.2 * (c.lists - 1), c.at),
    ]..sort((a, b) => b.$2 != a.$2 ? b.$2.compareTo(a.$2) : a.$3 - b.$3);
    final once = SongSet();
    return [
      for (final (t, _, _) in scored)
        if (once.add(t)) t,
    ];
  }

  /// At most [perArtist] songs by one artist, in the same order.
  List<Track> _spread(List<Track> songs, int perArtist) {
    final count = <String, int>{};
    return [
      for (final t in songs)
        if ((mainArtist(t) ?? '').toLowerCase() case final a
            when (count[a] = (count[a] ?? 0) + 1) <= perArtist)
          t,
    ];
  }
}

/// False for what is too short or too long to be a song, such as clips,
/// compilations and films. After a long piece, other long ones are fine.
bool songLength(Track t, {required Track like}) {
  const shortest = 45 * 1000, longest = 12 * 60 * 1000;
  final ms = t.durationMs ?? 0;
  if (ms <= 0) return true;
  return ms >= shortest && (ms <= longest || (like.durationMs ?? 0) > longest);
}

/// True for video titles that say they are something else than one song.
bool notASong(String title) => RegExp(
  r'\b(scenes?|comedy|trailer|teaser|full movie|interview|reaction|gameplay|episode|'
  r'juke ?box|non[- ]?stop|compilation|playlist|back[- ]to[- ]back)\b',
  caseSensitive: false,
).hasMatch(title);

/// Up to [take] songs really heard in the last two hours, newest first:
/// counted plays (see [heardEnough]) that were not skipped since. They tell
/// where this sitting is going better than the song playing alone.
List<Track> heardLately(
  Library library,
  DateTime now, {
  required Track besides,
  bool Function(Track)? where,
  int take = 2,
}) {
  final since = now.subtract(const Duration(hours: 2));
  final key = songKey(besides);
  final heard = [
    for (final c in mergedPlays(library.plays.values))
      if (c.learned > 0 && c.last.isAfter(since))
        if (songKey(c.track) case final k
            when k != key &&
                !library.skips.containsKey(k) &&
                !library.shortListens.containsKey(k) &&
                (where?.call(c.track) ?? true))
          c,
  ]..sort((a, b) => b.last.compareTo(a.last));
  return [for (final c in heard.take(take)) c.track];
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

  /// How much of a queue is by artists the listener does not know yet.
  double get discovery => (_prefs?.getDouble('recs.discovery') ?? 0.3).clamp(0, maxDiscovery);
  static const maxDiscovery = 0.6;

  Future<void> setDiscovery(double v) async => _prefs?.setDouble('recs.discovery', v);

  Future<void> setAutoQueue(bool v) async => _prefs?.setBool('recs.autoQueue', v);
  Future<void> setPersonal(bool v) async {
    await _prefs?.setBool('recs.personal', v);
    _cache.clear();
  }

  Taste taste() => personal
      ? Taste.of(library, DateTime.now())
      : Taste(
          artists: {},
          albums: {},
          recent: {},
          liked: {},
          skips: {},
          blocked: library.blockedSongs,
        );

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
  Future<List<Track>> similar(Track seed, {int want = 20, Set<String> exclude = const {}}) async =>
      taste().rank(await _near(seed), seed: seed, exclude: exclude, take: want);

  /// The source's songs like [seed], without what is hardly a song. Videos
  /// lead to other videos, songs or not, so for a video the same song from a
  /// music source is asked about instead when there is one.
  Future<List<Track>> _radio(Track seed, {required int want, bool quick = false}) async {
    var found = const <Track>[];
    if (await _musicCopy(seed) case final copy?) {
      try {
        found = await plugins.radio(copy, want: want, quick: quick);
      } catch (_) {
        // Ask the video source below.
      }
    }
    if (found.isEmpty) found = await plugins.radio(seed, want: want, quick: quick);
    return [
      for (final t in found)
        if (songLength(t, like: seed) && !(plugins.isVideoSource(t.source) && notASong(t.title))) t,
    ];
  }

  final Map<String, Track?> _copies = {};

  Future<Track?> _musicCopy(Track t) async {
    if (!plugins.isVideoSource(t.source)) return null;
    if (_copies.containsKey(t.id)) return _copies[t.id];
    try {
      final copy = await plugins.alternative(t, only: (s) => !plugins.isVideoSource(s));
      if (_copies.length > 200) _copies.clear();
      return _copies[t.id] = copy;
    } catch (_) {
      return null;
    }
  }

  /// A few songs similar to [seed], found with as little asking as possible.
  Future<List<Track>> _hint(Track seed) => _cache.containsKey('seed|${seed.id}') || !_online(seed)
      ? _near(seed)
      : _cached('hint|${seed.id}', () => _radio(seed, want: 20, quick: true));

  /// What the sources find similar to [seed], in their own order.
  Future<List<Track>> _near(Track seed) => _cached('seed|${seed.id}', () async {
    if (_online(seed)) return _radio(seed, want: 40);
    // A song on the phone: look for its artist in a music source.
    final artist = mainArtist(seed);
    final source = plugins.preferredSource;
    if (artist == null || artist.isEmpty || source == null) return const [];
    final r = await plugins.searchOne(source, artist, 'Track');
    return [for (final e in r.items) ?e.track];
  });

  /// A mix for the listener from their most played artists and liked songs.
  /// Empty while there is no listening history.
  Future<List<Track>> forYou({int want = 20}) async {
    final t = taste();
    final seeds = <Track>[];
    final keys = <String>{};
    // The most played song of each of the top artists, then recent likes.
    final byArtist = <String, PlayCount>{};
    for (final c in mergedPlays(library.plays.values)) {
      if (!_online(c.track) || c.learned <= 0) continue;
      final a = artistKey(c.track);
      if (byArtist[a] == null || c.learned > byArtist[a]!.learned) byArtist[a] = c;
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
        pool.addAll(await _cached('seed|${s.id}', () => _radio(s, want: 25)));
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

  /// Songs to add when the queue is nearly done: like the song playing and
  /// the last two heard before it, leaving out everything already in the
  /// queue. [radio] follows only songs of its own queue, so a radio started
  /// from one song is not pulled back to what played before it.
  Future<List<Track>> nextFor(
    Track current,
    List<Track> queue, {
    int want = 10,
    bool radio = false,
  }) async {
    final queued = {for (final q in queue) songKey(q)};
    final inQueue = SongSet([...queue, current]);
    if (!personal) {
      // The source's own order, as the setting promises.
      return uniqueSongs(await _near(current))
          .where((t) => !inQueue.contains(t) && !library.isBlocked(t))
          .take(want)
          .toList();
    }
    final seeds = [
      current,
      ...heardLately(
        library,
        DateTime.now(),
        besides: current,
        where: (t) => !radio || queued.contains(songKey(t)),
      ),
    ];
    seeds.forEach(inQueue.add);
    Object? failed;
    Future<List<Track>> ask(Future<List<Track>> songs) async {
      try {
        return [
          for (final t in await songs)
            if (!inQueue.contains(t)) t,
        ];
      } catch (e) {
        failed ??= e;
        return const [];
      }
    }

    // Three songs bring enough with one quick question each; songs heard
    // before only help, so a slow one is not waited for.
    final lists = await Future.wait([
      ask(seeds.length == 1 ? _near(current) : _hint(current)),
      for (final s in seeds.skip(1)) ask(_hint(s).timeout(seedTimeout)),
    ]);
    final t = taste();
    List<Track> blend() => t.blend(
      lists,
      seeds: seeds,
      exclude: queued,
      take: want,
      discovery: discovery * t.openness,
    );
    var out = blend();
    if (out.length < want && seeds.length > 1) {
      lists[0] = await ask(_near(current));
      out = blend();
    }
    if (failed != null && lists.every((l) => l.isEmpty)) throw failed!;
    return out;
  }

  /// How long a song heard earlier may take to bring its similar songs.
  @visibleForTesting
  Duration seedTimeout = const Duration(seconds: 10);

  void forget() => _cache.clear();
}
