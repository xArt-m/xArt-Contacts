import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/bridge.dart';
import '../core/gen.dart';
import '../core/i18n.dart';
import '../core/state.dart';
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

/// Animates from the PREVIOUSLY DISPLAYED value to the new one — never from 0.
/// (The old version restarted at 0 on every change, which faked/lagged counters.)
/// Live operation counters do not use this at all: they render the exact native
/// value instantly, one event at a time.
class CountUp extends StatefulWidget {
  final int value;
  final TextStyle? style;
  const CountUp(this.value, {super.key, this.style});
  @override
  State<CountUp> createState() => _CountUpState();
}

class _CountUpState extends State<CountUp> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 350));
  late double _from = widget.value.toDouble();
  late double _shown = widget.value.toDouble();

  @override
  void didUpdateWidget(CountUp old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) {
      _from = _shown;
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final t = Curves.easeOutCubic.transform(_c.value);
          _shown = _from + (widget.value.toDouble() - _from) * t;
          return Text('${_shown.round()}', style: widget.style);
        },
      );
}

/// mm:ss (with tenths under a minute) elapsed label. Ticks only while running,
/// 5x/s, and never drives any counter — counters come from native events only.
String fmtElapsed(int ms) {
  final totalSec = ms ~/ 1000;
  final m = totalSec ~/ 60;
  final s = totalSec % 60;
  if (m == 0) {
    final tenth = (ms % 1000) ~/ 100;
    return '$s.${tenth}s';
  }
  return '$m:${s.toString().padLeft(2, '0')}';
}

class _ElapsedText extends StatefulWidget {
  final OpState op;
  const _ElapsedText(this.op);
  @override
  State<_ElapsedText> createState() => _ElapsedTextState();
}

class _ElapsedTextState extends State<_ElapsedText> {
  Timer? _t;
  int _nowMs = 0;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(_ElapsedText old) {
    super.didUpdateWidget(old);
    if (old.op.startedAtMs != widget.op.startedAtMs || old.op.running != widget.op.running) _sync();
  }

