import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Questions about the phone that only Android can answer. Each returns
/// null when it cannot tell (for example in tests), and callers then go on
/// as if the answer were fine.
class Device {
  static const _power = MethodChannel('loop/power');

  /// Free bytes on the storage that holds LOOP's files.
  static Future<int?> Function() freeBytes = () async {
    try {
      final m = await _power.invokeMapMethod<String, Object>('storage');
      return (m?['free'] as num?)?.toInt();
    } catch (e) {
      debugPrint('LOOP: free space unknown: $e');
      return null;
    }
  };

  /// Whether the phone is online, and whether the connection is unmetered
  /// (Wi-Fi or Ethernet rather than mobile data).
  static Future<({bool online, bool unmetered})?> Function() network = () async {
    try {
      final m = await _power.invokeMapMethod<String, Object>('network');
      if (m == null) return null;
      return (online: m['online'] == true, unmetered: m['unmetered'] == true);
    } catch (e) {
      debugPrint('LOOP: network state unknown: $e');
      return null;
    }
  };
}
