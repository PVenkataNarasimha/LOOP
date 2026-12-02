import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'glass.dart';

const _control = MethodChannel('loop/visualizer');
const _bands = EventChannel('loop/visualizer/bands');

/// Spectrum bars of what LOOP is playing.
///
/// Android's Visualizer runs only while this is on screen, the app is in the
/// foreground and music is playing, so it costs nothing the rest of the time.
class SpectrumBars extends StatefulWidget {
  const SpectrumBars({super.key, this.height = 56});
  final double height;
  @override
  State<SpectrumBars> createState() => _SpectrumBarsState();
}

class _SpectrumBarsState extends State<SpectrumBars> with WidgetsBindingObserver {
  final _levels = ValueNotifier<List<double>>(List.filled(32, 0));
  StreamSubscription<dynamic>? _data;
  StreamSubscription<int?>? _session;
  StreamSubscription<bool>? _playing;
  int? _id;
  bool _foreground = true, _running = false, _allowed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _askThenStart();
  }

  Future<void> _askThenStart() async {
    try {
      _allowed = await _control.invokeMethod<bool>('permission') ?? false;
    } catch (_) {
      _allowed = false;
    }
    if (!mounted) return;
    if (!_allowed) {
      look.flag('visualizer', false);
      toast(context, 'The visualizer needs permission to read the sound LOOP plays');
      return;
    }
    _data = _bands.receiveBroadcastStream().listen(_onBands);
    _session = player.audioSessionId.listen((id) {
      _id = id;
      _sync(restart: true);
    });
    _playing = player.playing.listen((_) => _sync());
  }

  void _onBands(dynamic v) {
    if (v is! List) return;
    final old = _levels.value;
    // Rise fast, fall slowly, so bars do not flicker.
    _levels.value = [
      for (var i = 0; i < old.length && i < v.length; i++)
        max((v[i] as num).toDouble(), old[i] * 0.82),
    ];
  }

  Future<void> _sync({bool restart = false}) async {
    final want = _allowed && _foreground && player.isPlaying && _id != null && _id! > 0;
    if (want && (!_running || restart)) {
      try {
        await _control.invokeMethod('start', _id);
        _running = true;
      } catch (e) {
        _running = false;
        debugPrint('LOOP: visualizer could not start: $e');
      }
    } else if (!want && _running) {
      _running = false;
      await _control.invokeMethod('stop');
      _levels.value = List.filled(32, 0);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _data?.cancel();
    _session?.cancel();
    _playing?.cancel();
    if (_running) _control.invokeMethod('stop');
    _levels.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: SizedBox(
      height: widget.height,
      width: double.infinity,
      child: CustomPaint(painter: _BarsPainter(_levels, Theme.of(context).colorScheme.primary)),
    ),
  );
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.levels, this.color) : super(repaint: levels);
  final ValueNotifier<List<double>> levels;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final l = levels.value;
    if (l.isEmpty) return;
    final slot = size.width / l.length;
    final paint = Paint()..color = color.withValues(alpha: 0.8);
    for (var i = 0; i < l.length; i++) {
      final h = max(2.0, l[i] * size.height);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(i * slot + slot * 0.18, size.height - h, slot * 0.64, h),
          const Radius.circular(3),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) => old.color != color || old.levels != levels;
}
