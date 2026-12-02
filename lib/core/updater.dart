import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

/// Set when building: flutter build apk --dart-define=UPDATE_REPO=owner/name
const updateRepo = String.fromEnvironment('UPDATE_REPO');

bool isNewer(String latest, String current) {
  List<int> parts(String v) => v
      .replaceFirst(RegExp('^v'), '')
      .split(RegExp(r'[+-]'))
      .first
      .split('.')
      .map((p) => int.tryParse(p) ?? 0)
      .toList();
  final a = parts(latest), b = parts(current);
  for (var i = 0; i < 3; i++) {
    final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

class AppUpdate {
  AppUpdate(this.version, this.notes, this.url, this.digest, this.size);
  final String version, notes, url, digest;
  final int size;
}

/// Checks GitHub Releases, then downloads and verifies the APK inside the app.
class Updater extends ChangeNotifier {
  String version = '';
  AppUpdate? available;
  double? progress;
  String? error;
  bool checking = false;

  Future<void> check() async {
    version = (await PackageInfo.fromPlatform()).version;
    notifyListeners();
    if (updateRepo.isEmpty || checking) return;
    error = null;
    checking = true;
    notifyListeners();
    try {
      final r = await http
          .get(
            Uri.parse('https://api.github.com/repos/$updateRepo/releases/latest'),
            headers: {'Accept': 'application/vnd.github+json'},
          )
          .timeout(const Duration(seconds: 15));
      if (r.statusCode == 404) return; // Nothing released yet.
      if (r.statusCode != 200) throw Exception('GitHub returned ${r.statusCode}');
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final apk = (j['assets'] as List)
          .cast<Map>()
          .where((a) => '${a['name']}'.endsWith('.apk'))
          .firstOrNull;
      final tag = j['tag_name'] as String;
      if (apk != null && isNewer(tag, version)) {
        available = AppUpdate(
          tag,
          '${j['body'] ?? ''}',
          apk['browser_download_url'] as String,
          '${apk['digest'] ?? ''}',
          apk['size'] as int,
        );
      }
    } catch (e) {
      error = 'Could not check for updates';
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  static const _channel = MethodChannel('loop/updater');

  Future<void> install() async {
    final u = available;
    if (u == null || progress != null) return;
    error = null;
    progress = 0;
    notifyListeners();
    try {
      if (!u.digest.startsWith('sha256:')) throw const FormatException('Release has no checksum');
      final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
      await dir.create(recursive: true);
      final file = File('${dir.path}/loop-update.apk');
      // A download that is already complete is used again.
      if (await _digest(file) != u.digest) {
        await _download(u, file);
        // An interrupted download is shorter than the release; it is never installed.
        if (u.size > 0 && await file.length() != u.size || await _digest(file) != u.digest) {
          await file.delete();
          throw const FormatException('The download was damaged; please try again');
        }
      }
      final result = await _channel.invokeMethod<String>('install', {'name': 'loop-update.apk'});
      if (result == 'permission') {
        error = 'Allow LOOP to install updates, then come back and tap Update now again.';
      }
    } on PlatformException catch (e) {
      error = e.message ?? 'Android could not open the update';
    } on FormatException catch (e) {
      error = e.message;
    } catch (e) {
      error = 'Update failed: $e';
    } finally {
      progress = null;
      notifyListeners();
    }
  }

  static Future<String?> _digest(File f) async =>
      await f.exists() ? 'sha256:${await sha256.bind(f.openRead()).first}' : null;

  Future<void> _download(AppUpdate u, File file) async {
    final client = http.Client();
    try {
      final r = await client
          .send(http.Request('GET', Uri.parse(u.url)))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) throw FormatException('Download failed (${r.statusCode})');
      final out = file.openWrite();
      var got = 0;
      try {
        await for (final chunk in r.stream.timeout(const Duration(seconds: 30))) {
          out.add(chunk);
          got += chunk.length;
          progress = u.size > 0 ? (got / u.size).clamp(0, 1).toDouble() : 0;
          notifyListeners();
        }
      } finally {
        await out.close();
      }
    } finally {
      client.close();
    }
  }
}