  void _sync() {
    _t?.cancel();
    _t = null;
    if (widget.op.running && widget.op.startedAtMs > 0) {
      _nowMs = DateTime.now().millisecondsSinceEpoch;
      _t = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (mounted) setState(() => _nowMs = DateTime.now().millisecondsSinceEpoch);
      });
    }
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.op;
    final ms = o.running && o.startedAtMs > 0 ? (_nowMs - o.startedAtMs).clamp(0, 1 << 62) : o.elapsedMs;
    return Text(fmtElapsed(ms), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800));
  }
}

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _MiniStat({required this.label, required this.value, required this.color});
  @override
  Widget build(BuildContext context) => Expanded(
        child: Column(children: [
          Text(value, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: color), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(fontSize: 10.5, color: C.text2), maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
      );
}

/// Live operation panel: every number is the exact value from the latest native
/// per-contact event — rendered instantly, no counting animation, no lag.
/// Shows nothing (zero height) when no operation of [kind] is active/finished.
class LiveOpPanel extends StatelessWidget {
  final OpState op;
  final OpKind kind;
  final VoidCallback? onStop;
  final VoidCallback? onPauseToggle;
  final VoidCallback? onRetry;
  const LiveOpPanel({super.key, required this.op, required this.kind, this.onStop, this.onPauseToggle, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final o = op;
    if (o.kind != kind || o.phase == OpPhase.idle) return const SizedBox.shrink(key: ValueKey('live-none'));
    final isCreate = o.kind == OpKind.create;
    final col = o.running ? C.warn : (o.phase == OpPhase.error ? C.err : C.ok);
    final title = o.paused ? 'paused'.tr : (o.running ? (isCreate ? 'creating'.tr : 'deleting'.tr) : (o.phase == OpPhase.error ? 'op_error'.tr : (o.phase == OpPhase.stopped ? 'op_stopped'.tr : 'op_done'.tr)));
    return Glass(
      key: const ValueKey('live-panel'),
      tint: col,
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(isCreate ? Icons.person_add_alt_1_rounded : Icons.delete_sweep_rounded, color: col, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5))),
          Directionality(textDirection: TextDirection.ltr, child: Text('${o.processed}/${o.total}', style: TextStyle(color: col, fontWeight: FontWeight.w900, fontSize: 15))),
        ]),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(value: o.progress, minHeight: 7, color: col, backgroundColor: Colors.white12),
        ),
        const SizedBox(height: 14),
        Row(children: [
          _MiniStat(label: 'total'.tr, value: '${o.total}', color: C.text),
          _MiniStat(label: isCreate ? 'created'.tr : 'deleted'.tr, value: '${isCreate ? o.created : o.deleted}', color: C.ok),
          if (isCreate) _MiniStat(label: 'duplicate'.tr, value: '${o.skipped}', color: C.warn),
          _MiniStat(label: 'failed'.tr, value: '${o.failed}', color: C.err),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          _MiniStat(label: 'pending'.tr, value: '${o.pending}', color: C.cyan),
          _MiniStat(label: 'remaining'.tr, value: '${o.remaining}', color: C.cyan),
          _MiniStat(label: 'progress'.tr, value: '${(o.progress * 100).round()}%', color: col),
          Expanded(
            child: Column(children: [
              _ElapsedText(o),
              const SizedBox(height: 2),
              Text('elapsed'.tr, style: const TextStyle(fontSize: 10.5, color: C.text2), maxLines: 1, overflow: TextOverflow.ellipsis),
            ]),
          ),
        ]),
        const SizedBox(height: 12),
        Directionality(
          textDirection: TextDirection.ltr,
          child: Row(children: [
            Expanded(
              child: Text(
                '${'current_speed'.tr}: ${o.instantRate.toStringAsFixed(0)}/s',
                style: const TextStyle(color: C.text2, fontSize: 12),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Expanded(
              child: Text(
                '${'avg_speed'.tr}: ${o.rate.toStringAsFixed(0)}/s',
                style: const TextStyle(color: C.text2, fontSize: 12),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
              ),
            ),
          ]),
        ),
        if (o.running && (onStop != null || onPauseToggle != null)) ...[
          const SizedBox(height: 12),
          Row(children: [
            if (onPauseToggle != null)
              Expanded(
                child: GlassButton(
                  label: o.paused ? 'resume'.tr : 'pause'.tr,
                  icon: o.paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                  color: C.cyan,
                  onPressed: onPauseToggle,
                ),
              ),
            if (onStop != null && onPauseToggle != null) const SizedBox(width: 10),
            if (onStop != null)
              Expanded(child: GlassButton(label: 'stop'.tr, icon: Icons.stop_circle_outlined, color: C.err, onPressed: onStop)),
          ]),
        ],
        if (!o.running && isCreate && o.failed > 0 && o.failedIndexes.isNotEmpty && onRetry != null) ...[
          const SizedBox(height: 12),
          GlassButton(label: '${'retry_failed'.tr} (${o.failed})', icon: Icons.replay_rounded, color: C.warn, onPressed: onRetry),
        ],
        if (!o.running && o.message.isNotEmpty && o.phase == OpPhase.error)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(o.message == 'perm' ? 'perm_denied'.tr : o.message, style: const TextStyle(color: C.err, fontSize: 12))),
      ]),
    );
  }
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


