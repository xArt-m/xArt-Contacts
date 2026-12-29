import 'package:flutter/material.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';

/// Human time: 1234ms → "1.2s", 65000ms → "1m 05s".
String fmtMs(double ms) {
  if (ms <= 0) return '0s';
  final s = ms / 1000.0;
  if (s < 60) return '${s.toStringAsFixed(1)}s';
  final m = (s / 60).floor();
  final r = (s % 60).round();
  return '${m}m ${r.toString().padLeft(2, '0')}s';
}

String fmtSec(double s) => fmtMs(s * 1000.0);

Color engineColor(String status) => switch (status) {
      'DONE' => C.ok,
      'RUNNING' => C.cyan,
      'READY' => C.blue,
      'PAUSED' => C.warn,
      'STOPPED' => C.warn,
      'ERROR' => C.err,
      _ => C.text2,
    };

/// Live dashboard of the 20 logical engines: global counters on top,
/// one compact row per engine below. Rebuilds from [OpState] snapshots
/// (native progress events are throttled to ~8/sec, so this stays cheap).
class EngineDashboard extends StatelessWidget {
  final OpState o;
  const EngineDashboard({super.key, required this.o});

  @override
  Widget build(BuildContext context) {
    final elapsed = o.running ? o.elapsedMs : o.totalMs;
    return Glass(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.precision_manufacturing_rounded, color: C.cyan, size: 22),
          const SizedBox(width: 8),
          Expanded(child: Text('engines_title'.tr, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5))),
          if (o.paused)
            Chip(
              label: Text('paused_label'.tr, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
              backgroundColor: C.warn.o(0.15),
              side: BorderSide(color: C.warn.o(0.5)),
              visualDensity: VisualDensity.compact,
            ),
          Directionality(
            textDirection: TextDirection.ltr,
            child: Text(
              '${o.created}/${o.total}',
              style: TextStyle(color: C.cyan, fontWeight: FontWeight.w900, fontSize: 15),
            ),
          ),
        ]),
        const SizedBox(height: 4),
        Text('engines_sub'.tr, style: const TextStyle(color: C.text2, fontSize: 11.5, height: 1.5)),
        const SizedBox(height: 12),
        // Global counters.
        Wrap(spacing: 8, runSpacing: 8, children: [
          _MiniStat(label: 'created'.tr, value: '${o.created}', color: C.ok),
          _MiniStat(label: 'remaining'.tr, value: '${o.remaining}', color: C.text2),
          _MiniStat(label: 'failed'.tr, value: '${o.failed}', color: o.failed > 0 ? C.err : C.text2),
          if (o.unknown > 0)
            _MiniStat(label: 'unknown'.tr, value: '${o.unknown}', color: C.warn),
          _MiniStat(label: 'live_rate'.tr, value: '${o.rate.toStringAsFixed(0)}/s', color: C.cyan),
          _MiniStat(label: 'avg_rate'.tr, value: '${o.avgRate.toStringAsFixed(0)}/s', color: C.blue),
          _MiniStat(label: 'elapsed'.tr, value: fmtMs(elapsed), color: C.text),
          _MiniStat(label: 'eta'.tr, value: o.running ? fmtSec(o.etaSec) : '—', color: C.warn),
          if (o.verified >= 0) _MiniStat(label: 'verified'.tr, value: '${o.verified}', color: C.ok),
          if (o.writers > 0) _MiniStat(label: 'writers'.tr, value: '${o.writers}', color: C.purple),
          if (o.batchSize > 0) _MiniStat(label: 'batch_size'.tr, value: '${o.batchSize}', color: C.purple),
          _MiniStat(label: 'batches'.tr, value: '${o.completedBatches}/${o.totalBatches}', color: C.blue),
        ]),
        if (!o.running && o.totalMs > 0) ...[
          const SizedBox(height: 10),
          Directionality(
            textDirection: TextDirection.ltr,
            child: Text(
              '${'partition_time'.tr}: ${o.partitionMs.toStringAsFixed(2)}ms   '
              '${'prep_time'.tr}: ${o.prepMs.toStringAsFixed(0)}ms   '
              '${'gate_time'.tr}: ${o.gateMs.toStringAsFixed(2)}ms   '
              '${'total_time'.tr}: ${fmtMs(o.totalMs)}',
              style: const TextStyle(color: C.text2, fontSize: 11),
            ),
          ),
        ],
        const SizedBox(height: 12),
        // Per-engine rows.
        for (final e in o.engines) _EngineRow(e: e),
      ]),
    );
  }
}

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _MiniStat({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: Colors.white.o(0.05),
        border: Border.all(color: Colors.white.o(0.10)),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Directionality(
          textDirection: TextDirection.ltr,
          child: Text(value, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: color)),
        ),
        const SizedBox(height: 2),
        Text(label, style: const TextStyle(fontSize: 10, color: C.text2)),
      ]),
    );
  }
}

class _EngineRow extends StatelessWidget {
  final EngineUi e;
  const _EngineRow({required this.e});

  @override
  Widget build(BuildContext context) {
    final col = engineColor(e.status);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Container(
          width: 38,
          padding: const EdgeInsets.symmetric(vertical: 4),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), color: col.o(0.14), border: Border.all(color: col.o(0.4))),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Text('M${e.id.toString().padLeft(2, '0')}', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: col)),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Directionality(
              textDirection: TextDirection.ltr,
              child: Text(
                '${e.start + 1}–${e.end}  •  ${e.created}/${e.size}  •  ${e.rate.toStringAsFixed(0)}/s'
                '${e.failed + e.unknown > 0 ? '  •  ✕${e.failed + e.unknown}' : ''}',
                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
              ),
            ),
            if (e.error.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(e.error, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, color: C.err)),
            ],
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: e.frac, minHeight: 5, color: col, backgroundColor: Colors.white12),
            ),
          ]),
        ),
        const SizedBox(width: 8),
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(shape: BoxShape.circle, color: col, boxShadow: [BoxShadow(color: col.o(0.7), blurRadius: 6)]),
        ),
      ]),
    );
  }
}

/// 20 mini bars for the HyperIsland capsule: one bar per engine.
class EngineStrip extends StatelessWidget {
  final List<EngineUi> engines;
  const EngineStrip({super.key, required this.engines});

  @override
  Widget build(BuildContext context) {
    if (engines.isEmpty) return const SizedBox.shrink();
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Row(
        children: [
          for (final e in engines) ...[
            Expanded(
              child: Container(
                height: 16,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3),
                  color: Colors.white.o(0.08),
                ),
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: e.frac.clamp(0.0, 1.0),
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(3),
                      color: engineColor(e.status),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 2),
          ],
        ],
      ),
    );
  }
}
