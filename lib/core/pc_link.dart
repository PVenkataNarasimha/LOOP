import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Port of LOOP for Windows, and the port it answers "find" messages on.
const pcPort = 47631;
const pcFindPort = 47632;

/// What the PC link needs from the player. Kept small so it can be tested.
abstract class PcPlayer {
  List<Track> get jamQueue;
  int get jamIndex;
  bool get jamPlaying;
  int get positionMs;
  Listenable get changes;
  void run(String op, Json data);
  Future<void> pause();

  /// Plays [tracks] from [index] at [ms], as handed over by the PC.
  Future<void> resume(List<Track> tracks, int index, int ms);
}

/// What the PC shows of this phone's library. [Library] is one.
abstract class PcLibrary implements Listenable {
  List<Track> get liked;
  List<Track> get recent;
  List<Track> get mostPlayed;
  List<Playlist> get playlists;

  /// LOOP Wrapped in numbers, for the PC's Wrapped page; null before any listening.
  PcStats? get stats;
  bool isLiked(Track t);
  void toggleLike(Track t);
}

/// The phone's listening summary, as its Wrapped page shows it.
class PcStats {
  const PcStats({
    required this.totalMs,
    required this.plays,
    required this.songs,
    required this.artists,
    required this.months,
    required this.topSongs,
    required this.topArtists,
    required this.topAlbums,
  });
  final int totalMs, plays, songs, artists;

  /// The last months, oldest first: ("2026-12", milliseconds).
  final List<(String, int)> months;
  final List<(Track, int)> topSongs;

  /// Name, plays and a cover.
  final List<(String, int, String?)> topArtists, topAlbums;
}

/// A computer this phone has scanned the QR code of.
class PairedPc {
  const PairedPc({
    required this.id,
    required this.name,
    required this.key,
    this.ip = '',
    this.port = pcPort,
  });
  final String id, name, key, ip;
  final int port;

  PairedPc withAddress(String ip, int port) =>
      PairedPc(id: id, name: name, key: key, ip: ip, port: port);

  Json toJson() => {'id': id, 'name': name, 'key': key, 'ip': ip, 'port': port};

  static PairedPc? fromJson(dynamic j) {
    if (j is! Map) return null;
    final id = j['id'], name = j['name'], key = j['key'];
    if (id is! String || name is! String || key is! String) return null;
    return PairedPc(
      id: id,
      name: name,
      key: key,
      ip: j['ip'] is String ? j['ip'] as String : '',
      port: j['port'] is int ? j['port'] as int : pcPort,
    );
  }

  /// Reads the QR code LOOP for Windows shows:
  /// `loop://pair?v=1&pc=ID&name=NAME&key=KEY&ip=IP&port=PORT`.
  static PairedPc? fromQr(String text) {
    final u = Uri.tryParse(text.trim());
    if (u == null || u.scheme != 'loop' || u.host != 'pair') return null;
    final q = u.queryParameters;
    final id = q['pc'] ?? '', key = q['key'] ?? '';
    if (!RegExp(r'^[0-9a-f]{8,64}$').hasMatch(id)) return null;
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(key)) return null;
    final ip = q['ip'] ?? '';
    final port = int.tryParse(q['port'] ?? '') ?? pcPort;
    final name = (q['name'] ?? '').replaceAll(RegExp(r'[\x00-\x1f]'), '').trim();
    return PairedPc(
      id: id,
      name: name.isEmpty ? 'Computer' : name.substring(0, min(32, name.length)),
      key: key,
      ip: InternetAddress.tryParse(ip)?.type == InternetAddressType.IPv4 ? ip : '',
      port: port > 0 && port < 65536 ? port : pcPort,
    );
  }
}

/// HMAC-SHA256(key, `"loop-link:" + nonce`): proves this phone was paired
/// without ever sending the key.
String pcProof(String keyHex, String nonce) {
  final key = [
    for (var i = 0; i + 1 < keyHex.length; i += 2) int.parse(keyHex.substring(i, i + 2), radix: 16),
  ];
  return Hmac(sha256, key).convert(utf8.encode('loop-link:$nonce')).toString();
}

/// What plays on the PC, while the music is there.
class PcNow {
  const PcNow(this.track, this.playing, this.loading, this.positionMs, this.durationMs, this.at);
  final Track? track;
  final bool playing, loading;
  final int positionMs;
  final int? durationMs;
  final DateTime at;

