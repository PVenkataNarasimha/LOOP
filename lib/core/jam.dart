import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'models.dart';

const jamPort = 47630;
const _alphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ123456789';

/// A code holds the host's IPv4 address and a 28-bit secret (12 characters).
String encodeJamCode(String ip, int secret) {
  var n = BigInt.zero;
  for (final p in ip.split('.')) {
    n = (n << 8) | BigInt.from(int.parse(p));
  }
  n = (n << 28) | BigInt.from(secret);
  final out = StringBuffer();
  for (var i = 11; i >= 0; i--) {
    out.write(_alphabet[((n >> (i * 5)) & BigInt.from(31)).toInt()]);
    if (i == 8 || i == 4) out.write('-');
  }
  return out.toString();
}

({String ip, int secret})? decodeJamCode(String code) {
  final s = code.toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
  if (s.length != 12) return null;
  var n = BigInt.zero;
  for (final c in s.split('')) {
    final v = _alphabet.indexOf(c);
    if (v < 0) return null;
    n = (n << 5) | BigInt.from(v);
  }
  final secret = (n & BigInt.from(0xFFFFFFF)).toInt();
  n = n >> 28;
  final ip = [24, 16, 8, 0].map((b) => ((n >> b) & BigInt.from(255)).toInt()).join('.');
  return (ip: ip, secret: secret);
}

/// Jams only connect inside the local network.
bool isPrivateIp(String ip) {
  final p = ip.split('.').map(int.parse).toList();
  return p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && p[1] >= 16 && p[1] <= 31);
}

/// Never shares file paths from this phone.
Json shareTrack(Track t) {
  final j = t.toJson();
  if (t.isLocal) j['id'] = 'match::${t.artist}|${t.title}';
  if (!(t.art ?? '').startsWith('http')) j['art'] = null;
  if (t.by != null) j['by'] = t.by;
  return j;
}

/// Reads a track from another phone; returns null if it is not acceptable.
Track? receiveTrack(dynamic v) {
  if (v is! Map) return null;
  String? text(String k, int max) {
    final s = v[k];
    return s is String && s.length <= max ? s : null;
  }

  final id = text('id', 600), title = text('title', 400);
  if (id == null || title == null || !id.contains('::') || id.startsWith('local::')) return null;
  final art = text('art', 1500);
  final d = v['durationMs'];
  return Track(
    id: id,
    title: title,
    artist: text('artist', 400) ?? '',
    album: text('album', 400),
    art: art != null && art.startsWith('http') ? art : null,
    durationMs: d is int && d >= 0 && d < 86400000 ? d : null,
    by: text('by', 40)?.replaceAll(RegExp(r'[\x00-\x1f]'), ''),
  );
}

/// What a Jam needs from the player. Kept small so it can be tested.
abstract class JamPlayer {
  List<Track> get jamQueue;
  int get jamIndex;
  bool get jamPlaying;
  int get positionMs;
  Listenable get changes;

  /// Carries out a command on the host.
  void run(String op, Json data);

  /// Follows the host on a guest phone.
  void follow(List<Track>? tracks, int index, bool playing, int positionMs);

  /// Sends button presses to the host while a guest; null restores normal use.
  set remote(void Function(String op, Json data)? send);
  void mute(bool value);

  /// Name put on songs added on this phone while hosting.
  set localName(String? name);
}

enum JamRole { none, host, guest }

class _Guest {
  _Guest(this.socket);
  final WebSocket socket;
  String name = '';
  bool ready = false;
}

class Jam extends ChangeNotifier {
  Jam(this.player, {this.allowAnyIp = false});
  final JamPlayer player;

  /// Tests use loopback.
  final bool allowAnyIp;

  JamRole role = JamRole.none;
  String? code, error;
  List<String> members = [];
  bool guestsControl = true, muted = false, connecting = false;

  HttpServer? _server;
  final List<_Guest> _guests = [];
  Timer? _beat;
  WebSocket? _socket;
  int _secret = 0, _badTries = 0, _offset = 0, _bestRtt = 1 << 30;
  String _name = '', _lastQueue = '';
  List<Track> _remoteTracks = [];
  bool _leaving = false;

  static int get _now => DateTime.now().millisecondsSinceEpoch;

  // ---- Host ----------------------------------------------------------------

  static Future<String?> localIp() async {
    final found = <(int, String)>[];
    for (final n in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      final name = n.name.toLowerCase();
      if (name.startsWith('rmnet') || name.startsWith('tun')) continue;
      for (final a in n.addresses) {
        if (isPrivateIp(a.address)) {
          found.add((name.contains('wlan') || name.contains('ap') ? 0 : 1, a.address));
        }
      }
    }
    found.sort((a, b) => a.$1.compareTo(b.$1));
    return found.firstOrNull?.$2;
  }

