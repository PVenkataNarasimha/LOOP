import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'backup.dart';
import 'models.dart';

/// Liked songs, playlists, history and files, saved as one JSON document.
class Library extends ChangeNotifier {
  late final File _file;
  late final Directory musicDir;
  List<Track> liked = [], recent = [], local = [], searched = [];
  List<String> queries = [];
  final _coverTried = <String>{};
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
    _file = File('${dir.path}/library.json');
    musicDir = Directory('${dir.path}/music');
    await musicDir.create(recursive: true);
    if (!await _file.exists()) return;
    try {
      final j = jsonDecode(await _file.readAsString()) as Json;
      List<Track> read(String k) => (j[k] as List? ?? [])
          .map((t) => Track.fromJson((t as Map).cast<String, dynamic>()))
          .toList();
      liked = read('liked');
      recent = read('recent');
      searched = read('searched');
      queries = (j['queries'] as List? ?? []).whereType<String>().toList();
      local = read('local');
      plays = {
        for (final p in (j['plays'] as List? ?? []).whereType<Map>())
          if (PlayCount.fromJson(p.cast<String, dynamic>()) case final c?) c.track.id: c,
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
    } catch (_) {
      // Keep the unreadable file for recovery instead of overwriting it.
      await _file.rename('${_file.path}.broken');
    }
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

  Future<void> _save() async {
    List<Json> out(List<Track> l) => l.map((t) => t.toJson()).toList();
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        'liked': out(liked),
        'recent': out(recent),
        'searched': out(searched),
        'queries': queries,
        'local': out(local),
        'plays': [for (final c in plays.values) c.toJson()],
        'months': months,
        'lyricOffsets': lyricOffsets,
        'playlists': playlists.map((p) => p.toJson()).toList(),
      }),
    );
    await tmp.rename(_file.path);
  }

  bool isLiked(Track t) => liked.any((x) => x.id == t.id);

  void toggleLike(Track t) {
    if (isLiked(t)) {
      liked.removeWhere((x) => x.id == t.id);
    } else {
      liked.insert(0, t);
    }
    _changed();
  }

  void addRecent(Track t) {
    recent.removeWhere((x) => x.id == t.id);
    recent.insert(0, t);
    if (recent.length > 60) recent.removeLast();
    countPlay(plays, t, DateTime.now());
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
  List<Track> get mostPlayed {
    if (_mostAt != _version) {
      _most = topPlayed(plays.values);
      _mostAt = _version;
    }
    return _most;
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

  static PlayCount? fromJson(Json j) {
    try {
      return PlayCount(
        Track.fromJson((j['track'] as Map).cast<String, dynamic>()),
        j['count'] as int,
        DateTime.fromMillisecondsSinceEpoch(j['last'] as int),
        j['ms'] as int? ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  Json toJson() => {
    'track': track.toJson(),
    'count': count,
    'last': last.millisecondsSinceEpoch,
    'ms': ms,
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

List<Track> topPlayed(Iterable<PlayCount> plays, {int take = 50}) {
  final list = plays.where((c) => c.count > 1).toList()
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

/// A summary of listening, made from the counts kept on this phone.
class Wrapped {
  Wrapped(Iterable<PlayCount> plays, this.months) {
    final list = plays.toList();
    topSongs = (List.of(list)..sort((a, b) => b.count - a.count)).take(10).toList();
    Map<String, int> by(String? Function(Track) key) {
      final out = <String, int>{};
      for (final c in list) {
        final k = key(c.track)?.trim();
        if (k != null && k.isNotEmpty) out[k] = (out[k] ?? 0) + c.count;
      }
      return out;
    }

    List<MapEntry<String, int>> top(Map<String, int> m) =>
        (m.entries.toList()..sort((a, b) => b.value - a.value)).take(10).toList();
    topArtists = top(by(mainArtist));
    topAlbums = top(by((t) => t.album));
    totalMs = months.values.fold(0, (a, b) => a + b);
    totalPlays = list.fold(0, (a, c) => a + c.count);
  }

  final Map<String, int> months;
  late final List<PlayCount> topSongs;
  late final List<MapEntry<String, int>> topArtists, topAlbums;
  late final int totalMs, totalPlays;

  /// The last [n] months, oldest first, with time listened in each.
  List<(String, int)> lastMonths(DateTime now, [int n = 12]) => [
    for (var i = n - 1; i >= 0; i--)
      if (monthKey(DateTime(now.year, now.month - i)) case final k) (k, months[k] ?? 0),
  ];
}
