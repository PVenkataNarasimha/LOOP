import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'device.dart';
import 'library.dart';
import 'models.dart';
import 'plugins.dart';

enum DownloadState { queued, downloading, paused, failed, done }

/// Saved by the listener, or kept automatically by Smart downloads.
enum DownloadKind { manual, smart }

/// Whether a song can be saved for offline listening, and why not.
enum DownloadSupport {
  /// The song's source allows downloads.
  allowed,

  /// A file on this phone; it already plays offline.
  onPhone,

  /// The source has not declared that its songs may be saved.
  notOffered,

  /// The song's source is not installed or not running.
  unavailable,
}

/// Space kept free on the phone, whatever the downloads settings say.
const minFreeBytes = 200 << 20;

/// One song saved, or being saved, for offline listening.
class DownloadItem {
  DownloadItem({
    required this.track,
    required this.kind,
    this.state = DownloadState.queued,
    this.received = 0,
    this.total,
    this.error,
    this.file,
    this.artFile,
    DateTime? added,
    this.finished,
    this.replaces,
    Iterable<String> alsoFor = const [],
  }) : added = added ?? DateTime.now(),
       alsoFor = {...alsoFor};

  /// The song this download stands in for, when it was saved from another
  /// source after the listener agreed: the same recording, checked with
  /// [sameSong], from a source that allows saving it.
  final String? replaces;

  /// More songs from other sources that this file also plays for: the same
  /// recording, matched when their own source would not give its audio.
  final Set<String> alsoFor;

  /// Whether this file plays for the song with [id] from another source.
  bool standsFor(String id) => replaces == id || alsoFor.contains(id);

  final Track track;
  DownloadKind kind;
  DownloadState state;

  /// Bytes written so far, and the whole size when the server said.
  int received;
  int? total;
  String? error;

  /// File names inside the downloads folder.
  String? file, artFile;
  final DateTime added;
  DateTime? finished;

  /// Bytes a second, measured while downloading; 0 otherwise.
  double speed = 0;

  String get id => track.id;
  bool get active => state == DownloadState.queued || state == DownloadState.downloading;

  /// 0 to 1, or null while the size is unknown.
  double? get progress {
    final t = total;
    if (state == DownloadState.done) return 1;
    return t == null || t <= 0 ? null : (received / t).clamp(0.0, 1.0);
  }

  /// Time left at the current speed, when it can be worked out.
  Duration? get remaining {
    final t = total;
    if (state != DownloadState.downloading || t == null || speed < 1) return null;
    return Duration(seconds: ((t - received) / speed).ceil());
  }

  Json toJson() => {
    'track': track.toJson(),
    'kind': kind.name,
    // A download in progress when LOOP closed carries on as queued.
    'state': (state == DownloadState.downloading ? DownloadState.queued : state).name,
    'received': received,
    'total': total,
    'error': error,
    'file': file,
    'artFile': artFile,
    'added': added.millisecondsSinceEpoch,
    'finished': finished?.millisecondsSinceEpoch,
    if (replaces != null) 'replaces': replaces,
    if (alsoFor.isNotEmpty) 'alsoFor': alsoFor.toList(),
  };

  static DownloadItem? fromJson(Json j) {
    try {
      return DownloadItem(
        track: Track.fromJson((j['track'] as Map).cast<String, dynamic>()),
        kind: DownloadKind.values.asNameMap()[j['kind']] ?? DownloadKind.manual,
        state: DownloadState.values.asNameMap()[j['state']] ?? DownloadState.failed,
        received: j['received'] as int? ?? 0,
        total: j['total'] as int?,
        error: j['error'] as String?,
        file: j['file'] as String?,
        artFile: j['artFile'] as String?,
        added: DateTime.fromMillisecondsSinceEpoch(j['added'] as int? ?? 0),
        finished: j['finished'] is int
            ? DateTime.fromMillisecondsSinceEpoch(j['finished'] as int)
            : null,
        replaces: j['replaces'] as String?,
        alsoFor: [for (final id in j['alsoFor'] as List? ?? const []) '$id'],
      );
    } catch (_) {
      return null;
    }
  }
}

const notAFile =
    'This source gives a live stream playlist, not a file, so the song cannot be saved.';
