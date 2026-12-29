import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../core/bridge.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';
import 'widgets.dart';

/// One glass capsule: device contact count + live status. Opens a panel automatically while an operation runs.
class OpCapsule extends StatefulWidget {
  const OpCapsule({super.key});
  @override
  State<OpCapsule> createState() => _OpCapsuleState();
}

class _OpCapsuleState extends State<OpCapsule> {
  String panel = ''; // '' | info | op
  Timer? _t;
  OpPhase _last = OpPhase.idle;

  @override
  void initState() {
    super.initState();
    app.op.addListener(_onOp);
  }

  @override
  void dispose() {
    app.op.removeListener(_onOp);
    _t?.cancel();
    super.dispose();
  }

  void _onOp() {
    final p = app.op.value.phase;
    if (p == _last) return;
    _last = p;
    _t?.cancel();
    if (p == OpPhase.running || p == OpPhase.paused) {
      setState(() => panel = 'op');
    } else if (p != OpPhase.idle) {
      setState(() => panel = 'op');
      _t = Timer(const Duration(milliseconds: 4200), () {
        if (mounted && !app.op.value.running) setState(() => panel = '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final sw = MediaQuery.of(context).size.width;
    return TapRegion(
      onTapOutside: (_) {
        if (panel == 'info') setState(() => panel = '');
      },
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        _capsule(),
        const SizedBox(height: 8),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 320),
          reverseDuration: const Duration(milliseconds: 180),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeIn,
          transitionBuilder: (child, a) => FadeTransition(opacity: a, child: ScaleTransition(scale: Tween<double>(begin: 0.92, end: 1).animate(a), alignment: Alignment.topCenter, child: child)),
          child: panel.isEmpty ? const SizedBox.shrink(key: ValueKey('none')) : SizedBox(key: ValueKey(panel), width: math.min(sw - 28, 420), child: panel == 'op' ? _opPanel() : _infoPanel()),
        ),
      ]),
    );
  }

