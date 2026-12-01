import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

// ---- Native bridge --------------------------------------------------------

typedef _CallC = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

String _nativeSync(String input) {
  final lib = DynamicLibrary.open('libloop_native.so');
  final call = lib.lookupFunction<_CallC, _CallC>('loop_call');
  final free = lib.lookupFunction<_FreeC, _FreeDart>('loop_free');
  final arg = input.toNativeUtf8();
  final out = call(arg);
  calloc.free(arg);
  final text = out.toDartString();
  free(out);
  return text;
}

class PluginException implements Exception {
  PluginException(this.message);
  final String message;
  @override
  String toString() => message.replaceFirst('WASM execution error: ', '');
}

/// Runs on a background isolate, so slow plugins never block the UI.
Future<dynamic> _native(Json op) async {
  final input = jsonEncode(op);
  final out = jsonDecode(await Isolate.run(() => _nativeSync(input))) as Json;
  if (out['error'] != null) throw PluginException('${out['error']}');
  return out['ok'];
}

// ---- Catalogue ------------------------------------------------------------

class PluginInfo {
  PluginInfo(Json j)
    : id = j['id'] as String,
      name = j['name'] as String,
      type = j['type'] as String,
      version = '${j['version']}',
      description = '${j['description'] ?? ''}',
      asset = j['asset'] as String;
  final String id, name, type, version, description, asset;

  String get typeLabel => switch (type) {
    'content-resolver' => 'Music source',
    'content-importer' => 'Playlist importer',
    'chart-provider' => 'Charts',
    'lyrics-provider' => 'Lyrics',
    _ => 'Search suggestions',
  };
}

