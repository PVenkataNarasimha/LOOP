import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'backup.dart';
import 'models.dart';
import 'pc_link.dart';

/// Liked songs, playlists, history and files, saved as one JSON document.
class Library extends ChangeNotifier implements PcLibrary {
  /// Where it is saved; null until [init], and nothing is saved then.
  File? _file;
  late final Directory musicDir;
  @override
  List<Track> liked = [];
  @override
  List<Track> recent = [];
  List<Track> local = [], searched = [];
  List<String> queries = [];
  final _coverTried = <String>{};
  @override
  List<Playlist> playlists = [];

  /// How often each song was started, by track id. Kept on this phone only.
  Map<String, PlayCount> plays = {};

  /// Milliseconds listened in each month, keyed "2026-12".
  Map<String, int> months = {};

  /// Lyrics timing corrections chosen by the user, by track id.
  Map<String, int> lyricOffsets = {};
  Timer? _timer;

  Future<void> init() async {
    final dir = await getApplicationSupportDirectory();
    final file = _file = File('${dir.path}/library.json');
    musicDir = Directory('${dir.path}/music');
    await musicDir.create(recursive: true);
    if (!await file.exists()) return;
    try {
      fromJson(jsonDecode(await file.readAsString()) as Json);
    } catch (_) {
      // Keep the unreadable file for recovery instead of overwriting it.
      await file.rename('${file.path}.broken');
    }
  }

  /// Reads a saved library. Files from older versions lack some fields.
  @visibleForTesting
  void fromJson(Json j) {
    List<Track> read(String k) => (j[k] as List? ?? [])
        .map((t) => Track.fromJson((t as Map).cast<String, dynamic>()))
        .toList();
    liked = read('liked');
    recent = read('recent');
    searched = read('searched');
    queries = (j['queries'] as List? ?? []).whereType<String>().toList();
    local = read('local');
    plays = {
      for (final c
          in (j['plays'] as List? ?? [])
              .whereType<Map>()
              .map((p) => PlayCount.fromJson(p.cast<String, dynamic>()))
              .nonNulls)
        c.track.id: c,
    };
    playlists = (j['playlists'] as List? ?? [])
        .map((p) => Playlist.fromJson((p as Map).cast<String, dynamic>()))
        .toList();
    Map<String, int> ints(String k) => {
      for (final e in ((j[k] as Map?) ?? const {}).entries)
        if (e.value is int) '${e.key}': e.value as int,
    };
    months = ints('months');
    lyricOffsets = ints('lyricOffsets');
    skips = ints('skips');
    shortListens = ints('shortListens');
    offered = ints('offered');
    artistSkips = {
      for (final e in ((j['artistSkips'] as Map?) ?? const {}).entries)
        if (e.value is List) '${e.key}': (e.value as List).whereType<String>().toSet(),
    };
    trials = (j['trials'] as List? ?? []).whereType<int>().toList();
    picked = (j['picked'] as List? ?? []).whereType<String>().toSet();
    blocked = read('blocked');
  }

  /// Raised on every change; lists worked out from the library are kept until it moves.
  int _version = 0;
  int _songsAt = -1, _mostAt = -1;
  List<Track> _songs = const [], _most = const [];

  void _changed() {
    _version++;
    notifyListeners();
    _saveLater();
  }

