import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../ui/look.dart';

/// Suggests a performance mode from what Android reports about the phone.
///
/// Memory and processor count are a rough guide only, so this is a starting
/// point the user can change, never a fixed rule.
PerfMode suggestPerf({required bool lowRam, required int totalMb, required int cores}) {
  if (lowRam || totalMb < 3000 || cores <= 4) return PerfMode.saver;
  if (totalMb < 6000) return PerfMode.balanced;
  return PerfMode.high;
}

/// Frame timings and memory, collected only while the performance page asks.
class PerfStats extends ChangeNotifier {
  /// Time from launch to LOOP's first screen.
  Duration? startup;

  int frames = 0, janky = 0;
  Duration _build = Duration.zero, _raster = Duration.zero, worst = Duration.zero;
  bool _on = false;

  /// A frame slower than this misses a 60 Hz refresh.
  static const budget = Duration(microseconds: 16667);

  Duration get averageBuild => frames == 0 ? Duration.zero : _build ~/ frames;
  Duration get averageRaster => frames == 0 ? Duration.zero : _raster ~/ frames;
  int get memoryMb => ProcessInfo.currentRss >> 20;
  int get imageCacheMb => PaintingBinding.instance.imageCache.currentSizeBytes >> 20;

  void start() {
    if (_on) return;
    _on = true;
    reset();
    SchedulerBinding.instance.addTimingsCallback(_timings);
  }

  void stop() {
    if (!_on) return;
    _on = false;
    SchedulerBinding.instance.removeTimingsCallback(_timings);
  }

  void reset() {
    frames = janky = 0;
    _build = _raster = worst = Duration.zero;
    notifyListeners();
  }

  void _timings(List<FrameTiming> list) {
    for (final t in list) {
      frames++;
      _build += t.buildDuration;
      _raster += t.rasterDuration;
      final total = t.totalSpan;
      if (total > worst) worst = total;
      if (t.buildDuration > budget || t.rasterDuration > budget) janky++;
    }
    notifyListeners();
  }
}

final perfStats = PerfStats();