  int get position {
    final late = playing ? DateTime.now().difference(at).inMilliseconds : 0;
    final p = positionMs + late;
    return durationMs == null ? p : min(p, durationMs!);
  }
}

/// Keeps this phone connected to LOOP for Windows on the same Wi-Fi.
///
/// The PC is found again by itself after the QR code was scanned once:
/// first at its last address, then by asking the network over UDP.
class PcLink extends ChangeNotifier {
  PcLink(this.player, {this.findPort = pcFindPort, this.library});
  final PcPlayer player;

  /// Sent to the PC so it shows the same liked songs and playlists.
  final PcLibrary? library;
  final int findPort;

  List<PairedPc> pcs = [];
  PairedPc? connected;
  PcNow? pcNow;
  String? error;
  bool searching = false;

  String _phoneId = '', _phoneName = 'Phone';
  SharedPreferences? _prefs;
  WebSocket? _ws;
  Timer? _retry, _beat, _soon;
  int _misses = 0;
  String _lastKey = '';
  bool _closed = false;

  /// Ids of songs on this phone that were sent to the PC; only these come
  /// back as files to play, so a PC can never name another file.
  final Set<String> _sentLocal = {};

  static const _pcsKey = 'pc.paired', _idKey = 'pc.phoneId';

  Future<void> init({String? phoneName}) async {
    final p = _prefs = await SharedPreferences.getInstance();
    _phoneId = p.getString(_idKey) ?? '';
    if (_phoneId.isEmpty) {
      final r = Random.secure();
      _phoneId = List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      await p.setString(_idKey, _phoneId);
    }
    if (phoneName != null && phoneName.trim().isNotEmpty) _phoneName = phoneName.trim();
    try {
      pcs = [
        for (final j in jsonDecode(p.getString(_pcsKey) ?? '[]') as List) ?PairedPc.fromJson(j),
      ];
    } catch (_) {
      pcs = [];
    }
    player.changes.addListener(_changed);
    library?.addListener(_libraryChanged);
    if (pcs.isNotEmpty) unawaited(reconnect());
  }

  Future<void> _savePcs() async =>
      _prefs?.setString(_pcsKey, jsonEncode([for (final pc in pcs) pc.toJson()]));

  /// Adds the computer from its QR code and connects to it.
  Future<String?> pair(String qr) async {
    final pc = PairedPc.fromQr(qr);
    if (pc == null) return 'This is not a LOOP for Windows code';
    pcs = [...pcs.where((p) => p.id != pc.id), pc];
    await _savePcs();
    await _drop();
    await reconnect();
    return connected?.id == pc.id ? null : error ?? 'Could not reach ${pc.name}';
  }

  Future<void> forget(PairedPc pc) async {
    pcs = pcs.where((p) => p.id != pc.id).toList();
    await _savePcs();
    if (connected?.id == pc.id) await _drop();
    notifyListeners();
  }

  /// Tries every paired computer now; called at start, on resume and by a timer.
  Future<void> reconnect() async {
    _retry?.cancel();
    if (_closed || pcs.isEmpty || _ws != null || searching) return;
    searching = true;
    notifyListeners();
    try {
      final found = await _find();
      for (final pc in [...pcs]) {
        final places = <(String, int)>{?found[pc.id], if (pc.ip.isNotEmpty) (pc.ip, pc.port)};
        for (final (ip, port) in places) {
          if (await _connect(pc, ip, port)) {
            if (pc.ip != ip || pc.port != port) {
              pcs = [for (final p in pcs) p.id == pc.id ? pc.withAddress(ip, port) : p];
              await _savePcs();
            }
            _misses = 0;
            return;
          }
        }
      }
      _misses++;
    } finally {
      searching = false;
      notifyListeners();
      if (_ws == null && !_closed && pcs.isNotEmpty) {
        // Quickly at first, then every minute, to spare the battery.
        _retry = Timer(Duration(seconds: _misses < 6 ? 10 : 60), reconnect);
      }
    }
  }