  Future<void> start(String name, {String? ip, int port = jamPort}) async {
    if (role != JamRole.none || connecting) return;
    error = null;
    connecting = true;
    notifyListeners();
    try {
      final address = ip ?? await localIp();
      if (address == null) throw const SocketException('Connect to Wi-Fi or turn on a hotspot');
      _server = await HttpServer.bind(address, port);
      _secret = Random.secure().nextInt(1 << 28);
      _badTries = 0;
      _lastQueue = '';
      _name = name;
      code = encodeJamCode(address, _secret);
      role = JamRole.host;
      members = ['$name (host)'];
      player.localName = name;
      _server!.listen(_accept, onError: (_) {});
      player.changes.addListener(_broadcast);
      _beat = Timer.periodic(const Duration(seconds: 2), (_) => _broadcast());
    } on SocketException catch (e) {
      error = e.osError == null ? e.message : 'Could not start LAN on this network';
    } finally {
      connecting = false;
      notifyListeners();
    }
  }

  Future<void> _accept(HttpRequest r) async {
    // Browsers send Origin; LOOP never does.
    if (r.uri.path != '/jam' ||
        r.headers.value('origin') != null ||
        _guests.length >= 10 ||
        _badTries >= 20) {
      r.response.statusCode = HttpStatus.forbidden;
      await r.response.close();
      return;
    }
    try {
      final g = _Guest(await WebSocketTransformer.upgrade(r));
      if (role != JamRole.host) {
        await g.socket.close();
        return;
      }
      _guests.add(g);
      g.socket.pingInterval = const Duration(seconds: 8);
      Timer(const Duration(seconds: 5), () {
        if (!g.ready) g.socket.close();
      });
      g.socket.listen((m) => _fromGuest(g, m), onDone: () => _drop(g), onError: (_) => _drop(g));
    } catch (_) {
      // Not a WebSocket request.
    }
  }

  void _drop(_Guest g) {
    if (_guests.remove(g)) _roster();
  }

  void _roster() {
    if (role != JamRole.host) return;
    members = [
      '$_name (host)',
      for (final g in _guests)
        if (g.ready) g.name,
    ];
    _sendAll({'type': 'members', 'names': members, 'control': guestsControl});
    notifyListeners();
  }

  void _fromGuest(_Guest g, dynamic raw) {
    final m = _decode(raw, 64 * 1024);
    if (m == null) {
      g.socket.close();
      return;
    }
    if (!g.ready) {
      if (m['type'] != 'hello' || m['secret'] != _secret) {
        _badTries++;
        g.socket.close(4001, 'Wrong code');
        return;
      }
      g.ready = true;
      g.name = _cleanName(m['name']);
      _roster();
      _send(g.socket, _state(full: true));
      return;
    }
    switch (m['type']) {
      case 'ping':
        _send(g.socket, {'type': 'pong', 't': m['t'], 'h': _now});
      case 'cmd':
        final op = m['op'];
        final data = m['data'] is Map
            ? (m['data'] as Map).cast<String, dynamic>()
            : <String, dynamic>{};
        if (op is! String) return;
        final adding = op == 'add' || op == 'addNext';
        if (!adding && !guestsControl) return;
        if (adding) {
          final t = receiveTrack(data['track']);
          if (t == null || player.jamQueue.length >= 500) return;
          // The name comes from the connection, never from the message.
          player.run(op, {'track': t.addedBy(g.name)});
        } else if (op == 'jump' || op == 'remove') {
          final i = player.jamQueue.indexWhere((t) => shareTrack(t)['id'] == data['id']);
          if (i >= 0) player.run(op, {'index': i});
        } else if (op == 'seek') {
          final ms = data['ms'];
          if (ms is int && ms >= 0) player.run('seek', {'ms': ms});
        } else if (const ['play', 'pause', 'next', 'previous'].contains(op)) {
          player.run(op, {});
        }
    }
  }

  static String _cleanName(dynamic v) {
    final s = v is String ? v.replaceAll(RegExp(r'[\x00-\x1f]'), '').trim() : '';
    return s.isEmpty ? 'Guest' : s.substring(0, min(24, s.length));
  }

  Json _state({required bool full}) {
    final q = player.jamQueue;
    final i = player.jamIndex;
    final from = max(0, i - 5), to = min(q.length, max(0, i) + 60);
    return {
      'type': 'state',
      if (full)
        'tracks': [
          for (final t in q.sublist(min(from, to), to))
            shareTrack(t.by == null ? t.addedBy(_name) : t),
        ],
      'index': i - from,
      'id': i >= 0 && i < q.length ? shareTrack(q[i])['id'] : null,
      'playing': player.jamPlaying,
      'pos': player.positionMs,
      'at': _now,
    };
  }

  void _broadcast() {
    if (role != JamRole.host) return;
    final key = '${player.jamIndex}|${player.jamQueue.map((t) => t.id).join(',')}';
    final full = key != _lastQueue;
    _lastQueue = key;
    _sendAll(_state(full: full));
  }

