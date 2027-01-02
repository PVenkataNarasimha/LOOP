import 'dart:convert';

import 'models.dart';
import 'plugin_repo.dart';

const backupFormat = 1;
const backupLimit = 20 * 1024 * 1024;

/// Everything LOOP can save to a file. Audio files on the phone are not included.
class Backup {
  Backup({
    this.created = '',
    this.liked = const [],
    this.recent = const [],
    this.searched = const [],
    this.queries = const [],
    this.playlists = const [],
    this.look = const {},
    this.repos = const [],
    this.plugins = const [],
    this.blocked = const [],
    this.picked = const [],
  });
  final String created;
  final List<Track> liked, recent, searched;

  /// Songs never to suggest, and keys of songs added to playlists singly.
  /// Backups made before LOOP had them leave both out.
  final List<Track> blocked;
  final List<String> picked;
  final List<String> queries;
  final List<Playlist> playlists;
  final Map<String, Object> look;
  final List<PluginRepo> repos;
  final List<String> plugins;

  String encode() {
    List<Json> tracks(List<Track> l) => [
      for (final t in l)
        if (!t.isLocal) t.toJson(),
    ];
    return jsonEncode({
      'app': 'LOOP',
      'format': backupFormat,
      'created': created,
      'liked': tracks(liked),
      'recent': tracks(recent),
      'searched': tracks(searched),
      'queries': queries,
      'playlists': [
        for (final p in playlists)
          {'id': p.id, 'name': p.name, 'art': p.art, 'tracks': tracks(p.tracks)},
      ],
      'look': look,
      'repos': [for (final r in repos) r.toJson()],
      'plugins': plugins,
      'blocked': tracks(blocked),
      'picked': picked,
    });
  }

  /// Reads a backup file, ignoring anything that is not acceptable.
  static Backup decode(String text) {
    if (text.length > backupLimit) throw const FormatException('The file is too large');
    final Object? j;
    try {
      j = jsonDecode(text);
    } on FormatException {
      throw const FormatException('This is not a LOOP backup');
    }
    if (j is! Map || j['app'] != 'LOOP' || j['format'] is! int) {
      throw const FormatException('This is not a LOOP backup');
    }
    if ((j['format'] as int) > backupFormat) {
      throw const FormatException('This backup needs a newer version of LOOP');
    }
    List<dynamic> list(Object? v, int max) => v is List ? v.take(max).toList() : const [];
    List<Track> tracks(Object? v, int max) => list(v, max).map(_track).whereType<Track>().toList();
    List<String> strings(Object? v, int max) =>
        list(v, max).whereType<String>().where((s) => s.isNotEmpty && s.length <= 300).toList();
    final look = j['look'];
    final repos = <PluginRepo>[];
    for (final r in list(j['repos'], 50)) {
      if (r is! Map || r['url'] is! String || !isHttps(r['url'] as String)) continue;
      try {
        repos.add(PluginRepo.parse(r, r['url'] as String));
      } on FormatException {
        continue;
      }
    }
    return Backup(
      created: j['created'] is String ? j['created'] as String : '',
      liked: tracks(j['liked'], 20000),
      recent: tracks(j['recent'], 60),
      searched: tracks(j['searched'], 30),
      queries: strings(j['queries'], 15),
      playlists: [
        for (final p in list(j['playlists'], 2000))
          if (p is Map && p['id'] is String && p['name'] is String)
            Playlist(
              p['id'] as String,
              p['name'] as String,
              tracks(p['tracks'], 20000),
              _web(p['art']),
            ),
      ],
      look: {
        if (look is Map)
          for (final e in look.entries)
            if (e.key is String && (e.value is String || e.value is num || e.value is bool))
              e.key as String: e.value as Object,
      },
      repos: repos,
      plugins: strings(j['plugins'], 500),
      blocked: tracks(j['blocked'], 5000),
      picked: strings(j['picked'], 2000),
    );
  }

  static String? _web(Object? v) =>
      v is String && v.startsWith('http') && v.length <= 2000 ? v : null;

  static Track? _track(Object? v) {
    if (v is! Map || v['id'] is! String || v['title'] is! String) return null;
    final id = v['id'] as String;
    // File paths from another phone must never be opened.
    if (!id.contains('::') || id.startsWith('local::') || id.length > 1000) return null;
    String? text(Object? s) => s is String ? s : null;
    final d = v['durationMs'];
    return Track(
      id: id,
      title: v['title'] as String,
      artist: text(v['artist']) ?? '',
      album: text(v['album']),
      art: _web(v['art']),
      durationMs: d is int && d >= 0 ? d : null,
    );
  }
}

/// Adds what is missing; nothing already on the phone is removed.
List<Track> mergeTracks(List<Track> have, List<Track> more) {
  final seen = {for (final t in have) t.id};
  return [
    ...have,
    for (final t in more)
      if (seen.add(t.id)) t,
  ];
}

List<Playlist> mergePlaylists(List<Playlist> have, List<Playlist> more) {
  final byId = {for (final p in have) p.id: p};
  final out = List.of(have);
  for (final p in more) {
    final mine = byId[p.id];
    if (mine == null) {
      byId[p.id] = p;
      out.add(p);
    } else {
      final merged = mergeTracks(mine.tracks, p.tracks);
      mine.tracks
        ..clear()
        ..addAll(merged);
      mine.art ??= p.art;
    }
  }
  return out;
}
