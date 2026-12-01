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
      playlists = (j['playlists'] as List? ?? [])
          .map((p) => Playlist.fromJson((p as Map).cast<String, dynamic>()))
          .toList();
    } catch (_) {
      // Keep the unreadable file for recovery instead of overwriting it.
      await _file.rename('${_file.path}.broken');
    }
  }

  void _changed() {
    notifyListeners();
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
    _changed();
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