class PluginManager extends ChangeNotifier {
  late final Directory _dir;
  late final SharedPreferences _prefs;
  String repo = '', tag = '';
  List<PluginInfo> catalogue = [];
  final Map<String, String> loaded = {}; // id -> type
  final Set<String> busy = {};
  final Set<String> updates = {};
  final Map<String, String> errors = {};
  Map<String, Json> _assets = {};

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    _dir = Directory('${(await getApplicationSupportDirectory()).path}/plugins');
    await _dir.create(recursive: true);
    final repoJson = jsonDecode(await rootBundle.loadString('assets/repository.json')) as Json;
    repo = repoJson['repo'] as String;
    tag = repoJson['tag'] as String;
    catalogue = (repoJson['plugins'] as List)
        .map((p) => PluginInfo((p as Map).cast<String, dynamic>()))
        .toList();
    final installed = await _native({'op': 'list', 'dir': _dir.path}) as List;
    await Future.wait(installed.map((m) => _load((m as Map)['id'] as String)));
    notifyListeners();
  }

  Future<void> _load(String id) async {
    try {
      final m = await _native({'op': 'load', 'id': id, 'dir': _dir.path}) as Map;
      loaded[id] = m['type'] as String;
      errors.remove(id);
    } catch (e) {
      errors[id] = '$e';
    }
  }

  List<String> ofType(String type) {
    final ids = loaded.entries.where((e) => e.value == type).map((e) => e.key).toList();
    final preferred = _prefs.getString('source');
    ids.sort((a, b) {
      if (a == preferred) return -1;
      if (b == preferred) return 1;
      return a.compareTo(b);
    });
    return ids;
  }

  String? get preferredSource => ofType('content-resolver').firstOrNull;
  Future<void> setPreferredSource(String id) async {
    await _prefs.setString('source', id);
    notifyListeners();
  }

  String nameOf(String id) =>
      catalogue.where((p) => p.id == id).map((p) => p.name).firstOrNull ?? id;

  /// Reads the newest release so updates and checksums come from GitHub.
  Future<void> refreshRepository() async {
    final r = await http
        .get(
          Uri.parse('https://api.github.com/repos/$repo/releases/latest'),
          headers: {'Accept': 'application/vnd.github+json'},
        )
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw PluginException('Repository returned ${r.statusCode}');
    final j = jsonDecode(r.body) as Json;
    tag = j['tag_name'] as String;
    _assets = {
      for (final a in (j['assets'] as List).cast<Map>())
        a['name'] as String: a.cast<String, dynamic>(),
    };
    updates.clear();
    for (final p in catalogue) {
      final digest = _assets[p.asset]?['digest'] as String?;
      final have = _prefs.getString('digest.${p.id}');
      if (loaded.containsKey(p.id) && digest != null && have != null && digest != have) {
        updates.add(p.id);
      }
    }
    notifyListeners();
  }

  Future<void> install(PluginInfo p) async {
    if (!busy.add(p.id)) return;
    errors.remove(p.id);
    notifyListeners();
    try {
      final url =
          _assets[p.asset]?['browser_download_url'] as String? ??
          'https://github.com/$repo/releases/download/$tag/${p.asset}';
      final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 60));
      if (r.statusCode != 200) throw PluginException('Download failed (${r.statusCode})');
      final digest = 'sha256:${sha256.convert(r.bodyBytes)}';
      final expected = _assets[p.asset]?['digest'] as String?;
      if (expected != null && expected != digest) {
        throw PluginException('Checksum did not match; not installed');
      }
      final tmp = File('${(await getTemporaryDirectory()).path}/${p.asset}');
      await tmp.writeAsBytes(r.bodyBytes);
      final m = await _native({'op': 'install', 'file': tmp.path, 'dir': _dir.path}) as Map;
      await tmp.delete();
      if (m['id'] != p.id) {
        await _native({'op': 'remove', 'id': m['id'], 'dir': _dir.path});
        throw PluginException('Unexpected plugin id ${m['id']}');
      }
      await _prefs.setString('digest.${p.id}', digest);
      updates.remove(p.id);
      await _load(p.id);
    } catch (e) {
      errors[p.id] = '$e';
    } finally {
      busy.remove(p.id);
      notifyListeners();
    }
  }

  Future<void> installAll() async {
    for (final p in catalogue) {
      if (!loaded.containsKey(p.id) || updates.contains(p.id)) await install(p);
    }
  }

  Future<void> remove(String id) async {
    await _native({'op': 'remove', 'id': id, 'dir': _dir.path});
    loaded.remove(id);
    updates.remove(id);
    notifyListeners();
  }

  // ---- Calls --------------------------------------------------------------

  Future<dynamic> _call(String id, String kind, dynamic command) async {
    final r = await _native({
      'op': 'call',
      'id': id,
      'request': {kind: command},
    }).timeout(const Duration(seconds: 45));
    return r is Map ? r['data'] : null;
  }

  Future<dynamic> _resolver(String id, dynamic command) => _call(id, 'ContentResolver', command);

  Future<List<Section>> home() async {
    final id = preferredSource;
    if (id == null) return [];
    final data = await _resolver(id, 'GetHomeSections') as List;
    return [
      for (final s in data.cast<Map>())
        if (Entry.list(s['items']) case final items when items.isNotEmpty)
          Section('${s['title']}', items),
    ];
  }

  Future<List<Entry>> search(String query, String filter, {String? source}) async {
    final ids = source != null ? [source] : ofType('content-resolver');
    Object? failure;
    final results = await Future.wait(
      ids.map((id) async {
        try {
          final d = await _resolver(id, {
            'Search': {'query': query, 'filter': filter, 'page_token': null},
          }) as Map;
          return Entry.list(d['items']);
        } catch (e) {
          failure = e;
          return <Entry>[];
        }
      }),
    );
    final all = results.expand((r) => r).toList();
    if (all.isEmpty && failure != null) throw failure!;
    return all;
  }

  Future<List<String>> suggest(String query) async {
    final out = <String>{};
    await Future.wait(
      ofType('search-suggestion-provider').map((id) async {
        try {
          final d = await _call(id, 'SearchSuggestionProvider', {
            'GetSuggestions': {'query': query, 'limit': 5, 'include_entities': true},
          }) as List;
          for (final s in d.cast<Map>()) {
            out.add(s['type'] == 'Query' ? '${s['data']}' : '${(s['data'] as Map)['title']}');
          }
        } catch (_) {
          // Suggestions are optional; a failing provider is simply left out.
        }
      }),
    );
    return out.take(10).toList();
  }

  Future<Collection> open(Entry e) async {
    final id = e.id.split('::').first;
    final data = (await _resolver(id, {
      switch (e.kind) {
        EntryKind.album => 'GetAlbumDetails',
        EntryKind.artist => 'GetArtistDetails',
        _ => 'GetPlaylistDetails',
      }: {
        'id': e.id,
      },
    }) as Map).cast<String, dynamic>();
    final rows = e.kind == EntryKind.artist
        ? data['top_tracks'] as List
        : (data['tracks'] as Map)['items'] as List;
    return Collection(
      e.title,
      e.subtitle,
      e.art,
      rows.map((t) => Track.fromPlugin((t as Map).cast<String, dynamic>())).toList(),
      e.kind == EntryKind.artist
          ? [
              for (final a in ((data['albums'] as Map)['items'] as List))
                ?Entry.fromPlugin({'type': 'Album', 'data': a}),
            ]
          : const [],
    );
  }

  Future<List<({String provider, String id, String title, String? art})>> charts() async {
    final out = <({String provider, String id, String title, String? art})>[];
    for (final p in ofType('chart-provider')) {
      final d = await _call(p, 'ChartProvider', 'GetCharts') as List;
      for (final c in d.cast<Map>()) {
        out.add((
          provider: p,
          id: '${c['id']}',
          title: '${c['title']}',
          art: (c['thumbnail'] as Map?)?['url'] as String?,
        ));
      }
    }
    return out;
  }

  Future<Collection> chart(String provider, String id, String title) async {
    final d = await _call(provider, 'ChartProvider', {
      'GetChartDetails': {'id': id},
    }) as List;
    final tracks = [for (final c in d.cast<Map>()) ?Entry.fromPlugin(c['item'])?.track];
    return Collection(title, nameOf(provider), tracks.firstOrNull?.art, tracks);
  }

  /// Songs similar to [t]; empty when the source has none.
  Future<List<Track>> radio(Track t) async {
    if (loaded[t.source] != 'content-resolver') return [];
    final d = await _resolver(t.source, {
      'GetRadioTracks': {'id': t.id, 'page_token': null},
    }) as Map;
    return (d['items'] as List)
        .map((x) => Track.fromPlugin((x as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<({String url, Map<String, String> headers})> stream(Track t) async {
    if (loaded[t.source] == 'content-resolver') {
      try {
        return await _streams(t.source, t.id);
      } catch (_) {
        if (ofType('content-resolver').length < 2) rethrow;
      }
    }
    final match = await _match(t);
    return _streams(match.source, match.id);
  }

  Future<({String url, Map<String, String> headers})> _streams(String plugin, String id) async {
    final d = (await _resolver(plugin, {
      'GetStreams': {'id': id},
    }) as List).cast<Map>();
    if (d.isEmpty) throw PluginException('No audio found for this song');
    const rank = {'Low': 0, 'Medium': 1, 'High': 2, 'Lossless': 3};
    d.sort((a, b) => (rank[b['quality']] ?? 0).compareTo(rank[a['quality']] ?? 0));
    return (
      url: d.first['url'] as String,
      headers: {for (final h in (d.first['headers'] as List? ?? [])) '${h[0]}': '${h[1]}'},
    );
  }

  /// Finds the closest playable song for charts and imported playlists.
  Future<Track> _match(Track t) async {
    for (final id in ofType('content-resolver')) {
      if (id == t.source) continue;
      try {
        final found =
            (await search(
                '${t.title} ${t.artist}',
                'Track',
                source: id,
              )).map((e) => e.track).whereType<Track>().toList()
              ..sort((a, b) => matchScore(t, b).compareTo(matchScore(t, a)));
        if (found.isNotEmpty && matchScore(t, found.first) >= 2) return found.first;
      } catch (_) {
        // Try the next source.
      }
    }
    throw PluginException(
      ofType('content-resolver').isEmpty
          ? 'Install a music source in Plugins first'
          : 'Could not find "${t.title}" in your music sources',
    );
  }

  Future<SongLyrics?> lyrics(Track t) async {
    Object? failure;
    for (final id in ofType('lyrics-provider')) {
      try {
        final d = await _call(id, 'LyricsProvider', {
          'GetLyrics': {
            'metadata': {
              'title': t.title,
              'artist': t.artist,
              'album': t.album,
              'duration_ms': t.durationMs,
            },
          },
        });
        if (d is List && d.isNotEmpty) {
          return SongLyrics.fromPlugin(
            (d[0] as Map).cast(),
            (d[1] as Map?)?.cast<String, dynamic>(),
          );
        }
      } catch (e) {
        failure = e;
      }
    }
    if (failure != null) throw failure;
    return null;
  }

  // Some importers claim every link, so match on the site name first.
  static const _hosts = {
    'spotifyimporter': ['spotify.com'],
    'applemusicimporter': ['music.apple.com'],
    'ytmusicimporter': ['youtube.com', 'youtu.be'],
    'jiosaavnimporter': ['jiosaavn.com', 'saavn.com'],
  };

  Future<Playlist> importFrom(String url) async {
    final host = Uri.tryParse(url)?.host ?? '';
    for (final id in ofType('content-importer')) {
      final sites = _hosts[id.split('.').last];
      if (sites != null && !sites.any((s) => host == s || host.endsWith('.$s'))) continue;
      final ok = await _call(id, 'ContentImporter', {
        'CanHandleUrl': {'url': url},
      });
      if (ok != true) continue;
      final info = await _call(id, 'ContentImporter', {
        'GetCollectionInfo': {'url': url},
      }) as Map;
      final rows = await _call(id, 'ContentImporter', {
        'GetTracks': {'url': url},
      }) as List;
      return Playlist(
        DateTime.now().microsecondsSinceEpoch.toString(),
        '${info['title']}',
        rows.map((r) => Track.fromImport((r as Map).cast<String, dynamic>())).toList(),
      );
    }
    throw PluginException('No installed importer supports this link');
  }
}
