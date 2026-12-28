import 'package:flutter/material.dart';
import '../core/theme.dart';

/// Intro (v4.2, completely replaced): a short, calm 1.15s reveal —
/// logo gently scales/fades in, the wordmark rises once, a hairline progress
/// bar fills, then everything fades out. No spinning letters, no morphing
/// text measured with TextPainter every frame, no ring drawing.
/// Tap anywhere to skip.
class SplashOverlay extends StatefulWidget {
  final VoidCallback onDone;
  const SplashOverlay({super.key, required this.onDone});

  /// Total splash duration. Kept short on purpose: the app must feel instant.
  static const Duration kDuration = Duration(milliseconds: 1150);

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
    // Jump straight to the end (the final segment is already a fade-out, so the
    // splash simply disappears) and finish synchronously — deterministic on tap.
    _c.value = 1.0;
    _finish();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  double _seg(double t, double a, double b, [Curve cv = Curves.easeOutCubic]) => cv.transform(((t - a) / (b - a)).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _skip,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final t = _c.value;
          final logo = _seg(t, 0.0, 0.38);
          final title = _seg(t, 0.16, 0.52);
          final tag = _seg(t, 0.38, 0.68);
          final fade = 1 - _seg(t, 0.84, 1.0, Curves.easeIn);
          return Opacity(
            opacity: fade.clamp(0.0, 1.0),
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [C.bg2, C.bg, C.bg]),
              ),
              child: Stack(children: [
                // static soft glows (no per-frame repaint work)
                Positioned(top: -140, right: -110, child: _glow(320, C.blue.o(0.22))),
                Positioned(bottom: -120, left: -130, child: _glow(300, C.cyan.o(0.14))),
                Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Opacity(
                      opacity: logo,
                      child: Transform.scale(
                        scale: 0.92 + 0.08 * logo,
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(32),
                            color: Colors.white.o(0.04),
                            border: Border.all(color: Colors.white.o(0.10)),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(22),
                            child: Image.asset('assets/icon/logo.png', width: 96, height: 96),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 22),
                    Opacity(
                      opacity: title,
                      child: Transform.translate(
                        offset: Offset(0, 10 * (1 - title)),
                        child: Text.rich(
                          TextSpan(children: [
                            const TextSpan(text: 'xArt', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w900, letterSpacing: 0.2, color: Colors.white)),
                            TextSpan(
                              text: ' Contacts',
                              style: TextStyle(fontSize: 32, fontWeight: FontWeight.w900, letterSpacing: 0.2, color: C.cyan),
                            ),
                          ]),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Opacity(
                      opacity: tag,
                      child: const Text(
                        'Offline • Fast • Private',
                        style: TextStyle(color: C.text2, fontSize: 12.5, letterSpacing: 0.8),
                      ),
                    ),
                    const SizedBox(height: 26),
                    SizedBox(
                      width: 132,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: t.clamp(0.0, 1.0),
                          minHeight: 3,
                          color: C.cyan,
                          backgroundColor: Colors.white.o(0.08),
                        ),
                      ),
                    ),
                  ]),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }

  Widget _glow(double s, Color c) => RepaintBoundary(
        child: Container(
          width: s,
          height: s,
          decoration: BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: [c, c.o(0)])),
        ),
      );
}
