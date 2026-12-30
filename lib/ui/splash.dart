import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../core/theme.dart';

/// Monochrome product intro: adaptive brand mark, drawn ring, then the X.Art Contacts wordmark.
class SplashOverlay extends StatefulWidget {
  final VoidCallback onDone;
  const SplashOverlay({super.key, required this.onDone});
  @override
  State<SplashOverlay> createState() => _SplashOverlayState();
}

class _SplashOverlayState extends State<SplashOverlay> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2850));
  bool _gone = false;
  static const TextStyle _st = TextStyle(fontSize: 40, fontWeight: FontWeight.w900, letterSpacing: 0.8, color: Colors.white, height: 1.1);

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

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  double _seg(double t, double a, double b, [Curve cv = Curves.easeInOutCubic]) => cv.transform(((t - a) / (b - a)).clamp(0.0, 1.0));

  double _w(String s) {
    final tp = TextPainter(text: TextSpan(text: s, style: _st), textDirection: TextDirection.ltr)..layout();
    return tp.width;
  }

  @override
  Widget build(BuildContext context) {
    final wBrand = _w('X.Art');
    final wProduct = _w('X.Art Contacts');
    final boxW = math.max(wBrand, wProduct) + 24;
    return GestureDetector(
      onTap: () => _c.animateTo(1, duration: const Duration(milliseconds: 280)),
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final t = _c.value;
          final logo = _seg(t, 0.0, 0.22, Curves.easeOutCubic);
          final ring = _seg(t, 0.05, 0.42);
          final brandIn = _seg(t, 0.28, 0.46, Curves.easeOutCubic);
          final morph = _seg(t, 0.56, 0.78);
          final pulse = math.sin(_seg(t, 0.56, 0.80, Curves.linear) * math.pi);
          final tag = _seg(t, 0.80, 0.94);
          final fade = 1 - _seg(t, 0.93, 1.0, Curves.easeIn);
          final brandX = (boxW - wBrand) / 2 + ((boxW - wProduct) / 2 - (boxW - wBrand) / 2) * morph;
          final contactsX = (boxW - wProduct) / 2 + wBrand;
          return Opacity(
            opacity: fade,
            child: Container(
              color: C.bg,
              child: Stack(children: [
                const Positioned.fill(child: AuroraBackground()),
                Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    SizedBox(
                      width: 176,
                      height: 176,
                      child: Stack(alignment: Alignment.center, children: [
                        CustomPaint(size: const Size(176, 176), painter: _ArcPainter(ring, pulse, C.cyan)),
                        Container(
                          width: 138,
                          height: 138,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: RadialGradient(colors: [Colors.white.o(0.17), C.blue.o(0.12), C.bg.o(0.55)]),
                            border: Border.all(color: Colors.white.o(0.22)),
                            boxShadow: [BoxShadow(color: C.cyan.o(0.20 + 0.16 * pulse), blurRadius: 34 + 12 * pulse, spreadRadius: 1)],
                          ),
                          child: Center(child: Opacity(opacity: logo, child: Transform.rotate(angle: (1 - logo) * -0.16, child: Transform.scale(scale: 0.72 + 0.28 * logo + 0.04 * pulse, child: ClipRRect(borderRadius: BorderRadius.circular(30), child: Image.asset('assets/icon/logo.png', width: 106, height: 106)))))),
                        ),
                        Positioned(top: 14, right: 26, child: Opacity(opacity: ring, child: Container(width: 7, height: 7, decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white, boxShadow: [BoxShadow(color: C.cyan.o(0.9), blurRadius: 14, spreadRadius: 3)])))),
                      ]),
                    ),
                    const SizedBox(height: 26),
                    SizedBox(
                      width: boxW,
                      height: 60,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: Stack(children: [
                          Positioned(left: brandX, top: 0, child: Opacity(opacity: brandIn, child: Transform.translate(offset: Offset(0, 14 * (1 - brandIn)), child: Text('X.Art', style: _st)))),
                          Positioned(left: contactsX, top: 0, child: Opacity(opacity: morph, child: Transform.translate(offset: Offset(24 * (1 - morph), 0), child: ShaderMask(shaderCallback: (r) => LinearGradient(colors: [Colors.white, C.text2]).createShader(r), child: Text(' Contacts', style: _st))))),
                        ]),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Opacity(opacity: tag, child: Transform.translate(offset: Offset(0, 8 * (1 - tag)), child: const Text('Contacts • Private • Offline', style: TextStyle(color: C.text2, fontSize: 13.5, letterSpacing: 0.6)))),
                  ]),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }
}

class _ArcPainter extends CustomPainter {
  final double p, pulse;
  final Color c;
  _ArcPainter(this.p, this.pulse, this.c);
  @override
  void paint(Canvas canvas, Size s) {
    final r = Rect.fromCircle(center: Offset(s.width / 2, s.height / 2), radius: s.width / 2 - 4 + 4 * pulse);
    canvas.drawArc(r, -math.pi / 2, math.pi * 2 * p, false, Paint()..style = PaintingStyle.stroke..strokeWidth = 2.2..strokeCap = StrokeCap.round..color = c.o(0.9 - 0.4 * pulse));
  }

  @override
  bool shouldRepaint(covariant _ArcPainter o) => o.p != p || o.pulse != pulse || o.c != c;
}