  /// Asks the network where the paired computers are.
  Future<Map<String, (String, int)>> _find() async {
    final found = <String, (String, int)>{};
    RawDatagramSocket? s;
    try {
      s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      s.broadcastEnabled = true;
      final ask = utf8.encode(
        jsonEncode({
          'loop': 'find',
          'pcs': [for (final p in pcs) p.id],
        }),
      );
      final wanted = {for (final p in pcs) p.id};
      final done = Completer<void>();
      s.listen((e) {
        if (e != RawSocketEvent.read) return;
        final d = s!.receive();
        if (d == null || d.data.length > 2048) return;
        try {
          final m = jsonDecode(utf8.decode(d.data));
          final id = m is Map ? m['pc'] : null;
          if (m is Map && m['loop'] == 'here' && id is String && wanted.contains(id)) {
            final port = m['port'] is int ? m['port'] as int : pcPort;
            found[id] = (d.address.address, port);
            if (found.length == wanted.length && !done.isCompleted) done.complete();
          }
        } catch (_) {}
      });
      for (final to in await _broadcastAddresses()) {
        s.send(ask, to, findPort);
      }
      await done.future.timeout(const Duration(milliseconds: 1500), onTimeout: () {});
    } catch (_) {
      // No network: try the saved addresses.
    } finally {
      s?.close();
    }
    return found;
  }

