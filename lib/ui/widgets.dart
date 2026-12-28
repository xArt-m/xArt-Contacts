import 'package:flutter/material.dart';
import '../core/i18n.dart';
import '../core/theme.dart';

Future<bool> confirmDialog(BuildContext context, String title, String body, {String? yes, Color? color}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => Directionality(
      textDirection: L10n.rtl ? TextDirection.rtl : TextDirection.ltr,
      child: AlertDialog(
        backgroundColor: const Color(0xF0101A2E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.white.o(0.18))),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        content: SingleChildScrollView(child: Text(body, style: const TextStyle(color: C.text2, height: 1.6))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('cancel'.tr)),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(yes ?? 'continue'.tr, style: TextStyle(color: color ?? C.cyan, fontWeight: FontWeight.w800))),
        ],
      ),
    ),
  );
  return r == true;
}

class ChipX extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  const ChipX({super.key, required this.label, required this.selected, required this.onTap});
  @override
  Widget build(BuildContext context) => Pressable(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(30), color: selected ? C.cyan.o(0.18) : Colors.white.o(0.06), border: Border.all(color: selected ? C.cyan : Colors.white.o(0.16))),
          child: Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: selected ? C.cyan : C.text2)),
        ),
      );
}

class CountUp extends StatelessWidget {
  final int value;
  final TextStyle? style;
  final Duration duration;
  final Curve curve;
  const CountUp(this.value, {super.key, this.style, this.duration = const Duration(milliseconds: 500), this.curve = Curves.easeOutCubic});
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: value.toDouble()),
        duration: duration,
        curve: curve,
        builder: (context, v, _) => Text('${v.round()}', style: style),
      );
}

class StatTile extends StatelessWidget {
  final String label;
  final int value;
  final Color? color;
  const StatTile({super.key, required this.label, required this.value, this.color});
  @override
  Widget build(BuildContext context) {
    final c = color ?? C.cyan;
    return Expanded(
      child: Glass(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
        radius: 18,
        child: Column(children: [
          CountUp(value, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: c)),
          const SizedBox(height: 3),
          Text(label, style: const TextStyle(fontSize: 11.5, color: C.text2), maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
      ),
    );
  }
}

class XField extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final TextInputType type;
  final String? hint;
  final bool enabled;
  final IconData? icon;
  final bool ltr;
  const XField({super.key, required this.label, required this.controller, this.type = TextInputType.text, this.hint, this.enabled = true, this.icon, this.ltr = true});
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        const SizedBox(height: 8),
        TextField(
          controller: controller,
          enabled: enabled,
          keyboardType: type,
          textDirection: ltr ? TextDirection.ltr : null,
          decoration: InputDecoration(hintText: hint, prefixIcon: icon == null ? null : Icon(icon, size: 20)),
        ),
      ]);
}
