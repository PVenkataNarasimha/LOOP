import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'plugin_repo.dart';

// ---- Native bridge --------------------------------------------------------

typedef _CallC = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

String _nativeSync(String input) {
  // LOOP_NATIVE lets desktop tests load the host built for the computer.
  final lib = DynamicLibrary.open(Platform.environment['LOOP_NATIVE'] ?? 'libloop_native.so');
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

class PluginManager extends ChangeNotifier {
  late final Directory _dir;
  late final SharedPreferences _prefs;
  List<PluginRepo> repos = [];
  final Map<String, PluginInfo> installed = {};
  final Map<String, String> loaded = {}; // id -> type
  final Set<String> busy = {};
  final Set<String> updates = {};
  final Map<String, String> errors = {};
  final Map<String, Map<String, String>> _digests = {}; // release -> file -> digest

  /// Plugins the user turned off: installed, but not loaded.
  final Set<String> disabled = {};

  /// Recent loads, calls and errors of each plugin, newest last.
  final Map<String, List<PluginLog>> logs = {};

  void _log(String id, String what, {Duration? took, String? error}) {
    final l = logs[id] ??= [];
    l.add(PluginLog(DateTime.now(), what, took, error));
    if (l.length > 60) l.removeAt(0);
    if (error != null) debugPrint('LOOP plugin $id: $what failed: $error');
  }

  /// Every plugin offered, where the first repository wins for a repeated id.
  List<PluginInfo> get catalogue {
    final seen = <String>{};
    return [
      for (final r in repos)
        for (final p in r.plugins)
          if (seen.add(p.id)) p,
    ];
  }

  /// Completes when the installed plugins have been loaded; calls wait for it.
  Future<void> ready = Future.value();

  /// True while plugins are still being loaded after start-up.
  bool loading = false;

  /// Reads settings and the list of installed plugins: quick, so LOOP can show
  /// its screen; [loadAll] then loads the plugins themselves in the background.
  /// Reads installed plugins. [home] replaces the app's own folder in tests.
  Future<void> prepare({Directory? home}) async {
    _prefs = await SharedPreferences.getInstance();
    _dir = Directory('${(home ?? await getApplicationSupportDirectory()).path}/plugins');
    await _dir.create(recursive: true);
    await _readRepos();
    disabled.addAll(_prefs.getStringList('plugins.disabled') ?? const []);
    final found = await _native({'op': 'list', 'dir': _dir.path}) as List;
    for (final m in found) {
      final info = _fromManifest(m as Map);
      installed[info.id] = info;
      await _readCaps(info.id);
    }
    _findUpdates();
  }

  /// What each installed plugin allows, read from its manifest.
  final Map<String, SourceCaps> caps = {};

  /// The host keeps the manifest as the plugin shipped it, so optional fields
  /// the host does not know about are read here.
  Future<void> _readCaps(String id) async {
    try {
      final j = jsonDecode(await File('${_dir.path}/$id/manifest.json').readAsString());
      caps[id] = SourceCaps.fromManifest(j).withLinks(caps[id]?.downloadLinks ?? false);
    } catch (_) {
      caps[id] = const SourceCaps();
    }
  }

  /// Whether the plugin exports the optional `get-downloads` function.
  /// Plugins made before it existed do not, and keep working for streaming.
  Future<void> _readExports(String id) async {
    try {
      final r = await _native({
        'op': 'call',
        'id': id,
        'request': {'ContentResolver': 'GetCapabilities'},
      });
      final links = r is Map && r['data'] is Map && (r['data'] as Map)['downloads'] == true;
      caps[id] = (caps[id] ?? const SourceCaps()).withLinks(links);
    } catch (_) {
      // An older host or plugin: no download links.
    }
  }

  /// What songs from [source] may be saved for offline listening.
  SourceCaps capsOf(String source) => caps[source] ?? const SourceCaps();

  /// A link for saving [t] to the phone, using the same plugin that plays it:
  ///
  /// 1. the plugin's own download links (`get-downloads`), when it has them;
  /// 2. otherwise the audio the plugin gives for playback, preferring one
  ///    whole file over a segmented (HLS/DASH) stream.
  ///
  /// Only a plugin whose manifest says `"download": false` stays streaming
  /// only; this throws [StreamOnlyException] for it.
  Future<StreamLink> downloadLink(Track t) async {
    if (loaded[t.source] != 'content-resolver') {
      throw PluginException('The music source of "${t.title}" is not available');
    }
    final c = capsOf(t.source);
    if (!c.canDownload) throw StreamOnlyException(nameOf(t.source));
    if (c.downloadLinks) {
      try {
        final d = await _resolver(t.source, {
          'GetDownloads': {'id': t.id},
        });
        final list = d is List ? d.cast<Map>() : const <Map>[];
        if (list.isNotEmpty) return _link(t.source, wholeFiles(list));
      } catch (_) {
        // Use the playback audio below.
      }
    }
    final d = (await _resolver(t.source, {
      'GetStreams': {'id': t.id},
    }) as List).cast<Map>();
    return _link(t.source, wholeFiles(d));
  }

  /// The streams that are one whole file, when there are any: a segmented
  /// playlist plays fine but cannot be saved as one song.
  @visibleForTesting
  static List<Map> wholeFiles(List<Map> d) {
    final files = [
      for (final s in d)
        if (!_segmented('${s['url'] ?? ''}', '${s['format'] ?? ''}')) s,
    ];
    return files.isEmpty ? d : files;
  }

  static bool _segmented(String url, String format) {
    final f = format.toLowerCase();
    final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
    return f.contains('hls') ||
        f.contains('dash') ||
        f.contains('m3u') ||
        path.endsWith('.m3u8') ||
        path.endsWith('.m3u') ||
        path.endsWith('.mpd');
  }

  Future<void> loadAll() {
    loading = true;
    notifyListeners();
    return ready =
        Future.wait([
          for (final id in installed.keys)
            if (!disabled.contains(id)) _load(id),
        ]).whenComplete(() {
          loading = false;
          notifyListeners();
        });
  }

  Future<void> init() async {
    await prepare();
    await loadAll();
  }

  Future<List<String>>? _updating;

  /// Updates tried by [autoUpdate] since LOOP started, so one that fails is
  /// not downloaded again every time the screen opens.
  final Set<String> _tried = {};

  /// Installs updates of installed plugins, so fixes (such as a source that
  /// changed how it streams) reach everyone; looks for them once a day.
  /// Returns the names of the plugins it updated.
  Future<List<String>> autoUpdate() =>
      _updating ??= _autoUpdate().whenComplete(() => _updating = null);

  Future<List<String>> _autoUpdate() async {
    await ready;
    await _checkForUpdates();
    return installUpdates(again: false);
  }

  /// Installs every update found; with [again] also those that failed before.
  Future<List<String>> installUpdates({bool again = true}) async {
    final done = <String>[];
    for (final p in catalogue.where((p) => updates.contains(p.id)).toList()) {
      if (!_tried.add('${p.id} ${p.version}') && !again) continue;
      final working = loaded.containsKey(p.id);
      await install(p);
      if (!updates.contains(p.id)) {
        done.add(p.name);
      } else if (working && errors[p.id] != null) {
        // The version already here still works: keep the failure in its log.
        _log(p.id, 'Update', error: errors.remove(p.id));
        notifyListeners();
      }
    }
    return done;
  }

  Future<void> _checkForUpdates() async {
    if (repos.isEmpty) return;
    final last = DateTime.fromMillisecondsSinceEpoch(_prefs.getInt('plugins.checked') ?? 0);
    if (DateTime.now().difference(last) < const Duration(days: 1)) return;
    try {
      if (await refreshRepos() < repos.length) {
        await _prefs.setInt('plugins.checked', DateTime.now().millisecondsSinceEpoch);
      }
    } catch (_) {
      // Offline: try again next launch.
    }
  }

  // ---- Search sources ---------------------------------------------------------

  /// Where search looks: [localSource], [allSources] or a music source plugin id.
  /// Null until the user has chosen.
  String? get searchSource => _prefs.getString('search.source');
  static const localSource = 'local', allSources = 'all';

  Future<void> setSearchSource(String source) async {
    await _prefs.setString('search.source', source);
    notifyListeners();
  }

  /// The search source to use now: the chosen one if it still works.
  String effectiveSearchSource() {
    final s = searchSource;
    if (s == localSource || s == allSources) return s!;
    if (s != null && loaded[s] == 'content-resolver') return s;
    return preferredSource ?? localSource;
  }

  final Map<String, (DateTime, List<Entry>)> _searchCache = {};

  /// How long the last online search took, for the performance page.
  Duration? lastSearch;

  static PluginInfo _fromManifest(Map m) => PluginInfo(
    '${m['id']}',
    '${m['name']}',
    '${m['type']}',
    '${m['version']}',
    '${m['description'] ?? ''}',
    '',
  );

  Future<void> _load(String id) async {
    final clock = Stopwatch()..start();
    try {
      final m = await _native({'op': 'load', 'id': id, 'dir': _dir.path}) as Map;
      loaded[id] = m['type'] as String;
      errors.remove(id);
      _log(id, 'Loaded', took: clock.elapsed);
      if (loaded[id] == 'content-resolver') await _readExports(id);
    } catch (e) {
      loaded.remove(id);
      errors[id] = '$e';
      _log(id, 'Load', took: clock.elapsed, error: '$e');
    }
  }

  /// Turns a plugin off without removing it, or back on.
  Future<void> setEnabled(String id, bool on) async {
    if (on) {
      disabled.remove(id);
      await _load(id);
    } else {
      disabled.add(id);
      loaded.remove(id);
      errors.remove(id);
      await _native({'op': 'unload', 'id': id});
      _log(id, 'Turned off');
    }
    await _prefs.setStringList('plugins.disabled', disabled.toList());
    notifyListeners();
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

  /// True for a source of videos in general rather than songs. Plugins do not
  /// say so themselves; their id or name does.
  bool isVideoSource(String id) =>
      '$id ${installed[id]?.name ?? ''}'.toLowerCase().contains('video');

  String nameOf(String id) =>
      installed[id]?.name ??
      catalogue.where((p) => p.id == id).map((p) => p.name).firstOrNull ??
      id;

  // ---- Repositories ---------------------------------------------------------

  Future<PluginRepo> _bundled() async {
    final j = jsonDecode(await rootBundle.loadString('assets/repository.json')) as Json;
    return PluginRepo.parse({
      ...j,
      'plugins': [
        for (final p in (j['plugins'] as List).cast<Map>())
          {
            ...p,
            'download_url':
                'https://github.com/${j['repo']}/releases/download/${j['tag']}/${p['asset']}',
          },
      ],
    }, defaultRepoUrl);
  }

  Future<void> _readRepos() async {
    final saved = _prefs.getString('repos');
    if (saved == null) {
      repos = [await _bundled()];
      return;
    }
    repos = [];
    for (final r in (jsonDecode(saved) as List).cast<Map>()) {
      try {
        repos.add(PluginRepo.parse(r, '${r['url']}'));
      } catch (_) {
        // Skip a repository that can no longer be read.
      }
    }
  }

  Future<void> _saveRepos() async {
    await _prefs.setString('repos', jsonEncode([for (final r in repos) r.toJson()]));
    _findUpdates();
    notifyListeners();
  }

  Future<Uint8List> _download(String url, int limit) async {
    final client = http.Client();
    try {
      final r = await client
          .send(http.Request('GET', Uri.parse(url)))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) throw PluginException('Download failed (${r.statusCode})');
      final out = BytesBuilder(copy: false);
      await for (final chunk in r.stream.timeout(const Duration(seconds: 30))) {
        out.add(chunk);
        if (out.length > limit) throw PluginException('The file is too large');
      }
      return out.takeBytes();
    } finally {
      client.close();
    }
  }

  Future<PluginRepo> _fetchRepo(String url) async {
    if (!isHttps(url)) throw PluginException('Use a link that starts with https://');
    final body = utf8.decode(await _download(url, 1024 * 1024), allowMalformed: true);
    try {
      return PluginRepo.parse(jsonDecode(body), url);
    } on FormatException catch (e) {
      throw PluginException(
        e.message.startsWith('Unexpected') ? 'This link is not a plugin repository' : e.message,
      );
    }
  }

  Future<PluginRepo> addRepo(String url) async {
    final clean = url.trim();
    if (repos.any((r) => r.url == clean)) throw PluginException('Already added');
    final repo = await _fetchRepo(clean);
    repos.add(repo);
    await _saveRepos();
    return repo;
  }

  Future<void> removeRepo(PluginRepo repo) async {
    repos.remove(repo);
    await _saveRepos();
  }

  Future<void> restoreDefaultRepo() async {
    if (repos.every((r) => r.url != defaultRepoUrl)) {
      repos.insert(0, await _bundled());
      await _saveRepos();
    }
  }

  /// Reloads every repository; returns how many could not be reached.
  Future<int> refreshRepos() async {
    var failed = 0;
    _digests.clear();
    final fresh = <PluginRepo>[];
    for (final r in List.of(repos)) {
      try {
        fresh.add(await _fetchRepo(r.url));
      } catch (_) {
        failed++;
        fresh.add(r);
      }
    }
    repos = fresh;
    await _saveRepos();
    _findUpdates(); // Newer versions in the fresh catalogue.
    for (final p in catalogue) {
      final have = _prefs.getString('digest.${p.id}');
      final now = installed[p.id];
      if (now == null || have == null || newerPlugin(now.version, p.version)) continue;
      final digest = await _digestFor(p.url);
      if (digest != null && digest != have) updates.add(p.id);
    }
    notifyListeners();
    return failed;
  }

  void _findUpdates() {
    updates
      ..clear()
      ..addAll([
        for (final p in catalogue)
          if (installed[p.id] case final have? when newerPlugin(p.version, have.version)) p.id,
      ]);
  }

  static final _release = RegExp(
    r'^https://github\.com/([\w.-]+/[\w.-]+)/releases/download/([^/]+)/([^/?]+)$',
  );

  /// GitHub publishes a checksum for each release file; other hosts do not.
  Future<String?> _digestFor(String url) async {
    final m = _release.firstMatch(url);
    if (m == null) return null;
    final key = '${m[1]}/${m[2]}';
    if (!_digests.containsKey(key)) {
      try {
        final body = await _download(
          'https://api.github.com/repos/${m[1]}/releases/tags/${m[2]}',
          2 * 1024 * 1024,
        );
        final j = jsonDecode(utf8.decode(body)) as Json;
        _digests[key] = {
          for (final a in (j['assets'] as List).cast<Map>())
            if (a['digest'] is String) '${a['name']}': a['digest'] as String,
        };
      } catch (_) {
        return null;
      }
    }
    return _digests[key]?[Uri.decodeComponent(m[3]!)];
  }

  // ---- Installing -----------------------------------------------------------

  Future<void> install(PluginInfo p) async {
    if (!busy.add(p.id)) return;
    errors.remove(p.id);
    notifyListeners();
    final tmp = File('${(await getTemporaryDirectory()).path}/${p.id}.bex');
    try {
      final bytes = await _download(p.url, 20 * 1024 * 1024);
      final digest = 'sha256:${sha256.convert(bytes)}';
      final expected = await _digestFor(p.url);
      if (expected != null && expected != digest) {
        throw PluginException('Checksum did not match; not installed');
      }
      await tmp.writeAsBytes(bytes);
      final m = await _native({'op': 'inspect', 'file': tmp.path}) as Map;
      if (m['id'] != p.id) throw PluginException('The file is a different plugin (${m['id']})');
      await _install(tmp.path, digest);
    } catch (e) {
      errors[p.id] = '$e';
    } finally {
      if (await tmp.exists()) await tmp.delete();
      busy.remove(p.id);
      notifyListeners();
    }
  }

  Future<PluginInfo> _install(String path, String? digest) async {
    final info = _fromManifest(
      await _native({'op': 'install', 'file': path, 'dir': _dir.path}) as Map,
    );
    installed[info.id] = info;
    await _readCaps(info.id);
    if (digest == null) {
      await _prefs.remove('digest.${info.id}');
    } else {
      await _prefs.setString('digest.${info.id}', digest);
    }
    updates.remove(info.id);
    _log(info.id, 'Installed version ${info.version}');
    if (!disabled.contains(info.id)) await _load(info.id);
    return info;
  }

  /// Reads a .bex file chosen by the user, without installing it.
  Future<PluginInfo> inspectFile(String path) async =>
      _fromManifest(await _native({'op': 'inspect', 'file': path}) as Map);

  Future<void> installFile(String path) async {
    // No checksum is kept for the user's own file, so only a newer version of
    // the plugin replaces it, not a different build of the same one.
    final info = await _install(path, null);
    notifyListeners();
    if (errors[info.id] != null) throw PluginException(errors[info.id]!);
  }

  /// Adds missing repositories and plugins; returns how many plugins failed.
  Future<int> restore(List<PluginRepo> more, List<String> ids) async {
    for (final r in more) {
      if (repos.every((x) => x.url != r.url)) repos.add(r);
    }
    await _saveRepos();
    final wanted = ids.where((id) => !installed.containsKey(id)).toSet();
    for (final p in catalogue.where((p) => wanted.contains(p.id))) {
      await install(p);
    }
    return wanted.where((id) => !installed.containsKey(id)).length;
  }

  Future<void> installAll(List<PluginInfo> list) async {
    for (final p in list) {
      if (!installed.containsKey(p.id) || updates.contains(p.id)) await install(p);
    }
  }

  Future<void> remove(String id) async {
    await _native({'op': 'remove', 'id': id, 'dir': _dir.path});
    installed.remove(id);
    loaded.remove(id);
    errors.remove(id);
    updates.remove(id);
    logs.remove(id);
    caps.remove(id);
    if (disabled.remove(id)) await _prefs.setStringList('plugins.disabled', disabled.toList());
    await _prefs.remove('digest.$id');
    notifyListeners();
  }

  // ---- Calls --------------------------------------------------------------

  Future<dynamic> _call(String id, String kind, dynamic command) async {
    await ready;
    final what = command is Map && command.isNotEmpty ? '${command.keys.first}' : '$command';
    final clock = Stopwatch()..start();
    try {
      final r = await _native({
        'op': 'call',
        'id': id,
        'request': {kind: command},
      }).timeout(const Duration(seconds: 45));
      _log(id, what, took: clock.elapsed);
      return r is Map ? r['data'] : null;
    } catch (e) {
      _log(id, what, took: clock.elapsed, error: e is TimeoutException ? 'Timed out' : '$e');
      rethrow;
    }
  }

  Future<dynamic> _resolver(String id, dynamic command) => _call(id, 'ContentResolver', command);

  Future<List<Section>> home() async {
    final id = preferredSource;
    if (id == null) return [];
    final data = await _resolver(id, 'GetHomeSections') as List;
    return [
      for (final s in data.cast<Map>())
        if (Entry.list(s['items']) case final items
            when items.isNotEmpty && !isBrowseSection('${s['title']}'))
          Section('${s['title']}', items),
    ];
  }

  /// Searches one source, or every music source when [source] is null, and
  /// returns the results together. Throws when nothing was found and a
  /// source failed. See [searchOne] for one source with its own status.
  Future<List<Entry>> search(String query, String filter, {String? source}) async {
    final ids = source != null ? [source] : ofType('content-resolver');
    final clock = Stopwatch()..start();
    final results = await Future.wait([for (final id in ids) searchOne(id, query, filter)]);
    lastSearch = clock.elapsed;
    final all = [for (final r in results) ...r.items];
    if (all.isEmpty) {
      final failure = results.map((r) => r.error).nonNulls.firstOrNull;
      if (failure != null) throw failure;
    }
    return all;
  }

  /// Searches one music source. Never throws: a failure, a source that is not
  /// running, or one slower than [timeout] comes back as [SourceResult.error],
  /// so one slow source never holds back the others. Results are kept for
  /// five minutes, so going back and forth is instant.
  Future<SourceResult> searchOne(
    String id,
    String query,
    String filter, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final key = '$id|$filter|${query.trim().toLowerCase()}';
    final hit = _searchCache[key];
    if (hit != null && DateTime.now().difference(hit.$1) < const Duration(minutes: 5)) {
      return SourceResult(id, hit.$2);
    }
    if (loaded[id] != 'content-resolver') {
      return SourceResult(
        id,
        const [],
        PluginException(
          disabled.contains(id)
              ? '${nameOf(id)} is turned off'
              : errors[id] != null
              ? '${nameOf(id)} is not working: ${errors[id]}'
              : '${nameOf(id)} is not available',
        ),
      );
    }
    try {
      final d = await _resolver(id, {
        'Search': {'query': query, 'filter': filter, 'page_token': null},
      }).timeout(timeout) as Map;
      final seen = <String>{};
      final items = [
        for (final e in Entry.list(d['items']))
          if (seen.add(e.id)) e,
      ];
      if (_searchCache.length > 60) _searchCache.remove(_searchCache.keys.first);
      _searchCache[key] = (DateTime.now(), items);
      return SourceResult(id, items);
    } on TimeoutException {
      return SourceResult(id, const [], PluginException('${nameOf(id)} took too long to answer'));
    } catch (e) {
      return SourceResult(id, const [], e);
    }
  }

  /// Suggestions with pictures first, then plain text.
  Future<List<Suggestion>> suggest(String query) async {
    final found = <String, Suggestion>{};
    await Future.wait(
      ofType('search-suggestion-provider').map((id) async {
        try {
          final d = await _call(id, 'SearchSuggestionProvider', {
            'GetSuggestions': {'query': query, 'limit': 5, 'include_entities': true},
          }) as List;
          for (final s in d.map(Suggestion.fromPlugin).whereType<Suggestion>()) {
            final key = '${s.kind?.name}|${s.title.toLowerCase()}|${s.subtitle.toLowerCase()}';
            if (found[key]?.art == null) found[key] = s;
          }
        } catch (_) {
          // Suggestions are optional; a failing provider is simply left out.
        }
      }),
    );
    int rank(Suggestion s) => s.art != null ? 0 : (s.kind != null ? 2 : 1);
    final list = found.values.toList();
    return [for (var r = 0; r < 3; r++) ...list.where((s) => rank(s) == r)].take(12).toList();
  }

  /// Looks up a cover for a song that came without one: the same song's
  /// cover from another source, verified with [sameSong] (title, artist and
  /// length). Null rather than a cover of a different song.
  Future<String?> artFor(Track t) async {
    try {
      final found = await alternative(t);
      return found?.art;
    } catch (_) {
      return null;
    }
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
  /// Similar songs. Reads further pages, then asks for songs similar to the
  /// first finds, until there are [want] of them.
  ///
  /// [quick] asks once only, and searches the artist if that finds nothing: a
  /// source answers one request at a time, so a full search holds up others.
  Future<List<Track>> radio(Track t, {int want = 30, bool quick = false}) async {
    final seen = {t.id};
    final found = <Track>[];
    void take(Object? items) {
      for (final x in (items as List? ?? const [])) {
        final track = Track.fromPlugin((x as Map).cast<String, dynamic>());
        if (seen.add(track.id) && found.length < want) found.add(track);
      }
    }

    Future<String?> page(Track seed, String? token) async {
      if (loaded[seed.source] != 'content-resolver') return null;
      final d = await _resolver(seed.source, {
        'GetRadioTracks': {'id': seed.id, 'page_token': token},
      }) as Map;
      take(d['items']);
      final next = d['next_page_token'];
      return next is String && next.isNotEmpty ? next : null;
    }

    String? token = await page(t, null);
    if (quick && found.isNotEmpty) return found;
    for (var i = 0; i < 4 && token != null && found.length < want; i++) {
      try {
        token = await page(t, token);
      } catch (_) {
        break;
      }
    }
    for (var i = 0; i < found.length && i < 6 && found.length < want; i++) {
      try {
        await page(found[i], null);
      } catch (_) {
        // One bad seed should not stop the rest.
      }
    }
    if (found.length < want && t.artist.isNotEmpty && loaded[t.source] == 'content-resolver') {
      try {
        for (final e in await search(t.artist, 'Track', source: t.source)) {
          if (e.track case final track? when seen.add(track.id) && found.length < want) {
            found.add(track);
          }
        }
      } catch (_) {}
    }
    return found;
  }

  /// A playable link for [t] from its own source. Songs from imported
  /// playlists and charts ("match::") are first found in a music source.
  /// When the song's source cannot answer this throws; the player then looks
  /// for the same song elsewhere with [alternative].
  Future<StreamLink> stream(Track t) async {
    if (loaded[t.source] == 'content-resolver') return _streams(t.source, t.id);
    if (t.source == 'match') {
      final match = await _match(t);
      return _streams(match.source, match.id);
    }
    throw PluginException(
      installed.containsKey(t.source)
          ? '${nameOf(t.source)} is turned off or not working'
          : 'The music source of "${t.title}" is not installed',
    );
  }

  /// Stream quality the listener prefers: [StreamQuality.best] by default.
  StreamQuality get quality =>
      StreamQuality.values.asNameMap()[_prefs.getString('audio.quality')] ?? StreamQuality.best;
  Future<void> setQuality(StreamQuality q) async {
    await _prefs.setString('audio.quality', q.name);
    notifyListeners();
  }

  Future<StreamLink> _streams(String plugin, String id) async {
    final d = (await _resolver(plugin, {
      'GetStreams': {'id': id},
    }) as List).cast<Map>();
    return _link(plugin, d);
  }

  StreamLink _link(String plugin, List<Map> d) {
    final usable = d.where((s) => isHttpUrl(s['url'])).toList();
    if (usable.isEmpty) {
      throw PluginException(
        d.isEmpty ? 'No audio found for this song' : 'The audio link is invalid',
      );
    }
    final s = pickStream(usable, quality);
    final expires = s['expires_at'];
    return StreamLink(
      plugin,
      s['url'] as String,
      {for (final h in (s['headers'] as List? ?? [])) '${h[0]}': '${h[1]}'},
      '${s['format'] ?? ''}',
      expires is int ? DateTime.fromMillisecondsSinceEpoch(expires * 1000) : null,
    );
  }

  /// The same song from another enabled music source, checked with
  /// [sameSong] so a different song is never played in its place. Null when
  /// no source has a verified match. Sources in [exclude] are skipped.
  Future<Track?> alternative(
    Track t, {
    Set<String> exclude = const {},
    bool Function(String source)? only,
  }) async {
    final query = '${searchTitle(t)} ${mainArtist(t) ?? ''}'.trim();
    for (final id in ofType('content-resolver')) {
      if (exclude.contains(id) || (only != null && !only(id))) continue;
      final r = await searchOne(id, query, 'Track', timeout: const Duration(seconds: 15));
      final found = [
        for (final e in r.items)
          if (e.track case final c? when c.id != t.id && sameSong(t, c)) c,
      ]..sort((a, b) => matchScore(t, b).compareTo(matchScore(t, a)));
      if (found.isNotEmpty) return found.first;
    }
    return null;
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
        // A shared artist alone is not enough: the title must match too.
        final same = found.where((c) => sameSong(t, c));
        if (same.isNotEmpty) return same.first;
        if (found.isNotEmpty && matchScore(t, found.first) >= 4) return found.first;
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
        info['thumbnail_url'] as String?,
      );
    }
    throw PluginException('No installed importer supports this link');
  }
}