void _saveBenchSummary(OpResult r) {
  SharedPreferences.getInstance().then((p) async {
    await p.setString('bench_summary',
        '${r.d('createRate').toStringAsFixed(1)}/s verified · ${r.i('verifiedCreated')}/${r.i('requested')} · ${r.m['device'] ?? ''}');
    await p.setInt('bench_when', DateTime.now().millisecondsSinceEpoch);
  }).catchError((_) {});
}

  String _fmtBenchReport(OpResult r) {
    String secs(String k) => '${(r.d(k)).toStringAsFixed(1)}/s';
    final lines = <String>[
      '${r.m['device'] ?? ''}',
      'verifiedCreated: ${r.i('verifiedCreated')} / ${r.i('requested')}',
      'reportedCreated: ${r.i('createReported')}  duplicates: ${r.i('duplicates')}  failed: ${r.i('failed')}',
      'prepMs: ${r.i('prepMs')}  insertMs: ${r.i('insertMs')}  verifyMs: ${r.i('verifyMs')}',
      'createRate(verified): ${secs('createRate')}',
      'insertRate(verified): ${secs('insertRate')}',
      'deletedVerified: ${r.i('deletedVerified')}  remaining: ${r.i('remainingAfterDelete')}',
      'deleteMs: ${r.i('deleteElapsedMs')}  deleteRate: ${secs('deleteRate')}',
      'totalMs: ${r.i('totalElapsedMs')}  cpuMs: ${r.i('cpuMs')}  ramDeltaKB: ${r.i('ramDeltaKb')}',
      'batchSize: ${r.i('batchSize')}  bestBatchSize: ${r.i('bestBatchSize')}  batches: ${r.i('batches')}  maxBatchMs: ${r.i('maxBatchMs')}',
      'providerErrors: ${r.i('providerErrors')}  stopped: ${r.stopped}',
    ];
    return lines.join('\n');
  }

  /// Real on-device benchmark dialog (create -> verify -> delete -> verify).
Future<void> showBenchmarkDialog(BuildContext context, {String initialPhone = ''}) async {
    final phoneCtrl = TextEditingController(text: initialPhone);
    final countCtrl = TextEditingController(text: '1000');
    var running = false;
    var report = '';
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSt) => Directionality(
          textDirection: L10n.rtl ? TextDirection.rtl : TextDirection.ltr,
          child: AlertDialog(
            backgroundColor: const Color(0xF0101A2E),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: C.cyan.o(0.5))),
            title: Text('benchmark'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('bench_note'.tr, style: const TextStyle(color: C.text2, fontSize: 12.5, height: 1.5)),
                  const SizedBox(height: 10),
                  XField(label: 'start_phone'.tr, controller: phoneCtrl, type: TextInputType.number, hint: '09120000000', enabled: !running, icon: Icons.phone_iphone_rounded),
                  const SizedBox(height: 10),
                  XField(label: 'count'.tr, controller: countCtrl, type: TextInputType.number, enabled: !running, icon: Icons.numbers_rounded),
                  const SizedBox(height: 12),
                  if (running)
                    Row(children: [
                      SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4, color: C.cyan)),
                      const SizedBox(width: 12),
                      Expanded(child: TextButton(onPressed: () => Bridge.stop(), child: Text('stop'.tr, style: TextStyle(color: C.err, fontWeight: FontWeight.w800)))),
                    ])
                  else if (report.isNotEmpty)
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: SelectableText(report, style: const TextStyle(fontSize: 12, height: 1.6, fontFamily: 'monospace')),
                    ),
                ]),
              ),
            ),
            actions: [
              TextButton(onPressed: running ? null : () => Navigator.pop(ctx), child: Text('close'.tr)),
              TextButton(
                onPressed: running
                    ? null
                    : () async {
                        final ph = phoneCtrl.text.trim();
                        final n = int.tryParse(countCtrl.text.trim()) ?? 0;
                        if (!validPhone(ph) || n < 1 || !rangeFits(ph, n)) {
                          setSt(() => report = 'err_phone'.tr);
                          return;
                        }
                        setSt(() {
                          running = true;
                          report = '';
                        });
                        try {
                          if (!await Bridge.permissions()) throw 'perm';
                          final r = await Bridge.benchmark(ph, n, skipNameRow: app.ultraFast);
                          _saveBenchSummary(r);
                          if (ctx.mounted) setSt(() => report = _fmtBenchReport(r));
                        } catch (e) {
                          if (ctx.mounted) setSt(() => report = '$e');
                        }
                        if (ctx.mounted) setSt(() => running = false);
                      },
                child: Text('bench_run'.tr, style: TextStyle(color: C.cyan, fontWeight: FontWeight.w800)),
              ),
            ],
          ),
        ),
      ),
    );
    phoneCtrl.dispose();
    countCtrl.dispose();
  }

