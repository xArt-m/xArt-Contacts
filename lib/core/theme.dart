import 'dart:ui';
import 'package:flutter/material.dart';

// ====================================================================== design system
class AppTheme {
  final String id, name;
  final Color bg, bg2, a1, a2, a3, onAccent;
  const AppTheme(this.id, this.name, this.bg, this.bg2, this.a1, this.a2, this.a3, {this.onAccent = Colors.black});
}

/// Preserve the existing theme picker, but keep every option within the brand's
/// strict black, white, and neutral-gray palette.
class ThemeCfg {
  static final ValueNotifier<int> index = ValueNotifier<int>(0);
  static const List<AppTheme> all = [
    AppTheme('onyx', 'Onyx', Color(0xFF030303), Color(0xFF101010), Color(0xFFB8B8B8), Color(0xFFF7F7F7), Color(0xFF777777)),
    AppTheme('mono', 'Mono', Color(0xFF000000), Color(0xFF0E0E0E), Color(0xFFD0D0D0), Color(0xFFFFFFFF), Color(0xFF888888)),
    AppTheme('graphite', 'Graphite', Color(0xFF050505), Color(0xFF151515), Color(0xFFA8A8A8), Color(0xFFEAEAEA), Color(0xFF6F6F6F)),
    AppTheme('silver', 'Silver', Color(0xFF080808), Color(0xFF191919), Color(0xFFC2C2C2), Color(0xFFF2F2F2), Color(0xFF8A8A8A)),
    AppTheme('slate', 'Slate', Color(0xFF020202), Color(0xFF0C0C0C), Color(0xFF9C9C9C), Color(0xFFE2E2E2), Color(0xFF666666)),
    AppTheme('ash', 'Ash', Color(0xFF070707), Color(0xFF171717), Color(0xFFB0B0B0), Color(0xFFFFFFFF), Color(0xFF808080)),
    AppTheme('carbon', 'Carbon', Color(0xFF010101), Color(0xFF121212), Color(0xFFAAAAAA), Color(0xFFF0F0F0), Color(0xFF707070)),
  ];
  static AppTheme get cur => all[index.value.clamp(0, all.length - 1)];
}

class C {
  static Color get bg => ThemeCfg.cur.bg;
  static Color get bg2 => ThemeCfg.cur.bg2;
  static Color get blue => ThemeCfg.cur.a1;
  static Color get cyan => ThemeCfg.cur.a2;
  static Color get purple => ThemeCfg.cur.a3;
  static Color get onAccent => ThemeCfg.cur.onAccent;
  static const text = Color(0xFFFFFFFF);
  static const text2 = Color(0xFFB5B5B5);
  // Use value, icon, and copy together to convey status without chromatic color.
  static const ok = Color(0xFFF2F2F2);
  static const err = Color(0xFF9A9A9A);
  static const warn = Color(0xFFC8C8C8);
}

extension Alpha on Color {
  Color o(double v) => withValues(alpha: v.clamp(0.0, 1.0));
}

/// Glass tuning. `level` = TRANSPARENCY from 0 (solid frosted) to 1 (fully clear, only the light rim stays).
class GlassCfg {
  static final ValueNotifier<double> level = ValueNotifier<double>(0.35);
  static final ValueNotifier<bool> lite = ValueNotifier<bool>(false);
  static double get t => level.value.clamp(0.0, 1.0);
  static double get surface => 1 - t;
  static double get blur => 4 + 10 * surface;
}

ThemeData buildTheme() {
  final base = ThemeData.dark(useMaterial3: true);
  OutlineInputBorder b(Color c, [double w = 1]) => OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: c, width: w));
  return base.copyWith(
    scaffoldBackgroundColor: C.bg,
    colorScheme: ColorScheme.dark(primary: C.blue, secondary: C.cyan, tertiary: C.purple, surface: C.bg2, error: C.err),
    textTheme: base.textTheme.apply(bodyColor: C.text, displayColor: C.text),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white.o(0.06),
      border: b(Colors.white.o(0.18)),
      enabledBorder: b(Colors.white.o(0.18)),
      focusedBorder: b(C.cyan, 1.4),
      labelStyle: const TextStyle(color: C.text2),
      hintStyle: TextStyle(color: C.text2.o(0.6)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: const Color(0xEE141B2A),
      contentTextStyle: const TextStyle(color: C.text),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
  );
}

// ====================================================================== background
/// Static monochrome canvas. The intro animation is isolated to the splash;
/// the working screens avoid an always-running background ticker.
class AuroraBackground extends StatelessWidget {
  const AuroraBackground({super.key});

