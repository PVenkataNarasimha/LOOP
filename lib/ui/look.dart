import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum Glass { frosted, clear, solid }

enum Backdrop { moving, still, plain }

enum CoverShape { rounded, square, circle, spinning }

enum NavLabels { always, selected, never }

enum BarWidth { floating, wide }

enum LoopFont { standard, serif, mono, condensed }

enum LyricsAlign { left, center }

/// How much work LOOP's looks may cost; chosen by the user, suggested per phone.
enum PerfMode {
  high('High performance', 'Full effects and animations, sharpest artwork'),
  balanced('Balanced', 'Lighter blur, still background, sharp enough artwork'),
  saver('Battery saver', 'No blur or moving effects, smaller artwork');

  const PerfMode(this.label, this.detail);
  final String label, detail;
}

enum Motion {
  full('Full'),
  reduced('Reduced'),
  off('Off');

  const Motion(this.label);
  final String label;
}

enum ArtQuality {
  high('High'),
  standard('Standard'),
  low('Low');

  const ArtQuality(this.label);
  final String label;

  /// Share of the screen's pixel density that covers are decoded at.
  double get scale => switch (this) {
    ArtQuality.high => 1,
    ArtQuality.standard => 0.75,
    ArtQuality.low => 0.5,
  };

  /// Decoded-image memory LOOP keeps for quick reuse.
  int get cacheBytes => switch (this) {
    ArtQuality.high => 120 << 20,
    ArtQuality.standard => 64 << 20,
    ArtQuality.low => 32 << 20,
  };
}

/// Every visual setting, saved as soon as it changes.
class Look extends ChangeNotifier {
  SharedPreferences? _prefs;

  ThemeMode mode = ThemeMode.dark;
  Glass glass = Glass.frosted;
  Backdrop backdrop = Backdrop.moving;
  CoverShape cover = CoverShape.rounded;
  NavLabels labels = NavLabels.always;
  BarWidth bar = BarWidth.floating;
  LoopFont font = LoopFont.standard;
  LyricsAlign lyricsAlign = LyricsAlign.left;
  PerfMode perf = PerfMode.high;
  Motion motion = Motion.full;
  ArtQuality art = ArtQuality.high;

  /// True until a performance mode has been chosen or suggested.
  bool perfUnset = false;

  /// The screen's refresh rate, the mode suggested for this phone and its
  /// name, read at start-up.
  double refreshRate = 60;
  PerfMode? suggested;
  String device = '';

  /// Balanced and Battery saver draw at most 60 frames a second. On a 90 or
  /// 120 Hz screen (most Samsung Galaxy phones) that halves the drawing work,
  /// which is where most of the stutter on mid-range phones comes from.
  bool get capFrames => perf != PerfMode.high && refreshRate > 61;

  void applyFrameRate() {
    const MethodChannel('loop/power')
        .invokeMethod<void>('frameRate', capFrames ? 60.0 : 0.0)
        .catchError((Object e) => debugPrint('LOOP: frame rate unchanged: $e'));
  }

  // ---- What the performance settings allow ------------------------------------

  /// Blur strength multiplier for glass; 0 draws glass without blur.
  double get blurScale => switch (perf) {
    PerfMode.high => 1,
    PerfMode.balanced => 0.5,
    PerfMode.saver => 0,
  };

  /// The art background moves only with full effects.
  bool get movingBackdrop =>
      backdrop == Backdrop.moving && motion == Motion.full && perf == PerfMode.high;

  /// A real blur behind everything; otherwise a tiny image scaled up does it for free.
  bool get trueBlurBackdrop => perf == PerfMode.high;
  bool get spinningAllowed => motion == Motion.full;
  bool get visualizerAllowed => perf != PerfMode.saver;

  /// How often the mini player's progress line moves.
  Duration get progressPeriod => switch (perf) {
    PerfMode.high => const Duration(milliseconds: 250),
    PerfMode.balanced => const Duration(milliseconds: 500),
    PerfMode.saver => const Duration(seconds: 1),
  };