  void setGuestsControl(bool v) {
    guestsControl = v;
    _roster();
  }

  // ---- Guest ---------------------------------------------------------------

  Future<void> join(String text, String name, {int port = jamPort}) async {
    if (role != JamRole.none || connecting) return;
    error = null;
    final target = decodeJamCode(text);
    if (target == null || !(allowAnyIp || isPrivateIp(target.ip))) {
      error = 'That code is not valid';
      notifyListeners();
      return;
    }
    connecting = true;
    notifyListeners();
    try {
      await _connect(target.ip, target.secret, name, port);
    } catch (_) {
      error = 'Could not reach the LAN session. Use the same Wi-Fi as the host.';
    } finally {
      connecting = false;
      notifyListeners();
    }
  }

  Future<void> _connect(String ip, int secret, String name, int port) async {
    final s = await WebSocket.connect('ws://$ip:$port/jam').timeout(const Duration(seconds: 8));
    _leaving = false;
    _bestRtt = 1 << 30;
    _socket = s;
    s.pingInterval = const Duration(seconds: 8);
    final ready = Completer<void>();
    s.listen(
      (raw) {
        final m = _decode(raw, 512 * 1024);
        if (m == null) return;
        if (!ready.isCompleted) ready.complete();
        _fromHost(m);
      },
      onDone: () {
        if (!ready.isCompleted) ready.completeError(StateError('closed'));
        if (!_leaving && role == JamRole.guest) {
          error = 'The LAN session ended';
          leave(keepError: true);
        }
      },
      onError: (_) {},
    );
    _send(s, {'type': 'hello', 'secret': secret, 'name': name});
    await ready.future.timeout(const Duration(seconds: 8));
    role = JamRole.guest;
    player.remote = _command;
    _ping();
    _beat = Timer.periodic(const Duration(seconds: 5), (_) => _ping());
  }

  void _ping() => _send(_socket, {'type': 'ping', 't': _now});

  void _command(String op, Json data) => _send(_socket, {'type': 'cmd', 'op': op, 'data': data});

  void _fromHost(Json m) {
    switch (m['type']) {
      case 'members':
        members = (m['names'] as List? ?? []).map(_cleanMember).take(12).toList();
        guestsControl = m['control'] == true;
        notifyListeners();
      case 'pong':
        final t = m['t'], h = m['h'];
        if (t is! int || h is! int) return;
        final rtt = _now - t;
        if (rtt <= _bestRtt) {
          _bestRtt = rtt;
          _offset = h + rtt ~/ 2 - _now;
        }
      case 'state':
        final list = m['tracks'];
        final full = list is List;
        if (full) {
          _remoteTracks = list.take(80).map(receiveTrack).whereType<Track>().toList();
        }
        final i = _remoteTracks.indexWhere((t) => t.id == m['id']);
        final pos = m['pos'], at = m['at'];
        if (i < 0 || pos is! int || at is! int) return;
        final playing = m['playing'] == true;
        final late = _bestRtt == 1 << 30 ? 0 : (_now + _offset - at).clamp(0, 10000);
        player.follow(full ? _remoteTracks : null, i, playing, pos + (playing ? late : 0));
    }
  }

  static String _cleanMember(dynamic v) {
    final s = '$v'.replaceAll(RegExp(r'[\x00-\x1f]'), '');
    return s.substring(0, min(32, s.length));
  }

  void setMuted(bool v) {
    muted = v;
    player.mute(v);
    notifyListeners();
  }

  /// Who added [t], while a LAN session is on.
  String? addedBy(Track t) => switch (role) {
    JamRole.none => null,
    JamRole.host => t.by ?? _name,
    JamRole.guest => t.by,
  };

  // ---- Shared --------------------------------------------------------------

  Future<void> leave({bool keepError = false}) async {
    _leaving = true;
    _beat?.cancel();
    player.changes.removeListener(_broadcast);
    player.localName = null;
    if (role == JamRole.guest) {
      player.remote = null;
      player.mute(false);
    }
    role = JamRole.none;
    code = null;
    members = [];
    muted = false;
    if (!keepError) error = null;
    notifyListeners();
    for (final g in List.of(_guests)) {
      unawaited(g.socket.close());
    }
    _guests.clear();
    unawaited(_socket?.close());
    _socket = null;
    await _server?.close(force: true);
    _server = null;
  }

  static Json? _decode(dynamic raw, int limit) {
    if (raw is! String || raw.length > limit) return null;
    try {
      final v = jsonDecode(raw);
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }

  void _sendAll(Json m) {
    for (final g in _guests) {
      if (g.ready) _send(g.socket, m);
    }
  }

  static void _send(WebSocket? s, Json m) {
    if (s != null && s.readyState == WebSocket.open) s.add(jsonEncode(m));
  }
}
