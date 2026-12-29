import 'package:flutter/material.dart';
import '../core/theme.dart';

/// Cinematic intro (v4.4): a short 1.5s premium reveal —
/// the logo settles in with a soft light sweep, the "xArt" wordmark letters
/// rise in one by one, "CONTACTS" tracks out beneath them, a hairline grows,
/// then the whole frame fades and gently scales away. No face-off morphs, no
/// ring drawing, no TextPainter measuring, no long artificial wait.
/// Tap anywhere to skip instantly.
class SplashOverlay extends StatefulWidget {
  final VoidCallback onDone;
  const SplashOverlay({super.key, required this.onDone});

  /// Total splash duration: cinematic but short.
  static const Duration kDuration = Duration(milliseconds: 1500);

  @override
  State<SplashOverlay> createState() => _SplashOverlayState();
}

class _SplashOverlayState extends State<SplashOverlay> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: SplashOverlay.kDuration);
  bool _gone = false;

  @override
  void initState() {
    super.initState();
    _c.forward().whenComplete(_finish);
  }

  void _finish() {
    if (_gone) return;
    _gone = true;
    widget.onDone();
  }

  void _skip() {
    if (_gone) return;
    _c.value = 1.0;
    _finish();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  double _seg(double t, double a, double b, [Curve cv = Curves.easeOutCubic]) => cv.transform(((t - a) / (b - a)).clamp(0.0, 1.0));

  Widget _glow(double s, Color c) => RepaintBoundary(
        child: Container(
          width: s,
          height: s,
          decoration: BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: [c, c.o(0)])),
        ),
      );

  Widget _letter(String ch, double t, Color color, double delay) {
    final p = _seg(t, 0.30 + delay, 0.62 + delay);
    return Opacity(
      opacity: p,
      child: Transform.translate(
        offset: Offset(0, 14 * (1 - p)),
        child: Text(ch, style: TextStyle(fontSize: 38, fontWeight: FontWeight.w900, letterSpacing: 0.2, color: color)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _skip,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final t = _c.value;
          final logo = _seg(t, 0.0, 0.34);
          final sweep = _seg(t, 0.28, 0.72, Curves.easeInOutCubic);
          final contacts = _seg(t, 0.55, 0.85);
          final line = _seg(t, 0.48, 0.88, Curves.easeInOutCubic);
          final fade = 1 - _seg(t, 0.86, 1.0, Curves.easeIn);
          final scaleOut = 1 - 0.035 * _seg(t, 0.86, 1.0, Curves.easeIn);
          return Opacity(
            opacity: fade.clamp(0.0, 1.0),
            child: Transform.scale(
              scale: scaleOut,
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [C.bg2, C.bg, C.bg]),
                ),
                child: Stack(children: [
                  Positioned(top: -150, right: -110, child: _glow(330, C.blue.o(0.20))),
                  Positioned(bottom: -130, left: -130, child: _glow(310, C.cyan.o(0.13))),
                  Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Opacity(
                        opacity: logo,
                        child: Transform.scale(
                          scale: 0.94 + 0.06 * logo,
                          child: Container(
                            padding: const EdgeInsets.all(15),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(34),
                              color: Colors.white.o(0.04),
                              border: Border.all(color: Colors.white.o(0.11)),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(23),
                              child: SizedBox(
                                width: 98,
                                height: 98,
                                child: Stack(children: [
                                  Positioned.fill(child: Image.asset('assets/icon/logo.png', fit: BoxFit.cover)),
                                  // soft light sweep across the logo (clipped, cheap transform only)
                                  Positioned.fill(
                                    child: Transform.translate(
                                      offset: Offset(-140 + 280 * sweep, 0),
                                      child: Transform.rotate(
                                        angle: -0.35,
                                        child: Container(
                                          width: 44,
                                          decoration: BoxDecoration(
                                            gradient: LinearGradient(
                                              begin: Alignment.centerLeft,
                                              end: Alignment.centerRight,
                                              colors: [Colors.transparent, Colors.white.o(0.20 * sweep * (1 - sweep) * 4), Colors.transparent],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ]),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          _letter('x', t, C.cyan, 0.0),
                          _letter('A', t, Colors.white, 0.06),
                          _letter('r', t, Colors.white, 0.12),
                          _letter('t', t, Colors.white, 0.18),
                        ]),
                      ),
                      const SizedBox(height: 4),
                      Opacity(
                        opacity: contacts,
                        child: Text(
                          'CONTACTS',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, letterSpacing: 6 * (1 - contacts) + 1.2, color: C.text2),
                        ),
                      ),
                      const SizedBox(height: 20),
                      Container(
                        width: 124 * line,
                        height: 2.5,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(2),
                          gradient: LinearGradient(colors: [C.blue, C.cyan]),
                        ),
                      ),
                    ]),
                  ),
                ]),
              ),
            ),
          );
        },
      ),
    );
  }
}