  /// Chooses a mode and the animation and artwork levels that go with it.
  void setPerf(PerfMode m) {
    perf = m;
    perfUnset = false;
    motion = switch (m) {
      PerfMode.high => Motion.full,
      PerfMode.balanced => Motion.reduced,
      PerfMode.saver => Motion.reduced,
    };
    art = switch (m) {
      PerfMode.high => ArtQuality.high,
      PerfMode.balanced => ArtQuality.standard,
      PerfMode.saver => ArtQuality.low,
    };
    _savePerf();
  }

  void setMotion(Motion m) {
    motion = m;
    _savePerf();
  }

  void setArt(ArtQuality a) {
    art = a;
    _savePerf();
  }

  void _savePerf() {
    applyFrameRate();
    _prefs?.setString('look.perf', perf.name);
    _prefs?.setString('look.motion', motion.name);
    _prefs?.setString('look.art', art.name);
    applyImageCache();
    notifyListeners();
  }

  void applyImageCache() => PaintingBinding.instance.imageCache.maximumSizeBytes = art.cacheBytes;

  /// Null follows the cover art.
  int? accent;
  final Map<String, double> _numbers = Map.of(defaults);
  final Map<String, bool> _flags = Map.of(flagDefaults);

  static const defaults = {
    'blur': 1.0,
    'tint': 0.0,
    'corner': 1.0,
    'text': 1.0,
    'card': 150.0,
    'dim': 0.66,
    'motion': 1.0,
    'lyrics': 28.0,
    'navHeight': 64.0,
    'cover': 1.0,
    'start': 0.0,
  };
  static const flagDefaults = {
    'black': false,
    'recent': true,
    'sections': true,
    'charts': true,
    'title': false,
    'quick': true,
    'progress': true,
    'next': true,
    'fade': false,
    'dimLyrics': true,
    'artColors': true,
    'visualizer': false,
  };

  /// Allowed range for each number.
  static const ranges = {
    'blur': (0.0, 2.0),
    'tint': (-0.35, 0.35),
    'corner': (0.0, 1.6),
    'text': (0.8, 1.4),
    'card': (100.0, 220.0),
    'dim': (0.2, 0.95),
    'motion': (0.25, 3.0),
    'lyrics': (18.0, 44.0),
    'navHeight': (52.0, 84.0),
    'cover': (0.6, 1.0),
    'start': (0.0, 3.0),
  };

  /// All settings, for a backup.
  Map<String, Object> values() => {
    'mode': mode.name,
    'glass': glass.name,
    'backdrop': backdrop.name,
    'look.cover': cover.name,
    'look.labels': labels.name,
    'look.bar': bar.name,
    'look.font': font.name,
    'look.lyricsAlign': lyricsAlign.name,
    'look.accent': ?accent,
    for (final e in _numbers.entries) 'look.n.${e.key}': e.value,
    for (final e in _flags.entries) 'look.f.${e.key}': e.value,
  };

  /// Applies settings from a backup, ignoring anything unknown.
  void restore(Map<String, Object> v) {
    T? pick<T extends Enum>(String key, List<T> all) =>
        all.where((x) => x.name == v[key]).firstOrNull;
    for (final e in ranges.entries) {
      final x = v['look.n.${e.key}'];
      if (x is num && x.isFinite) {
        number(e.key, x.toDouble().clamp(e.value.$1, e.value.$2).toDouble());
      }
    }
    for (final k in flagDefaults.keys) {
      final x = v['look.f.$k'];
      if (x is bool) flag(k, x);
    }
    final a = v['look.accent'];
    setAccent(a is int && a >= 0xFF000000 && a <= 0xFFFFFFFF ? a : null);
    set(
      mode: pick('mode', ThemeMode.values),
      glass: pick('glass', Glass.values),
      backdrop: pick('backdrop', Backdrop.values),
      cover: pick('look.cover', CoverShape.values),
      labels: pick('look.labels', NavLabels.values),
      bar: pick('look.bar', BarWidth.values),
      font: pick('look.font', LoopFont.values),
      lyricsAlign: pick('look.lyricsAlign', LyricsAlign.values),
    );
  }