const notAudio = 'The source did not send an audio file, so nothing was saved.';

/// HLS and DASH links point at playlists of pieces, not a song file.
bool isPlaylistLink(String url, String format) {
  final f = format.toLowerCase();
  final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
  return f.contains('hls') ||
      f.contains('dash') ||
      f.contains('m3u') ||
      path.endsWith('.m3u8') ||
      path.endsWith('.m3u') ||
      path.endsWith('.mpd');
}

bool isPlaylistType(String type) {
  final t = type.toLowerCase();
  return t.contains('mpegurl') || t.contains('dash+xml');
}

/// Whether a server's content type can be a song file. Servers that give no
/// type, or a generic binary one, are checked by the file's first bytes.
bool isAudioType(String? type) {
  if (type == null || type.isEmpty) return true;
  final t = type.toLowerCase();
  if (isPlaylistType(t)) return false;
  return t.startsWith('audio/') ||
      t.startsWith('video/mp4') ||
      t.startsWith('video/webm') ||
      t.contains('octet-stream');
}

/// Rejects text (web pages, JSON, playlists) by the first bytes of a file.
bool looksLikeAudio(List<int> head) {
  final start = utf8.decode(head, allowMalformed: true).trimLeft();
  if (start.isEmpty) return false;
  return !(start.startsWith('<') || start.startsWith('{') || start.startsWith('#EXTM3U'));
}

/// A file name for a song, safe on any file system and the same every time.
String downloadName(String trackId) => sha1.convert(utf8.encode(trackId)).toString();

/// The file extension for a source's reported format or the server's type.
String audioExtension(String format, String? contentType) {
  final f = '$format ${contentType ?? ''}'.toLowerCase();
  if (f.contains('webm') || f.contains('opus')) return 'webm';
  if (f.contains('mpeg') || f.contains('mp3')) return 'mp3';
  if (f.contains('flac')) return 'flac';
  if (f.contains('ogg') || f.contains('vorbis')) return 'ogg';
  if (f.contains('wav')) return 'wav';
  return 'm4a';
}

