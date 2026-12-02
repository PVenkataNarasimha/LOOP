import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'logo_path.dart';

/// The handwritten "l∞p" wordmark.
class LoopLogo extends StatelessWidget {
  const LoopLogo({super.key, this.height = 40, this.color, this.progress = 1});
  final double height;
  final Color? color;

  /// How much has been written, left to right (0 to 1).
  final double progress;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'LOOP',
    child: SizedBox(
      width: height * logoAspect,
      height: height,
      child: CustomPaint(
        painter: _LogoPainter(color ?? Theme.of(context).colorScheme.onSurface, progress),
      ),
    ),
  );
}

class _LogoPainter extends CustomPainter {
  _LogoPainter(this.color, this.progress);
  final Color color;
  final double progress;

  static final List<Path> _glyphs = [for (final g in logoGlyphs) _build(g)];

  static Path _build(List<Object> g) {
    final p = Path()..fillType = PathFillType.evenOdd;
    double n(int i) => (g[i] as num).toDouble();
    var i = 0;
    while (i < g.length) {
      switch (g[i]) {
        case 'M':
          p.moveTo(n(i + 1), n(i + 2));
          i += 3;
        case 'L':
          p.lineTo(n(i + 1), n(i + 2));
          i += 3;
        case 'Q':
          p.quadraticBezierTo(n(i + 1), n(i + 2), n(i + 3), n(i + 4));
          i += 5;
        case 'C':
          p.cubicTo(n(i + 1), n(i + 2), n(i + 3), n(i + 4), n(i + 5), n(i + 6));
          i += 7;
        default:
          p.close();
          i += 1;
      }
    }
    return p;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0) return;
    final s = size.height;
    canvas.save();
    canvas.scale(s);
    final w = logoAspect;
    final paint = Paint()..color = color;
    if (progress < 1) {
      // A soft pen edge that moves across as the word is written.
      final edge = progress * (w + 0.3);
      paint.shader = LinearGradient(
        colors: [color, color, color.withValues(alpha: 0)],
        stops: const [0, 0.82, 1],
      ).createShader(Rect.fromLTRB(edge - 1.6, 0, edge, 1));
      canvas.clipRect(Rect.fromLTRB(-0.1, -0.1, edge, 1.1));
    }
    for (final g in _glyphs) {
      canvas.drawPath(g, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LogoPainter old) => old.color != color || old.progress != progress;
}

/// Shown while LOOP starts: writes the wordmark, then fades into [app].
class LoopSplash extends StatefulWidget {
  const LoopSplash({super.key, required this.app});
  final Future<Widget> app;
  @override
  State<LoopSplash> createState() => _LoopSplashState();
}

class _LoopSplashState extends State<LoopSplash> with TickerProviderStateMixin {
  static const background = Color(0xFF121212);
  late final _write = AnimationController(vsync: this, duration: const Duration(milliseconds: 1300))
    ..forward();
  late final _breathe = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );
  Widget? _app;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _write.addStatusListener((s) {
      if (s == AnimationStatus.completed && _app == null) {
        _breathe.repeat(reverse: true);
      }
    });
    unawaited(_wait());
  }

  Future<void> _wait() async {
    try {
      final app = await widget.app;
      await _write.forward().orCancel.catchError((_) {});
      if (mounted) setState(() => _app = app);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  void dispose() {
    _write.dispose();
    _breathe.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 450),
    child:
        _app ??
        Directionality(
          key: const ValueKey('splash'),
          textDirection: TextDirection.ltr,
          child: ColoredBox(
            color: background,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedBuilder(
                    animation: Listenable.merge([_write, _breathe]),
                    builder: (_, _) => Opacity(
                      opacity: 1 - _breathe.value * 0.35,
                      child: LoopLogo(
                        height: 120,
                        color: const Color(0xFFEDEDED),
                        progress: Curves.easeInOutCubic.transform(_write.value),
                      ),
                    ),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'LOOP could not start.\n$_error',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Color(0xFFFFB4AB), fontSize: 14),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
  );
}