  double n(String key) => _numbers[key]!;
  bool on(String key) => _flags[key]!;
  String? get fontFamily => switch (font) {
    LoopFont.standard => null,
    LoopFont.serif => 'serif',
    LoopFont.mono => 'monospace',
    LoopFont.condensed => 'sans-serif-condensed',
  };

  Future<void> init() async {
    final p = _prefs = await SharedPreferences.getInstance();
    T read<T extends Enum>(String key, List<T> values, T fallback) =>
        values.where((v) => v.name == p.getString(key)).firstOrNull ?? fallback;
    mode = read('mode', ThemeMode.values, mode);
    glass = read('glass', Glass.values, glass);
    backdrop = read('backdrop', Backdrop.values, backdrop);
    cover = read('look.cover', CoverShape.values, cover);
    labels = read('look.labels', NavLabels.values, labels);
    bar = read('look.bar', BarWidth.values, bar);
    font = read('look.font', LoopFont.values, font);
    lyricsAlign = read('look.lyricsAlign', LyricsAlign.values, lyricsAlign);
    perfUnset = p.getString('look.perf') == null;
    perf = read('look.perf', PerfMode.values, perf);
    motion = read('look.motion', Motion.values, motion);
    art = read('look.art', ArtQuality.values, art);
    accent = p.getInt('look.accent');
    for (final k in defaults.keys) {
      _numbers[k] = p.getDouble('look.n.$k') ?? defaults[k]!;
    }
    for (final k in flagDefaults.keys) {
      _flags[k] = p.getBool('look.f.$k') ?? flagDefaults[k]!;
    }
  }

  void number(String key, double v) {
    _numbers[key] = v;
    _prefs?.setDouble('look.n.$key', v);
    notifyListeners();
  }

  void flag(String key, bool v) {
    _flags[key] = v;
    _prefs?.setBool('look.f.$key', v);
    notifyListeners();
  }

  void setAccent(int? v) {
    accent = v;
    v == null ? _prefs?.remove('look.accent') : _prefs?.setInt('look.accent', v);
    notifyListeners();
  }

  /// Changes one or more choices.
  void set({
    ThemeMode? mode,
    Glass? glass,
    Backdrop? backdrop,
    CoverShape? cover,
    NavLabels? labels,
    BarWidth? bar,
    LoopFont? font,
    LyricsAlign? lyricsAlign,
  }) {
    this.mode = mode ?? this.mode;
    this.glass = glass ?? this.glass;
    this.backdrop = backdrop ?? this.backdrop;
    this.cover = cover ?? this.cover;
    this.labels = labels ?? this.labels;
    this.bar = bar ?? this.bar;
    this.font = font ?? this.font;
    this.lyricsAlign = lyricsAlign ?? this.lyricsAlign;
    _prefs?.setString('mode', this.mode.name);
    _prefs?.setString('glass', this.glass.name);
    _prefs?.setString('backdrop', this.backdrop.name);
    _prefs?.setString('look.cover', this.cover.name);
    _prefs?.setString('look.labels', this.labels.name);
    _prefs?.setString('look.bar', this.bar.name);
    _prefs?.setString('look.font', this.font.name);
    _prefs?.setString('look.lyricsAlign', this.lyricsAlign.name);
    notifyListeners();
  }

  void reset() {
    for (final e in defaults.entries) {
      number(e.key, e.value);
    }
    for (final e in flagDefaults.entries) {
      flag(e.key, e.value);
    }
    setAccent(null);
    set(
      mode: ThemeMode.dark,
      glass: Glass.frosted,
      backdrop: Backdrop.moving,
      cover: CoverShape.rounded,
      labels: NavLabels.always,
      bar: BarWidth.floating,
      font: LoopFont.standard,
      lyricsAlign: LyricsAlign.left,
    );
  }
}