String sizeLabel(int bytes) {
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Saves songs from music sources that allow it, one or two at a time, and
/// keeps track of them across restarts. A partly saved song resumes where it
/// stopped when the server supports it.
class DownloadManager extends ChangeNotifier {
  DownloadManager(
    this.plugins,
    this.library, {
    http.Client Function()? client,
    Future<StreamLink> Function(Track)? resolve,
    this.pieceBytes = 4 << 20,
  }) : _client = client ?? http.Client.new,
       _resolve = resolve; // ignore: prefer_initializing_formals

  /// A song is fetched in byte ranges of this size. Some servers (YouTube)
  /// send one whole-file request at playback speed but ranges at full speed.
  final int pieceBytes;

  final PluginManager plugins;
  final Library library;
  final http.Client Function() _client;

  /// Finds a song's audio link; the music source by default.
  final Future<StreamLink> Function(Track)? _resolve;

  late Directory dir;
  late File _index;
  final Map<String, DownloadItem> items = {};
  final Map<String, StreamSubscription<List<int>>> _running = {};
  final Map<String, http.Client> _clients = {};
  bool _ready = false;

  /// Downloads at the same time.
  static const parallel = 2;

  Future<void> init(Directory base) async {
    dir = Directory('${base.path}/downloads');
    await dir.create(recursive: true);
    _index = File('${dir.path}/downloads.json');
    if (await _index.exists()) {
      try {
        final list = jsonDecode(await _index.readAsString()) as List;
        for (final j in list.whereType<Map>()) {
          final d = DownloadItem.fromJson(j.cast<String, dynamic>());
          if (d != null) items[d.id] = d;
        }
      } catch (e) {
        debugPrint('LOOP: downloads list unreadable: $e');
        await _index.rename('${_index.path}.broken');
      }
    }
    // A finished song whose file is gone is offered again instead of failing to play.
    for (final d in items.values) {
      if (d.state == DownloadState.done && !await File(_path(d.file)).exists()) {
        d
          ..state = DownloadState.failed
          ..error = 'The saved file is missing'
          ..received = 0
          ..file = null;
      }
    }
    _ready = true;
    _recount();
    notifyListeners();
  }

  /// Starts downloads left waiting from the last time; call once plugins load.
  void resume() => _pump();

  String _path(String? name) => '${dir.path}/$name';

  // ---- Questions ---------------------------------------------------------------

  DownloadSupport support(Track t, [DownloadKind kind = DownloadKind.manual]) {
    if (t.isLocal) return DownloadSupport.onPhone;
    if (plugins.loaded[t.source] != 'content-resolver') return DownloadSupport.unavailable;
    final caps = plugins.capsOf(t.source);
    // A source that allows permanent downloads also allows keeping a copy.
    final ok = kind == DownloadKind.manual ? caps.canDownload : caps.canCache;
    return ok ? DownloadSupport.allowed : DownloadSupport.notOffered;
  }

  /// Why [t] cannot be saved, in a sentence; null when it can.
  String? whyNot(Track t, [DownloadKind kind = DownloadKind.manual]) => switch (support(t, kind)) {
    DownloadSupport.allowed => null,
    DownloadSupport.onPhone => 'This song is already on your phone',
    DownloadSupport.notOffered => StreamOnlyException(plugins.nameOf(t.source)).message,
    DownloadSupport.unavailable => 'The music source of this song is not available',
  };

  /// The download of [t]: its own, or one saved from another source in its
  /// place.
  DownloadItem? itemOf(Track t) => items[t.id] ?? _standIn(t.id);

  DownloadItem? _standIn(String id) {
    for (final d in items.values) {
      if (d.standsFor(id)) return d;
    }
    return null;
  }

  /// The saved file for [t], or null. Only finished files count: a song that
  /// is still downloading plays from its source.
  String? fileFor(Track t) {
    final d = itemOf(t);
    if (d == null || d.state != DownloadState.done || d.file == null) return null;
    return _path(d.file);
  }

  /// The saved cover for [t], when one was saved with it.
  String? artFor(Track t) {
    final a = itemOf(t)?.artFile;
    return a == null ? null : _path(a);
  }

  bool isDownloaded(Track t) => fileFor(t) != null;

  List<DownloadItem> where(bool Function(DownloadItem) test) =>
      items.values.where(test).toList()..sort((a, b) => b.added.compareTo(a.added));

  List<DownloadItem> get active => where((d) => d.active || d.state == DownloadState.paused);
  List<DownloadItem> get done => where((d) => d.state == DownloadState.done);
  List<DownloadItem> get failed => where((d) => d.state == DownloadState.failed);

  /// Finished songs as tracks, with saved covers where there are any.
  List<Track> get tracks => [for (final d in done) _withArt(d)];

  Track _withArt(DownloadItem d) {
    final art = d.artFile == null ? d.track.art : _path(d.artFile);
    final t = d.track;
    return Track(
      id: t.id,
      title: t.title,
      artist: t.artist,
      album: t.album,
      art: art,
      durationMs: t.durationMs,
    );
  }

  int _used = 0, _smartUsed = 0;

  /// Bytes used by finished downloads, all and smart ones only.
  int get usedBytes => _used;
  int get smartBytes => _smartUsed;

  void _recount() {
    var all = 0, smart = 0;
    for (final d in items.values) {
      if (d.state != DownloadState.done) continue;
      all += d.received;
      if (d.kind == DownloadKind.smart) smart += d.received;
    }
    _used = all;
    _smartUsed = smart;
  }

  // ---- Actions -----------------------------------------------------------------

  /// Saves [t]. Returns a reason when it will not, or null when it is saved,
  /// queued, or already there. A song kept by Smart downloads that is
  /// downloaded by hand becomes a permanent download.
  String? download(Track t, {DownloadKind kind = DownloadKind.manual, Track? from}) {
    final why = whyNot(from ?? t, kind);
    if (why != null) return why;
    if (from != null) {
      // The same song from a source that allows saving it, chosen by the listener.
      if (!sameSong(t, from)) return 'That is not the same song';
      if (itemOf(t) case final have? when have.id != from.id) return null;
      final have = items[from.id];
      if (have == null) {
        items[from.id] = DownloadItem(track: from, kind: kind, replaces: t.id);
      } else {
        have.alsoFor.add(t.id);
        if (have.state == DownloadState.failed || have.state == DownloadState.paused) {
          retry(from.id);
        }
      }
      _changed();
      _pump();
      return null;
    }
    final have = itemOf(t);
    if (have != null) {
      if (kind == DownloadKind.manual && have.kind == DownloadKind.smart) {
        have.kind = DownloadKind.manual;
        _changed();
      }
      if (have.state == DownloadState.failed || have.state == DownloadState.paused) retry(t.id);
      return null;
    }
    items[t.id] = DownloadItem(track: t, kind: kind);
    _changed();
    _pump();
    return null;
  }

  /// Sources that refused to give a song's audio in this session; the
  /// automatic fallback in [_elsewhere] does not try them again.
  final Set<String> _refusing = {};

  /// The same song from another enabled source that allows downloads, for
  /// a song whose own source will not give it. Null when there is none.
  Future<Track?> downloadableAlternative(Track t) async {
    final ok = {
      for (final id in plugins.ofType('content-resolver'))
        if (id != t.source && plugins.capsOf(id).canDownload && !_refusing.contains(id)) id,
    };
    if (ok.isEmpty) return null;
    return plugins.alternative(t, exclude: {t.source}, only: ok.contains);
  }

  /// Whether any enabled source can save songs at all.
  bool get anySource =>
      plugins.ofType('content-resolver').any((id) => plugins.capsOf(id).canDownload);

  void pause(String id) {
    final d = items[id];
    if (d == null || !d.active) return;
    _stop(id);
    d
      ..state = DownloadState.paused
      ..speed = 0;
    _changed();
    _pump();
  }

  void retry(String id) {
    final d = items[id];
    if (d == null || d.active || d.state == DownloadState.done) return;
    d
      ..state = DownloadState.queued
      ..error = null;
    _changed();
    _pump();
  }

  /// Stops a download and forgets it, deleting what was saved of it.
  Future<void> cancel(String id) => remove(id);

  /// Deletes the saved file of a song. Liked songs, playlists and history
  /// keep the song; only its offline copy goes.
  Future<void> remove(String id) async {
    _stop(id);
    final d = items.remove(id);
    _changed();
    if (d != null) await _deleteFiles(d);
    _pump();
  }

  Future<void> _deleteFiles(DownloadItem d) async {
    for (final name in [d.file, d.artFile, '${downloadName(d.id)}.part']) {
      if (name == null) continue;
      final f = File(_path(name));
      try {
        if (await f.exists()) await f.delete();
      } catch (e) {
        debugPrint('LOOP: could not delete $name: $e');
      }
    }
  }

  /// Removes every download of [kind] (all when null), or failed ones only.
  Future<void> clear({DownloadKind? kind, bool failedOnly = false}) async {
    final gone = [
      for (final d in items.values)
        if ((kind == null || d.kind == kind) && (!failedOnly || d.state == DownloadState.failed))
          d.id,
    ];
    for (final id in gone) {
      await remove(id);
    }
  }

  /// Stops a transfer; its [_run] then closes the file and returns.
  void _stop(String id) {
    _running.remove(id)?.cancel();
    _clients.remove(id)?.close();
    final w = _waits.remove(id);
    if (w != null && !w.isCompleted) w.complete();
  }

  final Map<String, Completer<void>> _waits = {};

  // ---- Saving ------------------------------------------------------------------

  Timer? _saveTimer;
  DateTime _lastNotice = DateTime(0);

  void _changed() {
    _recount();
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), _save);
  }

  /// Progress redraws at most four times a second.
  void _progress() {
    final now = DateTime.now();
    if (now.difference(_lastNotice) < const Duration(milliseconds: 250)) return;
    _lastNotice = now;
    notifyListeners();
  }

  Future<void> _save() async {
    if (!_ready) return;
    try {
      final tmp = File('${_index.path}.tmp');
      await tmp.writeAsString(jsonEncode([for (final d in items.values) d.toJson()]));
      await tmp.rename(_index.path);
    } catch (e) {
      debugPrint('LOOP: could not save the downloads list: $e');
    }
  }

  void _pump() {
    if (!_ready) return;
    final busy = items.values.where((d) => d.state == DownloadState.downloading).length;
    var free = parallel - busy;
    // Songs chosen by hand go before ones Smart downloads picked.
    final waiting = items.values.where((d) => d.state == DownloadState.queued).toList()
      ..sort((a, b) {
        if (a.kind != b.kind) return a.kind == DownloadKind.manual ? -1 : 1;
        return a.added.compareTo(b.added);
      });
    for (final d in waiting) {
      if (free-- <= 0) break;
      unawaited(_run(d));
    }
  }

  void _fail(DownloadItem d, String why) {
    _stop(d.id);
    d
      ..state = DownloadState.failed
      ..error = why
      ..speed = 0;
    _changed();
    _pump();
  }

  /// The song's own source would not give its audio: saves the same song
  /// from another installed source instead, checked with [sameSong], so the
  /// download still works. The saved file then plays for the original song
  /// too ([DownloadItem.replaces]). Fails with [why] when no source has it.
  Future<void> _elsewhere(DownloadItem d, String why) async {
    _refusing.add(d.track.source);
    final original = d.replaces ?? d.track.id;
    Track? alt;
    try {
      alt = await downloadableAlternative(d.track).timeout(const Duration(seconds: 45));
    } catch (_) {
      alt = null;
    }
    if (items[d.id] != d || d.state != DownloadState.downloading) return;
    if (alt == null) return _fail(d, why);
    _stop(d.id);
    items.remove(d.id);
    await _deleteFiles(d);
    final have = items[alt.id];
    if (have == null) {
      items[alt.id] = DownloadItem(track: alt, kind: d.kind, replaces: original);
    } else {
      // Already saved or saving: that file now plays for this song too.
      have.alsoFor.add(original);
      if (have.state == DownloadState.failed || have.state == DownloadState.paused) {
        retry(alt.id);
      }
    }
    _changed();
    _pump();
  }

  Future<void> _run(DownloadItem d) async {
    d
      ..state = DownloadState.downloading
      ..error = null
      ..speed = 0;
    _changed();
    final part = File(_path('${downloadName(d.id)}.part'));
    try {
      if (support(d.track, d.kind) != DownloadSupport.allowed) {
        return _fail(d, whyNot(d.track, d.kind) ?? 'This song cannot be downloaded');
      }
      final free = await Device.freeBytes();
      final need = (d.total ?? 0) - d.received;
      if (free != null && free - need < minFreeBytes) {
        return _fail(d, 'Not enough storage. Free up space and try again.');
      }
      final link = await (_resolve ?? plugins.downloadLink)(d.track)
          .timeout(const Duration(seconds: 40));
      if (items[d.id] != d || d.state != DownloadState.downloading) return;
      if (isPlaylistLink(link.url, link.format)) {
        return await _elsewhere(d, notAFile);
      }
      var have = await part.exists() ? await part.length() : 0;
      final client = _client();
      _clients[d.id] = client;
      String? type;
      var windowStart = DateTime.now();
      var windowBytes = 0;
      // One bounded range at a time until the whole file is saved. A server
      // that ignores ranges answers 200 with the whole file, which is saved
      // as it comes.
      for (var first = true; ; first = false) {
        final req = http.Request('GET', Uri.parse(link.url))
          ..headers.addAll(link.headers)
          ..headers['Range'] = 'bytes=$have-${have + pieceBytes - 1}';
        final res = await client.send(req).timeout(const Duration(seconds: 30));
        if (items[d.id] != d || d.state != DownloadState.downloading) return;
        if (res.statusCode == 416 && have > 0 && (d.total == null || have >= d.total!)) {
          d
            ..total = have
            ..received = have;
          break; // Everything was already saved.
        } else if (res.statusCode != 200 && res.statusCode != 206) {
          _clients.remove(d.id)?.close();
          if (!first) return _fail(d, 'The download stopped early. Try again to continue.');
          return await _elsewhere(d, 'The source refused the download (${res.statusCode})');
        }
        type ??= res.headers['content-type'];
        if (first && !isAudioType(type)) {
          return _fail(d, type != null && isPlaylistType(type) ? notAFile : notAudio);
        }
        final whole = res.statusCode == 200;
        if (whole) have = 0; // No ranges: start over with the whole file.
        final length = res.contentLength;
        final size = whole ? length : _rangeTotal(res.headers['content-range']);
        d.total = size ?? (length == null ? null : have + length);
        d.received = have;
        if (first && free != null && d.total != null && free - (d.total! - have) < minFreeBytes) {
          return _fail(d, 'Not enough storage. Free up space and try again.');
        }
        final sink = part.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
        final done = _waits[d.id] = Completer<void>();
        _running[d.id] = res.stream
            .timeout(const Duration(seconds: 30))
            .listen(
              (chunk) {
                sink.add(chunk);
                d.received += chunk.length;
                windowBytes += chunk.length;
                final ms = DateTime.now().difference(windowStart).inMilliseconds;
                if (ms >= 1000) {
                  final now = windowBytes * 1000 / ms;
                  d.speed = d.speed == 0 ? now : d.speed * 0.6 + now * 0.4;
                  windowStart = DateTime.now();
                  windowBytes = 0;
                }
                _progress();
              },
              onError: (Object e) {
                if (!done.isCompleted) done.completeError(e);
              },
              onDone: () {
                if (!done.isCompleted) done.complete();
              },
              cancelOnError: true,
            );
        try {
          await done.future;
        } finally {
          await sink.flush();
          await sink.close();
        }
        _running.remove(d.id);
        _waits.remove(d.id);
        if (items[d.id] != d || d.state != DownloadState.downloading) return;
        final got = d.received - have;
        have = d.received;
        // Done: the whole file came, the size is unknown, or it is all here.
        if (whole || size == null || have >= size || got == 0) break;
      }
      _clients.remove(d.id)?.close();
      if (items[d.id] != d || d.state != DownloadState.downloading) return;
      if (d.total != null && d.received < d.total!) {
        return _fail(d, 'The download stopped early. Try again to continue.');
      }
      if (d.received == 0) return _fail(d, 'The source sent an empty file');
      if (!await _looksLikeAudio(part)) {
        await part.delete();
        d.received = 0;
        return _fail(d, notAudio);
      }
      final name = '${downloadName(d.id)}.${audioExtension(link.format, type)}';
      await part.rename(_path(name));
      d
        ..file = name
        ..total = d.received
        ..state = DownloadState.done
        ..speed = 0
        ..finished = DateTime.now();
      d.artFile = await _saveArt(d);
      _changed();
      _pump();
    } on FileSystemException catch (e) {
      // 28 is "no space left on device" on Android and Linux.
      final full = e.osError?.errorCode == 28;
      _fail(
        d,
        full ? 'Not enough storage. Free up space and try again.' : 'Could not save: ${e.message}',
      );
    } on TimeoutException {
      _fail(d, 'The connection timed out. Try again to continue.');
    } on SocketException {
      _fail(d, 'The connection was lost. Try again to continue.');
    } on http.ClientException catch (e) {
      // Closing the client is how a pause stops the transfer.
      if (d.state == DownloadState.downloading) _fail(d, 'The connection was lost: ${e.message}');
    } catch (e) {
      if (d.state == DownloadState.downloading) _fail(d, '$e');
    }
  }

  /// Reads the start of the file: a web page or playlist saved by mistake is
  /// thrown away instead of being offered as a song.
  /// The file's full size from a `Content-Range: bytes 0-99/5000` header.
  static int? _rangeTotal(String? header) {
    final m = RegExp(r'/(\d+)\s*$').firstMatch(header ?? '');
    return m == null ? null : int.tryParse(m[1]!);
  }

  Future<bool> _looksLikeAudio(File f) async {
    final raf = await f.open();
    try {
      return looksLikeAudio(await raf.read(16));
    } finally {
      await raf.close();
    }
  }

  /// Keeps the cover beside the song, so it shows without internet.
  Future<String?> _saveArt(DownloadItem d) async {
    final url = d.track.art;
    if (url == null || !url.startsWith('http')) return null;
    final client = _client();
    try {
      final r = await client.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
      if (r.statusCode != 200 || r.bodyBytes.isEmpty || r.bodyBytes.length > 5 << 20) return null;
      final name = '${downloadName(d.id)}.art';
      await File(_path(name)).writeAsBytes(r.bodyBytes);
      return name;
    } catch (_) {
      return null; // The song is saved; the cover is a bonus.
    } finally {
      client.close();
    }
  }

  @override
  void dispose() {
    for (final id in _running.keys.toList()) {
      _stop(id);
    }
    _saveTimer?.cancel();
    super.dispose();
  }
}