/// A link to a song's audio, as a music source gave it.
class StreamLink {
  const StreamLink(this.source, this.url, this.headers, [this.format = '', this.expires]);

  /// The plugin that gave the link.
  final String source;
  final String url;
  final Map<String, String> headers;

  /// The container or codec the source reported, such as "mp4" or "webm".
  final String format;

  /// When the source said the link stops working, if it did.
  final DateTime? expires;
}

enum StreamQuality {
  best('Best available', 'Highest quality the source offers'),
  normal('Normal', 'Medium quality when offered; uses less data'),
  saver('Data saver', 'Lowest quality the source offers');

  const StreamQuality(this.label, this.detail);
  final String label, detail;
}

bool isHttpUrl(Object? url) {
  final u = url is String ? Uri.tryParse(url) : null;
  return u != null && (u.scheme == 'https' || u.scheme == 'http') && u.host.isNotEmpty;
}

/// The stream closest to [q] from a source's list (at least one entry).
Map pickStream(List<Map> streams, StreamQuality q) {
  const rank = {'Low': 0, 'Medium': 1, 'High': 2, 'Lossless': 3};
  final sorted = List.of(streams)
    ..sort((a, b) => (rank[b['quality']] ?? 0).compareTo(rank[a['quality']] ?? 0));
  return switch (q) {
    StreamQuality.best => sorted.first,
    StreamQuality.saver => sorted.last,
    StreamQuality.normal =>
      sorted.where((s) => (rank[s['quality']] ?? 0) <= 1).firstOrNull ?? sorted.last,
  };
}