  /// Saves without redrawing: for counts no screen shows live.
  void _saveLater() {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 400), _save);
  }

  @visibleForTesting
  Json toJson() {
    List<Json> out(List<Track> l) => l.map((t) => t.toJson()).toList();
    return {
      'liked': out(liked),
      'recent': out(recent),
      'searched': out(searched),
      'queries': queries,
      'local': out(local),
      'plays': [for (final c in plays.values) c.toJson()],
      'months': months,
      'lyricOffsets': lyricOffsets,
      'skips': skips,
      'shortListens': shortListens,
      'offered': offered,
      'artistSkips': {for (final e in artistSkips.entries) e.key: e.value.toList()},
      'trials': trials,
      'picked': picked.toList(),
      'blocked': out(blocked),
      'playlists': playlists.map((p) => p.toJson()).toList(),
    };
  }

  Future<void> _save() async {
    final file = _file;
    if (file == null) return;
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(toJson()));
    await tmp.rename(file.path);
  }

  @override
  bool isLiked(Track t) => liked.any((x) => x.id == t.id);

  @override
  void toggleLike(Track t) {
    if (isLiked(t)) {
      liked.removeWhere((x) => x.id == t.id);
    } else {
      liked.insert(0, t);
      artistSkips.remove(artistKey(t));
      if (isBlocked(t)) unblock(t);
    }
    _changed();
  }

  /// Puts [t] at the top of Recently played. It is not counted as a play
  /// until enough of it has been heard: see [addPlay].
  void addRecent(Track t) {
    recent.removeWhere((x) => x.id == t.id);
    recent.insert(0, t);
    if (recent.length > 60) recent.removeLast();
    _changed();
  }

  /// Counts one meaningful play of [t] (see [heardEnough]).
  void addPlay(Track t, [DateTime? when]) {
    final at = when ?? DateTime.now();
    final k = songKey(t);
    _noteTrial(t, true, at);
    final before = plays[t.id]?.last;
    countPlay(plays, t, at);
    if (before != null && at.difference(before) < replayWithin) plays[t.id]?.again += 1;
    skips.remove(k);
    shortListens.remove(k);
    offered.remove(k);
    artistSkips.remove(artistKey(t));
    _changed();
  }

  /// Notes that [t], counted by [addPlay], was heard to its end.
  void addFinished(Track t) {
    plays[t.id]?.done += 1;
    _saveLater();
  }

  // ---- What recommendations learn from -------------------------------------

  /// Playing a song again within this time is a replay.
  static const replayWithin = Duration(hours: 12);

  /// A song left sooner than this was not wanted; left later, but before it
  /// counts as a play, it was at least given a chance.
  static const quickSkip = Duration(seconds: 10);

  /// Times each song was skipped at once, by [songKey]. Recommendations use
  /// it to leave out songs the listener keeps passing over.
  Map<String, int> skips = {};

  /// Times each song was left after a short listen, by [songKey].
  Map<String, int> shortListens = {};

  /// The different songs skipped by each artist ([artistKey]) since one of
  /// theirs was last played or liked.
  Map<String, Set<String>> artistSkips = {};

  /// How often a song was suggested without being played, by [songKey].
  Map<String, int> offered = {};

  /// How suggested songs by new artists went, oldest first: the time in
  /// milliseconds, negative when the song was skipped.
  List<int> trials = [];

  /// Songs added to a playlist one by one, by [songKey]. Saved and imported
  /// playlists are not in here: nobody chose their songs singly.
  Set<String> picked = {};

  /// Songs never to suggest.
  List<Track> blocked = [];
  (List<Track>, int, SongSet)? _blockedSet;

  SongSet get blockedSongs {
    final have = _blockedSet;
    if (have != null && identical(have.$1, blocked) && have.$2 == blocked.length) return have.$3;
    final set = SongSet(blocked);
    _blockedSet = (blocked, blocked.length, set);
    return set;
  }

  bool isBlocked(Track t) => blocked.isNotEmpty && blockedSongs.contains(t);

  void block(Track t) {
    if (isBlocked(t)) return;
    blocked = [t, ...blocked];
    _changed();
  }

  void unblock(Track t) {
    blocked = blocked.where((b) => !SongSet([b]).contains(t)).toList();
    _changed();
  }

  void clearBlocked() {
    blocked = [];
    _changed();
  }

  void clearSkips() {
    skips.clear();
    shortListens.clear();
    artistSkips.clear();
    _changed();
  }

  /// Notes that [t] was left before [heardEnough], after [heard] of it.
  void addSkip(Track t, [Duration heard = Duration.zero]) {
    final k = songKey(t);
    _noteTrial(t, false, DateTime.now());
    _count(heard < quickSkip ? skips : shortListens, k);
    final a = artistKey(t);
    if (a.isNotEmpty) {
      (artistSkips[a] ??= {}).add(k);
      if (artistSkips.length > keptPlayCounts) artistSkips.remove(artistSkips.keys.first);
    }
    _saveLater();
  }

  /// Notes that LOOP added [songs] to the queue by itself.
  void addOffered(Iterable<Track> songs) {
    for (final t in songs) {
      _count(offered, songKey(t), keep: 2 * keptPlayCounts);
    }
    _saveLater();
  }

  static void _count(Map<String, int> m, String k, {int keep = keptPlayCounts}) {
    m[k] = (m[k] ?? 0) + 1;
    if (m.length > keep) m.remove(m.keys.first);
  }

  /// True when a song by [t]'s artist was played or liked.
  bool knowsArtist(Track t) {
    final a = artistKey(t);
    return a.isEmpty ||
        plays.values.any((c) => c.learned > 0 && artistKey(c.track) == a) ||
        liked.any((l) => artistKey(l) == a);
  }

  void _noteTrial(Track t, bool good, DateTime at) {
    if (!offered.containsKey(songKey(t)) || knowsArtist(t)) return;
    trials.add(good ? at.millisecondsSinceEpoch : -at.millisecondsSinceEpoch);
    if (trials.length > 10) trials.removeAt(0);
  }

  /// How welcome new artists are now: 1 normally, down to 0.3 when most of
  /// those suggested in the last week were skipped.
  double openness(DateTime now) {
    final since = now.subtract(const Duration(days: 7)).millisecondsSinceEpoch;
    final lately = trials.where((t) => t.abs() > since).toList();
    if (lately.length < 4) return 1;
    final skipped = lately.where((t) => t < 0).length / lately.length;
    return skipped <= 0.5 ? 1 : 1 - (skipped - 0.5) * 1.4;
  }

  /// Starts learning afresh. Likes, playlists, blocked songs, history and the
  /// counts shown in Wrapped all stay.
  void resetTaste() {
    for (final c in plays.values) {
      c
        ..forgotten = c.count
        ..forgottenMs = c.ms
        ..done = 0
        ..again = 0;
    }
    skips.clear();
    shortListens.clear();
    artistSkips.clear();
    offered.clear();
    trials.clear();
    picked.clear();
    _changed();
  }

  /// Adds time spent listening to [t]; only time with sound playing counts.
  void addListened(Track t, Duration d, DateTime when) {
    if (d <= Duration.zero || d > const Duration(hours: 6)) return;
    addListenTime(plays, months, t, d.inMilliseconds, when);
    _saveLater();
  }

  int lyricOffset(String trackId) => lyricOffsets[trackId] ?? 0;

  void setLyricOffset(String trackId, int ms) {
    if (ms == 0) {
      lyricOffsets.remove(trackId);
    } else {
      lyricOffsets[trackId] = ms.clamp(-30000, 30000);
    }
    _changed();
  }

  /// Songs played at least twice, most played first.
  @override
  List<Track> get mostPlayed {
    if (_mostAt != _version) {
      _most = topPlayed(plays.values);
      _mostAt = _version;
    }
    return _most;
  }

  int _statsAt = -1;
  PcStats? _stats;

  /// The Wrapped summary the PC shows; worked out once per change.
  @override
  PcStats? get stats {
    if (_statsAt != _version) {
      _statsAt = _version;
      final w = Wrapped(plays.values, months);
      _stats = w.totalPlays == 0 && w.totalMs == 0
          ? null
          : PcStats(
              totalMs: w.totalMs,
              plays: w.totalPlays,
              songs: w.uniqueSongs,
              artists: w.artistCount,
              months: w.lastMonths(DateTime.now()),
              topSongs: [for (final c in w.topSongs) (c.track, c.count)],
              topArtists: [for (final g in w.topArtists) (g.name, g.plays, g.art)],
              topAlbums: [for (final g in w.topAlbums) (g.name, g.plays, g.art)],
            );
    }
    return _stats;
  }

  int _groupsAt = -1, _albums = 0, _artists = 0;

  /// How many albums and artists [allSongs] has; worked out once per change.
  int get albumCount {
    _countGroups();
    return _albums;
  }

  int get artistCount {
    _countGroups();
    return _artists;
  }

  void _countGroups() {
    if (_groupsAt == _version) return;
    final songs = allSongs;
    _albums = groupTracks(songs, (t) => t.album).length;
    _artists = groupTracks(songs, mainArtist).length;
    _groupsAt = _version;
  }

  /// Every song LOOP knows about, once each: files, liked, playlists, history.
  List<Track> get allSongs {
    if (_songsAt != _version) {
      final seen = <String>{};
      _songs = [
        for (final t in [
          ...local,
          ...liked,
          for (final p in playlists) ...p.tracks,
          ...recent,
          for (final c in plays.values) c.track,
        ])
          if (seen.add(t.id)) t,
      ];
      _songsAt = _version;
    }
    return _songs;
  }

  // ---- Search history -------------------------------------------------------

  void addSearched(Track t) {
    searched.removeWhere((x) => x.id == t.id);
    searched.insert(0, t);
    if (searched.length > 30) searched.removeLast();
    _changed();
  }

  void addQuery(String q) {
    queries.removeWhere((x) => x.toLowerCase() == q.toLowerCase());
    queries.insert(0, q);
    if (queries.length > 15) queries.removeLast();
    _changed();
  }

  void removeQuery(String q) {
    queries.remove(q);
    _changed();
  }

  void clearSearches() {
    queries.clear();
    searched.clear();
    _changed();
  }

  // ---- Playlist covers ------------------------------------------------------

  /// Finds a cover once for a playlist whose songs have none.
  Future<void> findCover(Playlist p, Future<String?> Function(Track) lookUp) async {
    if (p.art != null || p.covers.isNotEmpty || p.tracks.isEmpty || !_coverTried.add(p.id)) return;
    for (final t in p.tracks.take(3).toList()) {
      final art = await lookUp(t);
      if (art != null) {
        p.art = art;
        _changed();
        return;
      }
    }
  }

  /// Adds what a backup holds, keeping everything already here.
  void restore(Backup b) {
    liked = mergeTracks(liked, b.liked);
    recent = mergeTracks(recent, b.recent).take(60).toList();
    searched = mergeTracks(searched, b.searched).take(30).toList();
    queries = {...queries, ...b.queries}.take(15).toList();
    playlists = mergePlaylists(playlists, b.playlists);
    blocked = mergeTracks(blocked, b.blocked);
    picked = {...picked, ...b.picked};
    _changed();
  }

  void clearRecent() {
    recent.clear();
    _changed();
  }

  Playlist create(String name) {
    final p = Playlist(DateTime.now().microsecondsSinceEpoch.toString(), name, []);
    playlists.insert(0, p);
    _changed();
    return p;
  }

  void add(Playlist p) {
    playlists.insert(0, p);
    _changed();
  }

  void addTo(Playlist p, Track t) {
    if (!p.tracks.any((x) => x.id == t.id)) p.tracks.add(t);
    picked.add(songKey(t));
    if (picked.length > 4 * keptPlayCounts) picked.remove(picked.first);
    artistSkips.remove(artistKey(t));
    _changed();
  }

  void removeFrom(Playlist p, Track t) {
    p.tracks.removeWhere((x) => x.id == t.id);
    _changed();
  }

  void delete(Playlist p) {
    playlists.remove(p);
    _changed();
  }

  /// Copies picked files into the app so they stay playable.
  Future<void> addFile(String path, String name) async {
    final safe = name.replaceAll(RegExp(r'[^\w.\- ]+', unicode: true), '_');
    final dest = '${musicDir.path}/$safe';
    await File(path).copy(dest);
    final base = safe.replaceFirst(RegExp(r'\.[^.]+$'), '');
    final parts = base.split(' - ');
    local.removeWhere((t) => t.id == 'local::$dest');
    local.insert(
      0,
      Track(
        id: 'local::$dest',
        title: parts.length > 1 ? parts.sublist(1).join(' - ') : base,
        artist: parts.length > 1 ? parts.first : 'On this phone',
      ),
    );
    _changed();
  }

  Future<void> removeFile(Track t) async {
    local.removeWhere((x) => x.id == t.id);
    _changed();
    final f = File(t.id.substring('local::'.length));
    if (await f.exists()) await f.delete();
  }
}