  /// 255.255.255.255 and the Wi-Fi's own broadcast address (x.y.z.255),
  /// which some routers pass on when they drop the first.
  Future<Set<InternetAddress>> _broadcastAddresses() async {
    final out = {InternetAddress('255.255.255.255')};
    try {
      for (final n in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final a in n.addresses) {
          final p = a.address.split('.');
          if (a.isLoopback || p.length != 4) continue;
          out.add(InternetAddress('${p[0]}.${p[1]}.${p[2]}.255'));
        }
      }
    } catch (_) {}
    if (findPort != pcFindPort) out.add(InternetAddress.loopbackIPv4);
    return out;
  }

  Future<bool> _connect(PairedPc pc, String ip, int port) async {
    WebSocket? ws;
    try {
      ws = await WebSocket.connect('ws://$ip:$port/link').timeout(const Duration(seconds: 4));
      final messages = StreamIterator(ws);
      Future<Json?> next() async {
        if (!await messages.moveNext().timeout(const Duration(seconds: 6))) return null;
        final raw = messages.current;
        if (raw is! String || raw.length > 4096) return null;
        final m = jsonDecode(raw);
        return m is Map<String, dynamic> ? m : null;
      }

      final hello = await next();
      final nonce = hello?['nonce'];
      if (hello?['type'] != 'challenge' || hello?['pc'] != pc.id || nonce is! String) {
        await ws.close();
        return false;
      }
      ws.add(
        jsonEncode({
          'type': 'hello',
          'phone': _phoneId,
          'name': _phoneName,
          'proof': pcProof(pc.key, nonce),
        }),
      );
      final welcome = await next();
      if (welcome?['type'] != 'welcome') {
        error = welcome?['type'] == 'denied'
            ? '${pc.name} does not know this phone any more. Scan its QR code again.'
            : 'Could not connect to ${pc.name}';
        await ws.close();
        return false;
      }
      ws.pingInterval = const Duration(seconds: 10);
      _ws = ws;
      connected = pc;
      error = null;
      _lastKey = '';
      _listen(messages, ws);
      _libraryKey = '';
      _ack = 0;
      _sendState();
      _sendLibrary();
      // Often enough that the PC's clock never drifts far from this phone's.
      _beat = Timer.periodic(const Duration(seconds: 2), (_) => _sendState(full: false));
      notifyListeners();
      return true;
    } catch (_) {
      await ws?.close();
      return false;
    }
  }

  Future<void> _listen(StreamIterator<dynamic> messages, WebSocket ws) async {
    try {
      while (await messages.moveNext()) {
        final raw = messages.current;
        if (raw is! String || raw.length > 4 << 20) continue;
        try {
          final m = jsonDecode(raw);
          if (m is Map<String, dynamic>) await _fromPc(m);
        } catch (e) {
          debugPrint('LOOP: PC message ignored: $e');
        }
      }
    } catch (_) {}
    if (identical(_ws, ws)) {
      _ws = null;
      connected = null;
      pcNow = null;
      _beat?.cancel();
      notifyListeners();
      if (!_closed) _retry = Timer(const Duration(seconds: 3), reconnect);
    }
  }

  Future<void> _fromPc(Json m) async {
    await _handle(m);
    // Tell the PC which of its commands is done, so it trusts what follows.
    final seq = m['seq'];
    if (seq is int && seq > _ack) {
      _ack = seq;
      _changed();
    }
  }

  /// Number of the last command from the PC that this phone has handled.
  int _ack = 0;

  Future<void> _handle(Json m) async {
    switch (m['type']) {
      case 'resync':
        // The PC's copy of the song list is out of date.
        _lastKey = '';
        _sendState();
      case 'cmd':
        final op = m['op'];
        final data = m['data'] is Map
            ? (m['data'] as Map).cast<String, dynamic>()
            : <String, dynamic>{};
        if (op == 'seek' && data['ms'] is int && (data['ms'] as int) >= 0) {
          player.run('seek', {'ms': data['ms']});
        } else if (op == 'jump') {
          final i = player.jamQueue.indexWhere((t) => t.id == data['id']);
          if (i >= 0) player.run('jump', {'index': i});
        } else if (op == 'like' && data['track'] is Map) {
          // Liked or unliked on the PC.
          final t = _receive(data['track']);
          final lib = library;
          if (t != null && lib != null && lib.isLiked(t) != (data['on'] == true)) {
            lib.toggleLike(t);
          }
        } else if (const ['play', 'pause', 'next', 'previous'].contains(op)) {
          // Pressing play on the PC for the phone brings the music back here.
          if (op == 'play') pcNow = null;
          player.run(op as String, {});
        }
      case 'take':
        // The PC plays from here on: hand over the queue. This phone keeps
        // playing until the PC says its audio started ("started"), so a song
        // that fails there never leaves both silent. PCs from before 0.5
        // never confirm: for them this phone pauses at once, as it did.
        final pos = player.positionMs;
        final confirms = m['confirm'] == true;
        if (!confirms) await player.pause();
        final (list, index) = _window(500);
        _send({
          'type': 'handoff',
          'tracks': list,
          'index': index,
          'pos': pos,
          'playing': player.jamPlaying,
        });
      case 'started':
        // The PC's audio started after a handover: this phone stops.
        await player.pause();
      case 'notstarted':
        // The PC could not play it; the music simply stays here.
        pcNow = null;
        notifyListeners();
      case 'give':
        final list = m['tracks'];
        if (list is! List) return;
        final tracks = list.take(500).map(_receive).whereType<Track>().toList();
        final i = m['index'], pos = m['pos'];
        if (tracks.isEmpty || i is! int || i < 0 || i >= tracks.length) return;
        pcNow = null;
        notifyListeners();
        await player.resume(tracks, i, pos is int && pos >= 0 ? pos : 0);
        // Tells the PC whether the audio started here, so it stops only then.
        _send({'type': player.jamPlaying ? 'started' : 'notstarted', 'seq': m['seq']});
        _sendState();
      case 'pcstate':
        final t = m['track'] == null ? null : _receive(m['track']);
        final pos = m['pos'], dur = m['dur'];
        pcNow = PcNow(
          t,
          m['playing'] == true,
          m['loading'] == true,
          pos is int ? pos : 0,
          dur is int ? dur : t?.durationMs,
          DateTime.now(),
        );
        _soon?.cancel();
        // The PC stopped telling us: the music is no longer there.
        _soon = Timer(const Duration(seconds: 7), () {
          pcNow = null;
          notifyListeners();
        });
        notifyListeners();
    }
  }

  /// Buttons for the music playing on the PC.
  void pcCommand(String op, {int? ms}) => _send({'type': 'pccmd', 'op': op, 'ms': ?ms});

  /// Moves the music from this phone to the PC. The PC starts it first and
  /// this phone stops when it says its audio started.
  void sendToPc() => _send({'type': 'push'});

  /// Brings the music from the PC back to this phone.
  void bringHere() => _send({'type': 'pull'});

  Track? _receive(dynamic v) {
    if (v is! Map) return null;
    final id = v['id'], title = v['title'];
    if (id is! String || title is! String || id.length > 1000 || title.length > 400) return null;
    if (!id.contains('::')) return null;
    if (id.startsWith('local::') && !_sentLocal.contains(id)) return null;
    final art = v['art'];
    final d = v['durationMs'];
    return Track(
      id: id,
      title: title,
      artist: v['artist'] is String ? v['artist'] as String : '',
      album: v['album'] is String ? v['album'] as String : null,
      art: art is String && (art.startsWith('https://') || art.startsWith('http://')) ? art : null,
      durationMs: d is int && d >= 0 && d < 86400000 ? d : null,
    );
  }

  Json _share(Track t) {
    if (t.isLocal) _sentLocal.add(t.id);
    final j = t.toJson();
    if (!(t.art ?? '').startsWith('http')) j['art'] = null;
    return j;
  }

  /// Up to [count] songs around the current one, and its place among them.
  (List<Json>, int) _window(int count) {
    final q = player.jamQueue;
    final i = player.jamIndex;
    if (i < 0 || q.isEmpty) return (<Json>[], 0);
    final from = max(0, i - 20), to = min(q.length, from + count);
    return ([for (final t in q.sublist(from, to)) _share(t)], i - from);
  }

  void _changed() {
    if (_ws == null) return;
    // Many changes arrive together; send once.
    _soon2 ??= Timer(const Duration(milliseconds: 250), () {
      _soon2 = null;
      _sendState();
    });
  }

  Timer? _soon2;

  Timer? _libSoon;
  String _libraryKey = '';

  void _libraryChanged() {
    if (_ws == null) return;
    _libSoon?.cancel();
    _libSoon = Timer(const Duration(seconds: 2), _sendLibrary);
  }

  /// Liked songs, playlists and history, when they changed since last sent.
  void _sendLibrary() {
    final lib = library;
    if (_ws == null || lib == null) return;
    String ends(List<Track> l) => '${l.length}:${l.firstOrNull?.id}:${l.lastOrNull?.id}';
    final stats = lib.stats;
    final key = [
      ends(lib.liked),
      ends(lib.recent),
      ends(lib.mostPlayed),
      for (final p in lib.playlists) '${p.id}:${p.name}:${ends(p.tracks)}:${p.art}',
      // Wrapped: resent as plays are counted, at most once a minute of listening.
      '${stats?.plays}:${(stats?.totalMs ?? 0) ~/ 60000}',
    ].join('|');
    if (key == _libraryKey) return;
    _libraryKey = key;
    // Kept well under the PC's message limit: at most 6000 songs in all.
    var room = 6000;
    List<Json> part(List<Track> l, int most) {
      final n = min(min(l.length, most), room);
      room -= n;
      return [for (final t in l.take(n)) _share(t)];
    }

    _send({
      'type': 'library',
      'liked': part(lib.liked, 2000),
      'recent': part(lib.recent, 100),
      'most': part(lib.mostPlayed, 50),
      'playlists': [
        for (final p in lib.playlists.take(100))
          {
            'id': p.id,
            'name': p.name,
            'art': (p.art ?? '').startsWith('http') ? p.art : null,
            'tracks': part(p.tracks, 1000),
          },
      ],
      if (stats != null)
        'stats': {
          'totalMs': stats.totalMs,
          'plays': stats.plays,
          'songs': stats.songs,
          'artists': stats.artists,
          'months': [
            for (final (k, ms) in stats.months) [k, ms],
          ],
          'topSongs': [
            for (final (t, n) in stats.topSongs.take(10)) {'track': _share(t), 'plays': n},
          ],
          for (final (name, list) in [
            ('topArtists', stats.topArtists),
            ('topAlbums', stats.topAlbums),
          ])
            name: [
              for (final (n, plays, art) in list.take(10))
                {'name': n, 'plays': plays, 'art': (art ?? '').startsWith('http') ? art : null},
            ],
        },
    });
  }

  void _sendState({bool full = true}) {
    if (_ws == null) return;
    final q = player.jamQueue;
    final key =
        '${player.jamIndex}|${q.length}|${q.isEmpty ? '' : q.first.id}|${q.isEmpty ? '' : q.last.id}';
    // The heartbeat sends the song list only when it changed.
    final (list, index) = key != _lastKey || full
        ? _window(200)
        : (const <Json>[], player.jamIndex - max(0, player.jamIndex - 20));
    final playing = player.jamPlaying;
    if (playing) pcNow = null;
    _send({
      'type': 'state',
      if (key != _lastKey || full) 'tracks': list,
      'index': index,
      'playing': playing,
      'pos': player.positionMs,
      'ack': _ack,
      'qkey': key,
    });
    _lastKey = key;
  }

  void _send(Json m) {
    final ws = _ws;
    if (ws != null && ws.readyState == WebSocket.open) ws.add(jsonEncode(m));
  }

  Future<void> _drop() async {
    final ws = _ws;
    _ws = null;
    connected = null;
    pcNow = null;
    _beat?.cancel();
    await ws?.close();
  }

  @override
  void dispose() {
    _closed = true;
    _retry?.cancel();
    _soon?.cancel();
    _soon2?.cancel();
    _libSoon?.cancel();
    player.changes.removeListener(_changed);
    library?.removeListener(_libraryChanged);
    unawaited(_drop());
    super.dispose();
  }
}
