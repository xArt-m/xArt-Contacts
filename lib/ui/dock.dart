import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../core/state.dart';
import '../core/theme.dart';

class DockItem {
  final IconData icon, iconActive;
  final String label;
  const DockItem(this.icon, this.iconActive, this.label);
}

/// Floating liquid-glass dock (3 destinations) with a sliding glow capsule.
class FloatDock extends StatelessWidget {
  final List<DockItem> items;
  final int index;
  final ValueChanged<int> onTap;
  const FloatDock({super.key, required this.items, required this.index, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final bottom = MediaQuery.of(context).padding.bottom;
    final n = items.length;
    const h = 68.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(22, 0, 22, 12 + bottom),
      child: SizedBox(
        height: h,
        child: FrostBox(
          radius: 34,
          child: LayoutBuilder(builder: (context, c) {
            final w = c.maxWidth / n;
            final slot = rtl ? (n - 1 - index) : index;
            return Stack(children: [
              AnimatedPositioned(
                duration: const Duration(milliseconds: 420),
                curve: Curves.easeOutBack,
                left: slot * w + 7,
                top: 7,
                width: w - 14,
                height: h - 14,
                child: Container(
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(28), gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.white.o(0.16), Colors.white.o(0.07)]), border: Border.all(color: Colors.white.o(0.28)), boxShadow: [BoxShadow(color: C.blue.o(0.16), blurRadius: 18, spreadRadius: -3)]),
                ),
              ),
              Row(children: [
                for (var i = 0; i < n; i++)
                  Expanded(
                    child: Pressable(
                      onTap: () {
                        app.buzz();
                        onTap(i);
                      },
                      child: SizedBox(
                        height: h,
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          AnimatedScale(duration: const Duration(milliseconds: 300), curve: Curves.easeOutBack, scale: i == index ? 1.12 : 1, child: Icon(i == index ? items[i].iconActive : items[i].icon, size: 24, color: i == index ? C.cyan : Colors.white.o(0.58))),
                          const SizedBox(height: 3),
                          Text(items[i].label, style: TextStyle(fontSize: 10.5, fontWeight: i == index ? FontWeight.w800 : FontWeight.w500, color: i == index ? C.cyan : Colors.white.o(0.58)), maxLines: 1, overflow: TextOverflow.ellipsis),
                        ]),
                      ),
                    ),
                  ),
              ]),
            ]);
          }),
        ),
      ),
    );
  }
}

double dockMath(double a) => math.max(a, 0);