/// How often one song was played, and when it was last started.
class PlayCount {
  PlayCount(this.track, this.count, this.last, [this.ms = 0]);
  final Track track;
  int count;
  DateTime last;

  /// Time listened, in milliseconds.
  int ms;

  /// Times it was heard to the end, and played again soon after.
  int done = 0, again = 0;

  /// The part of [count] and [ms] from before the taste profile was reset.
  int forgotten = 0, forgottenMs = 0;

  /// Plays and time recommendations may learn from.
  int get learned => count - forgotten;
  int get learnedMs => ms - forgottenMs;

  void _addSignals(PlayCount c) {
    done += c.done;
    again += c.again;
    forgotten += c.forgotten;
    forgottenMs += c.forgottenMs;
  }

  static PlayCount? fromJson(Json j) {
    try {
      return PlayCount(
          Track.fromJson((j['track'] as Map).cast<String, dynamic>()),
          j['count'] as int,
          DateTime.fromMillisecondsSinceEpoch(j['last'] as int),
          j['ms'] as int? ?? 0,
        )
        ..done = j['done'] as int? ?? 0
        ..again = j['again'] as int? ?? 0
        ..forgotten = j['forgotten'] as int? ?? 0
        ..forgottenMs = j['forgottenMs'] as int? ?? 0;
    } catch (_) {
      return null;
    }
  }

