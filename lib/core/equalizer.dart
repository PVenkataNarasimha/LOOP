import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A ready-made shape, as decibels for a band's centre frequency in hertz.
typedef EqCurve = double Function(double hz);

/// Built-in presets; they are fitted to whatever bands the phone offers.
final Map<String, EqCurve> builtInPresets = {
  'Flat': (_) => 0,
  'Bass boost': (hz) => hz <= 120 ? 6 : (hz <= 400 ? 3 : 0),
  'Treble boost': (hz) => hz >= 6000 ? 5 : (hz >= 2500 ? 2.5 : 0),
  'Vocal': (hz) => hz < 200 ? -2 : (hz <= 4000 && hz >= 800 ? 3 : 0),
  'Loudness': (hz) => hz <= 150 ? 4 : (hz >= 8000 ? 3 : 0),
};

/// Gains for [centres] (hertz) from [curve], kept within [min]..[max] decibels.
List<double> fitCurve(EqCurve curve, List<double> centres, double min, double max) => [
  for (final hz in centres) curve(hz).clamp(min, max).toDouble(),
];

/// The equalizer settings, saved on this phone and applied to the player.
///
/// The bands come from Android, so they are known only once the player has
/// loaded a song; until then [bands] is null.
class EqualizerSettings extends ChangeNotifier {
  EqualizerSettings(this._eq);
  final AndroidEqualizer _eq;
  SharedPreferences? _prefs;

  bool enabled = false;
  List<AndroidEqualizerBand>? bands;
  double minDb = -15, maxDb = 15;
  List<double> _saved = [];

  /// The user's own presets: name to gains, one per band.
  Map<String, List<double>> custom = {};

  /// The preset in use, or null after a band was moved by hand.
  String? preset;

  Future<void> init() async {
    final p = _prefs = await SharedPreferences.getInstance();
    enabled = p.getBool('eq.on') ?? false;
    preset = p.getString('eq.preset');
    _saved = [for (final g in p.getStringList('eq.gains') ?? const <String>[]) double.parse(g)];
    try {
      final j = jsonDecode(p.getString('eq.custom') ?? '{}') as Map;
      custom = {
        for (final e in j.entries)
          '${e.key}': [for (final g in e.value as List) (g as num).toDouble()],
      };
    } catch (_) {
      custom = {};
    }
    await _eq.setEnabled(enabled);
    // Completes once Android has made the equalizer for the first song.
    _eq.parameters.then(_ready).catchError((Object e) {
      debugPrint('LOOP: equalizer unavailable: $e');
    });
  }

  Future<void> _ready(AndroidEqualizerParameters p) async {
    bands = p.bands;
    minDb = p.minDecibels;
    maxDb = p.maxDecibels;
    if (_saved.length == p.bands.length) {
      for (final (i, b) in p.bands.indexed) {
        await b.setGain(_saved[i].clamp(minDb, maxDb));
      }
    }
    notifyListeners();
  }

  List<double> get _centres => [for (final b in bands ?? const []) b.centerFrequency];
  List<double> get gains => [for (final b in bands ?? const []) b.gain];

  Future<void> setEnabled(bool on) async {
    enabled = on;
    await _eq.setEnabled(on);
    await _prefs?.setBool('eq.on', on);
    notifyListeners();
  }

  Future<void> setGain(int band, double db) async {
    final b = bands;
    if (b == null) return;
    await b[band].setGain(db.clamp(minDb, maxDb));
    preset = null;
    await _store();
  }

  Future<void> usePreset(String name) async {
    final b = bands;
    if (b == null) return;
    final curve = builtInPresets[name];
    final gains = curve != null ? fitCurve(curve, _centres, minDb, maxDb) : custom[name];
    if (gains == null || gains.length != b.length) return;
    for (final (i, band) in b.indexed) {
      await band.setGain(gains[i].clamp(minDb, maxDb));
    }
    preset = name;
    if (!enabled) await setEnabled(true);
    await _store();
  }

  Future<void> saveCustom(String name) async {
    if (bands == null || builtInPresets.containsKey(name)) return;
    custom[name] = gains;
    preset = name;
    await _store();
  }

  Future<void> deleteCustom(String name) async {
    custom.remove(name);
    if (preset == name) preset = null;
    await _store();
  }

  Future<void> _store() async {
    final p = _prefs;
    if (p != null) {
      await p.setStringList('eq.gains', [for (final g in gains) '$g']);
      await p.setString('eq.custom', jsonEncode(custom));
      preset == null ? await p.remove('eq.preset') : await p.setString('eq.preset', preset!);
    }
    notifyListeners();
  }
}
