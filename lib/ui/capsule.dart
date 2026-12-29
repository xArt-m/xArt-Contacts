import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../core/bridge.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';
import 'engines.dart';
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
    if (p == OpPhase.running) {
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
            final col = o.running ? C.warn : (o.phase == OpPhase.error ? C.err : C.ok);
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
              child: SizedBox(
                width: 188,
                height: 42,
                child: FrostBox(
                  radius: 21,
                  accent: col,
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(Icons.contacts_rounded, size: 17, color: C.cyan),
                    const SizedBox(width: 7),
                    Text(n < 0 ? '—' : '$n', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w900)),
                    const SizedBox(width: 6),
                    Flexible(child: Text('cap_label'.tr, style: const TextStyle(fontSize: 11, color: C.text2), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    const SizedBox(width: 8),
                    SizedBox(width: 12, height: 12, child: o.running ? CircularProgressIndicator(strokeWidth: 2, color: col) : DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: col, boxShadow: [BoxShadow(color: col.o(0.7), blurRadius: 8)]))),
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
          final col = o.running ? C.warn : (err ? C.err : C.ok);
          final frac = o.total > 0 ? (o.processed / o.total).clamp(0.0, 1.0) : 0.0;
          final title = o.running ? (isCreate ? 'creating'.tr : 'deleting'.tr) : (err ? 'op_error'.tr : (stopped ? 'op_stopped'.tr : 'op_done'.tr));
          String? engineError;
          for (final e in o.engines) {
            if (e.error.isNotEmpty) {
              engineError = 'M${e.id.toString().padLeft(2, '0')}: ${e.error}';
              break;
            }
          }
          return FrostBox(
            radius: 26,
            accent: col,
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Icon(isCreate ? Icons.person_add_alt_1_rounded : Icons.delete_sweep_rounded, color: col),
                const SizedBox(width: 10),
                Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
                Directionality(textDirection: TextDirection.ltr, child: Text('${o.processed}/${o.total}', style: TextStyle(color: col, fontWeight: FontWeight.w800))),
              ]),
              const SizedBox(height: 12),
              ClipRRect(borderRadius: BorderRadius.circular(6), child: LinearProgressIndicator(value: o.running && o.total == 0 ? null : (o.running ? frac : 1), minHeight: 6, color: col, backgroundColor: Colors.white12)),
              if (isCreate && o.engines.isNotEmpty) ...[
                const SizedBox(height: 10),
                EngineStrip(engines: o.engines),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final e in o.engines)
                      Tooltip(
                        message: 'M${e.id.toString().padLeft(2, '0')} ${e.status} • ${e.created}/${e.size} • ✕${e.failed + e.unknown}${e.error.isEmpty ? '' : ' • ${e.error}'}',
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(6),
                            color: engineColor(e.status).o(0.16),
                            border: Border.all(color: engineColor(e.status).o(0.5)),
                          ),
                          child: Text('M${e.id.toString().padLeft(2, '0')}', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: engineColor(e.status))),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(
                    'req ${o.total}  •  batches ${o.completedBatches}/${o.totalBatches}  •  created ${o.created}  •  remaining ${o.remaining}  •  failed ${o.failed + o.unknown}',
                    style: const TextStyle(color: C.text2, fontSize: 11),
                  ),
                ),
                const SizedBox(height: 3),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(
                    '${o.rate.toStringAsFixed(0)}/s instant  •  ${o.avgRate.toStringAsFixed(0)}/s avg  •  '
                    '${fmtMs(o.running ? o.elapsedMs : o.totalMs)} elapsed  •  ETA ${o.running ? fmtSec(o.etaSec) : '—'}'
                    '${o.paused ? '  •  ${'paused_label'.tr}' : ''}',
                    style: const TextStyle(color: C.text2, fontSize: 11),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(
                  isCreate ? '+${o.created}   ≡${o.skipped}   ✕${o.failed + o.unknown}   •   ${o.rate.toStringAsFixed(0)}/s' : '−${o.deleted}${o.failed > 0 ? '   ⚠${o.failed}' : ''}   •   ${o.rate.toStringAsFixed(0)}/s',
                  style: const TextStyle(color: C.text2, fontSize: 12.5),
                ),
              ),
              if (err && o.message.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(o.message == 'perm' ? 'perm_denied'.tr : o.message, style: const TextStyle(color: C.err, fontSize: 12))),
              if (engineError != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(engineError, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.err, fontSize: 11))),
              if (err && o.message.startsWith('blocked')) ...[const SizedBox(height: 10), GlassButton(label: 'open_settings'.tr, icon: Icons.settings_applications_rounded, color: C.warn, onPressed: Bridge.openAppSettings)],
              if (o.running && isCreate) ...[
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(child: GlassButton(label: o.paused ? 'resume'.tr : 'pause'.tr, icon: o.paused ? Icons.play_arrow_rounded : Icons.pause_rounded, color: C.warn, onPressed: o.paused ? app.resumeRun : app.pause)),
                  const SizedBox(width: 10),
                  Expanded(child: GlassButton(label: 'stop'.tr, icon: Icons.stop_circle_outlined, color: C.err, onPressed: app.stop)),
                ]),
              ] else if (o.running) ...[const SizedBox(height: 12), GlassButton(label: 'stop'.tr, icon: Icons.stop_circle_outlined, color: C.err, onPressed: app.stop)],
              if (done || stopped || err) Padding(padding: const EdgeInsets.only(top: 6), child: Align(alignment: AlignmentDirectional.centerEnd, child: Pressable(onTap: () => setState(() => panel = ''), child: Text('close'.tr, style: TextStyle(color: C.cyan, fontWeight: FontWeight.w700))))),
            ]),
          );
        },
      );
}