  Json toJson() => {
    'track': track.toJson(),
    'count': count,
    'last': last.millisecondsSinceEpoch,
    'ms': ms,
    if (done > 0) 'done': done,
    if (again > 0) 'again': again,
    if (forgotten > 0) 'forgotten': forgotten,
    if (forgottenMs > 0) 'forgottenMs': forgottenMs,
  };
}

/// The most songs whose counts are kept; the least recently played go first.
const keptPlayCounts = 500;

void countPlay(Map<String, PlayCount> plays, Track t, DateTime now) {
  final c = plays[t.id];
  if (c == null) {
    plays[t.id] = PlayCount(t, 1, now);
  } else {
    c
      ..count += 1
      ..last = now;
  }
  if (plays.length > keptPlayCounts) {
    final oldest = plays.values.reduce((a, b) => a.last.isBefore(b.last) ? a : b);
    plays.remove(oldest.track.id);
  }
}

/// True once enough of a song has been heard for it to count as a play:
/// 30 seconds, or half of a song shorter than a minute. Opening a song and
/// moving on is not a play.
bool heardEnough(Duration heard, Duration? length) {
  if (heard >= const Duration(seconds: 30)) return true;
  final l = length;
  return l != null && l > Duration.zero && l < const Duration(minutes: 1) && heard * 2 >= l;
}