/// What one music source returned for a search.
class SourceResult {
  const SourceResult(this.source, this.items, [this.error]);
  final String source;
  final List<Entry> items;

  /// Why it failed; null when it answered (even with nothing).
  final Object? error;
}

/// True for a home section that only lists categories to browse (moods,
/// genres), which LOOP's Home leaves out in favour of personal sections.
bool isBrowseSection(String title) =>
    RegExp(r'brows|categor|moods?\b|genres?\b', caseSensitive: false).hasMatch(title);

/// How songs from a music source are saved for offline listening.
///
/// Every music source can download by default: LOOP saves the same audio
/// the plugin gives for playback, or uses the plugin's own links when it
/// exports the optional `get-downloads` function ([downloadLinks]). A plugin
/// author can keep a source streaming only in its manifest:
///
/// ```json
/// "capabilities": { "download": false }
/// ```
class SourceCaps {
  const SourceCaps({this.download = true, this.offlineCache = true, this.downloadLinks = false});

  /// Songs may be saved from the playback audio.
  final bool download;

  /// The manifest allows keeping frequently played songs (Smart downloads).
  final bool offlineCache;

  /// The plugin exports `get-downloads`.
  final bool downloadLinks;

  /// Songs may be saved permanently by the listener.
  bool get canDownload => download || downloadLinks;

  /// Songs may be kept automatically by Smart downloads.
  bool get canCache => canDownload || offlineCache;

  /// How a song is saved, for the plugin page; null for streaming only.
  String? get method => downloadLinks
      ? 'Download links from the plugin'
      : download
      ? 'Saves songs from the plugin\'s stream'
      : offlineCache
      ? 'Offline copies only'
      : null;

  SourceCaps withLinks(bool links) =>
      SourceCaps(download: download, offlineCache: offlineCache, downloadLinks: links);

  factory SourceCaps.fromManifest(Object? manifest) {
    final c = manifest is Map ? manifest['capabilities'] : null;
    if (c is! Map) return const SourceCaps();
    final download = c['download'] != false;
    final cache = c['offline_cache'];
    return SourceCaps(download: download, offlineCache: cache is bool ? cache : download);
  }
}

/// A song's source plays it but does not allow saving it.
class StreamOnlyException extends PluginException {
  StreamOnlyException(String source)
    : super('$source supports streaming only. Try another source or import a music file.');
}

/// One entry in a plugin's log.
class PluginLog {
  const PluginLog(this.at, this.what, this.took, this.error);
  final DateTime at;
  final String what;
  final Duration? took;
  final String? error;
}