  @override
  Widget build(BuildContext context) => const DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0.72, -0.92),
            radius: 1.45,
            colors: [Color(0xFF1B1B1B), Color(0xFF090909), Color(0xFF000000)],
            stops: [0, 0.48, 1],
          ),
        ),
        child: SizedBox.expand(),
      );
}

// ====================================================================== glass
class GlassRimPainter extends CustomPainter {
  final double radius;
  final Color accent;
  final double strength;
  const GlassRimPainter(this.radius, {this.accent = const Color(0xFFB8B8B8), this.strength = 1});

  @override
  void paint(Canvas canvas, Size s) {
    if (s.isEmpty) return;
    final rect = Offset.zero & s;
    final rr = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    canvas.drawRRect(
      rr.deflate(0.7),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.white.o(0.11 * strength),
    );
    canvas.drawRRect(
      rr.deflate(2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.6
        ..color = accent.o(0.08 * strength),
    );
  }

  @override
  bool shouldRepaint(covariant GlassRimPainter o) => o.radius != radius || o.accent != accent || o.strength != strength;
}

/// Light glass card (no backdrop blur => smooth). Transparency comes from the Settings slider (0..1).
class Glass extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? tint;
  final VoidCallback? onTap;
  const Glass({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.radius = 18, this.tint, this.onTap});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: GlassCfg.level,
      builder: (context, _, __) {
        final s = GlassCfg.surface;
        final inner = CustomPaint(
          foregroundPainter: GlassRimPainter(radius, accent: tint ?? C.cyan),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              color: Color.lerp(C.bg2, Colors.black, 0.3)!.o(0.05 + 0.9 * s),
              border: Border.all(color: Colors.white.o(0.04 + 0.08 * s)),
            ),
            child: child,
          ),
        );
        return onTap == null ? inner : Pressable(onTap: onTap, child: inner);
      },
    );
  }
}

class GlassLite extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? border;
  const GlassLite({super.key, required this.child, this.padding = const EdgeInsets.all(12), this.radius = 16, this.border});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
        valueListenable: GlassCfg.level,
        builder: (context, _, __) {
          final s = GlassCfg.surface;
          return CustomPaint(
            foregroundPainter: GlassRimPainter(radius, accent: border ?? C.cyan, strength: 0.7),
            child: Container(
              padding: padding,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                color: Color.lerp(C.bg2, Colors.black, 0.32)!.o(0.05 + 0.88 * s),
                border: Border.all(color: Colors.white.o(0.04 + 0.07 * s)),
              ),
              child: child,
            ),
          );
        },
      );
}

/// REAL frosted glass (backdrop blur). Use only for a few small surfaces: dock, capsule, panels, sheets.
class FrostBox extends StatelessWidget {
  final Widget child;
  final double radius;
  final Color? accent;
  final EdgeInsetsGeometry padding;
  const FrostBox({super.key, required this.child, this.radius = 24, this.accent, this.padding = EdgeInsets.zero});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
        valueListenable: GlassCfg.level,
        builder: (context, _, __) => ValueListenableBuilder<bool>(
          valueListenable: GlassCfg.lite,
          builder: (context, lite, ___) {
            final s = GlassCfg.surface;
            final surface = CustomPaint(
              foregroundPainter: GlassRimPainter(radius, accent: accent ?? C.cyan),
              child: Container(
                padding: padding,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(radius),
                  color: Color.lerp(C.bg2, Colors.black, 0.28)!.o(0.08 + 0.86 * s),
                  border: Border.all(color: Colors.white.o(0.06 + 0.08 * s)),
                ),
                child: child,
              ),
            );
            return ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: lite ? surface : BackdropFilter(filter: ImageFilter.blur(sigmaX: GlassCfg.blur, sigmaY: GlassCfg.blur), child: surface),
            );
          },
        ),
      );
}

// ====================================================================== buttons & bits
class Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  const Pressable({super.key, required this.child, this.onTap, this.onLongPress});
  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool down = false;
  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.onTap == null ? null : (_) => setState(() => down = true),
        onTapCancel: () => setState(() => down = false),
        onTapUp: (_) => setState(() => down = false),
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        child: AnimatedScale(scale: down ? 0.965 : 1, duration: Duration(milliseconds: down ? 80 : 220), curve: down ? Curves.easeOut : Curves.easeOutBack, child: widget.child),
      );
}

class FadeSlideIn extends StatelessWidget {
  final Widget child;
  final Duration delay;
  const FadeSlideIn({super.key, required this.child, this.delay = Duration.zero});
  @override
  Widget build(BuildContext context) {
    final total = 380 + delay.inMilliseconds;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: total),
      curve: Interval(delay.inMilliseconds / total, 1, curve: Curves.easeOutCubic),
      builder: (context, v, ch) => Opacity(opacity: v, child: Transform.translate(offset: Offset(0, 16 * (1 - v)), child: ch)),
      child: child,
    );
  }
}

class GradientButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool busy;
  const GradientButton({super.key, required this.label, this.icon, this.onPressed, this.busy = false});
  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !busy;
    final fg = C.onAccent;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: Pressable(
        onTap: enabled ? onPressed : null,
        child: Container(
          height: 52,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            gradient: LinearGradient(colors: [C.blue, C.purple]),
            boxShadow: [BoxShadow(color: C.purple.o(0.30), blurRadius: 16, offset: const Offset(0, 5))],
            border: Border.all(color: Colors.white.o(0.25)),
          ),
          child: Center(
            child: busy
                ? SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: fg))
                : Row(mainAxisSize: MainAxisSize.min, children: [
                    if (icon != null) ...[Icon(icon, size: 20, color: fg), const SizedBox(width: 8)],
                    Flexible(child: Text(label, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: fg))),
                  ]),
          ),
        ),
      ),
    );
  }
}

class GlassButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final Color? color;
  const GlassButton({super.key, required this.label, this.icon, this.onPressed, this.color});
  @override
  Widget build(BuildContext context) {
    final c = color ?? C.cyan;
    return Opacity(
      opacity: onPressed == null ? 0.45 : 1,
      child: Pressable(
        onTap: onPressed,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), color: c.o(0.12), border: Border.all(color: c.o(0.45))),
          child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
            if (icon != null) ...[Icon(icon, size: 18, color: c), const SizedBox(width: 7)],
            Flexible(child: Text(label, style: TextStyle(color: c, fontWeight: FontWeight.w700, fontSize: 13.5), maxLines: 1, overflow: TextOverflow.ellipsis)),
          ]),
        ),
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const SectionTitle(this.text, {super.key, this.trailing});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 10),
        child: Row(children: [Expanded(child: Text(text, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, letterSpacing: 0.2))), if (trailing != null) trailing!]),
      );
}

class Pill extends StatelessWidget {
  final String text;
  final Color? color;
  final IconData? icon;
  const Pill(this.text, {super.key, this.color, this.icon});
  @override
  Widget build(BuildContext context) {
    final c = color ?? C.cyan;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(color: c.o(0.14), borderRadius: BorderRadius.circular(30), border: Border.all(color: c.o(0.4))),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 13, color: c), const SizedBox(width: 5)],
        Flexible(child: Text(text, style: TextStyle(color: c, fontSize: 11.5, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis)),
      ]),
    );
  }
}

class BrandMark extends StatelessWidget {
  const BrandMark({super.key});
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.asset('assets/icon/logo.png', width: 34, height: 34)),
        const SizedBox(width: 8),
        const Text('X.Art Contacts', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
      ]);
}

class PageScaffold extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> children;
  final Future<void> Function()? onRefresh;
  final Widget? action;
  const PageScaffold({super.key, required this.title, this.subtitle, required this.children, this.onRefresh, this.action});

  @override
  Widget build(BuildContext context) {
    final list = ListView(
      physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
      cacheExtent: 600,
      padding: EdgeInsets.fromLTRB(18, MediaQuery.of(context).padding.top + 52, 18, 24 + MediaQuery.of(context).padding.bottom),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(children: [const BrandMark(), const Spacer(), if (action != null) action!]),
        ),
        const SizedBox(height: 20),
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Container(width: 4, height: 40, decoration: BoxDecoration(borderRadius: BorderRadius.circular(4), gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [C.cyan, C.blue]))),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ShaderMask(shaderCallback: (r) => LinearGradient(colors: [Colors.white, C.cyan.o(0.9)]).createShader(r), child: Text(title, style: const TextStyle(fontSize: 27, fontWeight: FontWeight.w900, letterSpacing: -0.4, color: Colors.white))),
            if (subtitle != null) Padding(padding: const EdgeInsets.only(top: 3), child: Text(subtitle!, style: const TextStyle(color: C.text2, fontSize: 12.5))),
          ])),
        ]),
        const SizedBox(height: 18),
        for (var i = 0; i < children.length; i++) FadeSlideIn(key: ValueKey('ps$i'), delay: Duration(milliseconds: 55 * (i > 7 ? 7 : i)), child: children[i]),
      ],
    );
    if (onRefresh == null) return list;
    return RefreshIndicator(color: C.cyan, backgroundColor: C.bg2, onRefresh: onRefresh!, child: list);
  }
}

String two(int n) => n.toString().padLeft(2, '0');