/// Play counts of the same song from different sources (or under an old
/// id) added together, by [songKey]. The most recently played copy is kept.
List<PlayCount> mergedPlays(Iterable<PlayCount> plays) {
  final out = <String, PlayCount>{};
  for (final c in plays) {
    final k = songKey(c.track);
    final have = out[k];
    if (have == null) {
      out[k] = PlayCount(c.track, c.count, c.last, c.ms).._addSignals(c);
    } else {
      final newer = c.last.isAfter(have.last);
      out[k] =
          PlayCount(
              newer ? c.track : have.track,
              have.count + c.count,
              newer ? c.last : have.last,
              have.ms + c.ms,
            )
            .._addSignals(have)
            .._addSignals(c);
    }
  }
  return out.values.toList();
}

List<Track> topPlayed(Iterable<PlayCount> plays, {int take = 50}) {
  final list = mergedPlays(plays).where((c) => c.count > 1).toList()
    ..sort((a, b) => b.count != a.count ? b.count - a.count : b.last.compareTo(a.last));
  return [for (final c in list.take(take)) c.track];
}

String monthKey(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}';

void addListenTime(
  Map<String, PlayCount> plays,
  Map<String, int> months,
  Track t,
  int ms,
  DateTime when,
) {
  final key = monthKey(when);
  months[key] = (months[key] ?? 0) + ms;
  final c = plays[t.id];
  if (c != null) c.ms += ms;
}