  Widget _capsule() => ValueListenableBuilder<OpState>(
        valueListenable: app.op,
        builder: (context, o, _) => ValueListenableBuilder<int>(
          valueListenable: app.deviceCount,
          builder: (context, n, _) {
            final col = o.paused ? C.warn : (o.running ? C.warn : (o.phase == OpPhase.error ? C.err : C.ok));
            final live = o.running;
            final liveTitle = o.paused ? 'paused'.tr : (o.kind == OpKind.create ? 'creating'.tr : 'deleting'.tr);
            return Pressable(
              onTap: () {
                app.buzz();
                if (panel == 'info') {
                  setState(() => panel = '');
                } else if (!app.op.value.running) {
                  app.refreshCount();
                  setState(() => panel = 'info');
                } else {
                  setState(() => panel = 'op');
                }
              },
              // HyperIsland collapsed state: morphs wider while live and swaps the
              // device count for the live processed/total counter.
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 420),
                curve: Curves.easeInOutCubic,
                width: live ? 236 : 188,
                height: 42,
                child: FrostBox(
                  radius: 21,
                  accent: col,
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(live ? (o.kind == OpKind.create ? Icons.person_add_alt_1_rounded : Icons.delete_sweep_rounded) : Icons.contacts_rounded, size: 17, color: C.cyan),
                    const SizedBox(width: 7),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(live ? '${o.processed}/${o.total}' : (n < 0 ? '—' : '$n'), style: TextStyle(fontSize: live ? 12.5 : 13.5, fontWeight: FontWeight.w900, color: live ? col : C.text)),
                    ),
                    const SizedBox(width: 6),
                    Flexible(child: Text(live ? liveTitle : 'cap_label'.tr, style: const TextStyle(fontSize: 11, color: C.text2), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    const SizedBox(width: 8),
                    if (o.paused)
                      Icon(Icons.pause_circle_filled_rounded, size: 16, color: C.warn)
                    else
                      SizedBox(
                        width: 12,
                        height: 12,
                        child: o.running
                            ? CircularProgressIndicator(strokeWidth: 2, color: col)
                            : DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: col, boxShadow: [BoxShadow(color: col.o(0.7), blurRadius: 8)])),
                      ),
                  ]),
                ),
              ),
            );
          },
        ),
      );

  Widget _infoPanel() => FrostBox(
        radius: 26,
        padding: const EdgeInsets.all(16),
        child: ValueListenableBuilder<int>(
          valueListenable: app.deviceCount,
          builder: (context, n, _) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(Icons.contacts_rounded, color: C.cyan),
              const SizedBox(width: 10),
              Expanded(child: Text('on_device'.tr, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
              CountUp(n < 0 ? 0 : n, style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900, color: C.cyan)),
            ]),
            const SizedBox(height: 6),
            Text('on_device_sub'.tr, style: const TextStyle(color: C.text2, fontSize: 12, height: 1.5)),
            const SizedBox(height: 12),
            GlassButton(label: 'refresh'.tr, icon: Icons.refresh_rounded, onPressed: app.refreshCount),
          ]),
        ),
      );

  Widget _opPanel() => ValueListenableBuilder<OpState>(
        valueListenable: app.op,
        builder: (context, o, _) {
          final isCreate = o.kind == OpKind.create;
          final done = o.phase == OpPhase.done, stopped = o.phase == OpPhase.stopped, err = o.phase == OpPhase.error;
          final col = o.paused ? C.warn : (o.running ? C.warn : (err ? C.err : C.ok));
          final frac = o.total > 0 ? (o.processed / o.total).clamp(0.0, 1.0) : 0.0;
          final title = o.paused ? 'paused'.tr : (o.running ? (isCreate ? 'creating'.tr : 'deleting'.tr) : (err ? 'op_error'.tr : (stopped ? 'op_stopped'.tr : 'op_done'.tr)));
          final doneValue = isCreate ? o.created : o.deleted;
          return FrostBox(
            radius: 26,
            accent: col,
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(11), color: col.o(0.16), border: Border.all(color: col.o(0.4))),
                  child: Icon(isCreate ? Icons.person_add_alt_1_rounded : Icons.delete_sweep_rounded, color: col, size: 18),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text('${o.instantRate.toStringAsFixed(0)}/s ⇄ ${o.rate.toStringAsFixed(0)}/s · ${fmtElapsed(o.elapsedMs)}',
                          style: const TextStyle(color: C.text2, fontSize: 11.5)),
                    ),
                  ]),
                ),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text.rich(TextSpan(children: [
                    TextSpan(text: '${o.processed}', style: TextStyle(color: col, fontWeight: FontWeight.w900, fontSize: 20)),
                    TextSpan(text: '/${o.total}', style: const TextStyle(color: C.text2, fontWeight: FontWeight.w700, fontSize: 12)),
                  ])),
                ),
              ]),
              const SizedBox(height: 12),
              ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(value: o.running && o.total == 0 ? null : (o.running ? frac : 1), minHeight: 8, color: col, backgroundColor: Colors.white12)),
              const SizedBox(height: 10),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(
                  isCreate
                      ? '+$doneValue   ≡${o.skipped}   ✕${o.failed}   •   ${(frac * 100).round()}%'
                      : '−$doneValue${o.failed > 0 ? '   ⚠${o.failed}' : ''}   •   ${(frac * 100).round()}%',
                  style: const TextStyle(color: C.text2, fontSize: 12.5),
                ),
              ),
              if (o.message == 'recovered_op')
                Padding(padding: const EdgeInsets.only(top: 6), child: Text('recovered_op'.tr, style: TextStyle(color: C.warn, fontSize: 12))),
              if (err && o.message.isNotEmpty && o.message != 'recovered_op')
                Padding(padding: const EdgeInsets.only(top: 6), child: Text(o.message == 'perm' ? 'perm_denied'.tr : o.message, style: const TextStyle(color: C.err, fontSize: 12))),
              if (err && o.message.startsWith('blocked')) ...[const SizedBox(height: 10), GlassButton(label: 'open_settings'.tr, icon: Icons.settings_applications_rounded, color: C.warn, onPressed: Bridge.openAppSettings)],
              if (o.running) ...[
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(child: GlassButton(label: o.paused ? 'resume'.tr : 'pause'.tr, icon: o.paused ? Icons.play_arrow_rounded : Icons.pause_rounded, color: C.cyan, onPressed: app.togglePause)),
                  const SizedBox(width: 10),
                  Expanded(child: GlassButton(label: 'stop'.tr, icon: Icons.stop_circle_outlined, color: C.err, onPressed: app.stop)),
                ]),
              ],
              if (done || stopped || err) Padding(padding: const EdgeInsets.only(top: 6), child: Align(alignment: AlignmentDirectional.centerEnd, child: Pressable(onTap: () => setState(() => panel = ''), child: Text('close'.tr, style: TextStyle(color: C.cyan, fontWeight: FontWeight.w700))))),
            ]),
          );
        },
      );
}