/// An artist or album in [Wrapped]: plays, time listened and a cover.
class RankedGroup {
  RankedGroup(this.name, this.plays, this.ms, this.art, this.songs);
  final String name;
  int plays, ms;
  String? art;

  /// Different songs played from it.
  int songs;
}

/// A summary of listening, made from the counts kept on this phone.
///
/// The same song from two sources counts once ([mergedPlays]); names are
/// grouped without regard to case, and songs without an album or artist are
/// left out of those lists rather than shown as "Unknown".
class Wrapped {
  Wrapped(Iterable<PlayCount> plays, this.months) {
    final list = mergedPlays(plays.where((c) => c.count > 0));
    topSongs = (List.of(
      list,
    )..sort((a, b) => b.count != a.count ? b.count - a.count : b.ms - a.ms)).take(10).toList();
    List<RankedGroup> by(String? Function(Track) key) {
      final out = <String, RankedGroup>{};
      for (final c in list) {
        final name = key(c.track)?.trim();
        if (name == null || name.isEmpty) continue;
        final g = out[name.toLowerCase()] ??= RankedGroup(name, 0, 0, null, 0);
        g
          ..plays += c.count
          ..ms += c.ms
          ..songs += 1
          ..art ??= c.track.art;
      }
      return (out.values.toList()
            ..sort((a, b) => b.plays != a.plays ? b.plays - a.plays : b.ms - a.ms))
          .take(10)
          .toList();
    }

    topArtists = by(mainArtist);
    topAlbums = by((t) => t.album);
    totalMs = months.values.fold(0, (a, b) => a + b);
    totalPlays = list.fold(0, (a, c) => a + c.count);
    uniqueSongs = list.length;
    artistCount = {
      for (final c in list)
        if (mainArtist(c.track)?.trim().toLowerCase() case final a? when a.isNotEmpty) a,
    }.length;
  }

  final Map<String, int> months;
  late final List<PlayCount> topSongs;
  late final List<RankedGroup> topArtists, topAlbums;
  late final int totalMs, totalPlays, uniqueSongs, artistCount;

  /// Time listened this month compared with last month, as a fraction:
  /// 0.25 is a quarter more. Null when last month had none.
  double? trend(DateTime now) {
    final last = months[monthKey(DateTime(now.year, now.month - 1))] ?? 0;
    if (last == 0) return null;
    return ((months[monthKey(now)] ?? 0) - last) / last;
  }

  /// The month with the most listening, as a key such as "2026-12".
  String? get peakMonth {
    String? best;
    for (final e in months.entries) {
      if (e.value > 0 && (best == null || e.value > months[best]!)) best = e.key;
    }
    return best;
  }

  /// The last [n] months, oldest first, with time listened in each.
  List<(String, int)> lastMonths(DateTime now, [int n = 12]) => [
    for (var i = n - 1; i >= 0; i--)
      if (monthKey(DateTime(now.year, now.month - i)) case final k) (k, months[k] ?? 0),
  ];
}
