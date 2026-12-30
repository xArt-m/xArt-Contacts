import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../core/bridge.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';
import 'widgets.dart';

/// A single, expandable Liquid Glass island for contact count and operation status.
class OpCapsule extends StatefulWidget {
  const OpCapsule({super.key});
  @override
  State<OpCapsule> createState() => _OpCapsuleState();
}

class _OpCapsuleState extends State<OpCapsule> {
  bool expanded = false;
  bool _showOperationDetails = false;
  Timer? _collapseTimer;
  OpPhase _last = OpPhase.idle;

  @override
  void initState() {
    super.initState();
    app.op.addListener(_onOp);
  }

  @override
  void dispose() {
    app.op.removeListener(_onOp);
    _collapseTimer?.cancel();
    super.dispose();
  }

  void _onOp() {
    final next = app.op.value.phase;
    if (next == _last) return;
    _last = next;
    _collapseTimer?.cancel();
    if (next == OpPhase.running) {
      setState(() {
        expanded = true;
        _showOperationDetails = true;
      });
    } else if (next != OpPhase.idle) {
      // Keep the completed result visible briefly, then return to the compact island.
      setState(() {
        expanded = true;
        _showOperationDetails = true;
      });
      _collapseTimer = Timer(const Duration(seconds: 4), () {
        if (mounted && !app.op.value.running) {
          setState(() {
            expanded = false;
            _showOperationDetails = false;
          });
        }
      });
    }
  }

  void _toggle() {
    app.buzz();
    _collapseTimer?.cancel();
    final opening = !expanded;
    setState(() {
      expanded = opening;
      _showOperationDetails = opening && app.op.value.running;
    });
    if (opening && !app.op.value.running) app.refreshCount();
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    final maxWidth = screenWidth > 28 ? screenWidth - 28 : 0.0;
    return TapRegion(
      onTapOutside: (_) {
        if (expanded) {
          setState(() {
            expanded = false;
            _showOperationDetails = false;
          });
        }
      },
      child: ValueListenableBuilder<OpState>(
        valueListenable: app.op,
        builder: (context, operation, _) => ValueListenableBuilder<int>(
          valueListenable: app.deviceCount,
          builder: (context, count, _) {
            final statusColor = operation.running ? C.warn : (operation.phase == OpPhase.error ? C.err : C.ok);
            final operationCount = operation.kind == OpKind.create ? operation.created : operation.deleted;
            final compactCount = operation.running ? '$operationCount/${operation.total}' : (count < 0 ? '—' : '$count');
            final width = math.min(maxWidth, expanded ? 380.0 : 224.0).toDouble();
            return AnimatedContainer(
              duration: const Duration(milliseconds: 360),
              curve: Curves.easeOutCubic,
              width: width,
              child: FrostBox(
                radius: expanded ? 28 : 24,
                accent: statusColor,
                padding: EdgeInsets.symmetric(horizontal: expanded ? 16 : 13, vertical: expanded ? 14 : 9),
                child: AnimatedSize(
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Pressable(
                      onTap: _toggle,
                      child: Row(children: [
                        Icon(Icons.contacts_rounded, size: 18, color: C.cyan),
                        const SizedBox(width: 8),
                        Directionality(textDirection: TextDirection.ltr, child: ExactCount(compactCount, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w900, fontFeatures: [FontFeature.tabularFigures()]))),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            operation.running
                                ? '${operation.paused ? 'paused_status'.tr : (operation.kind == OpKind.create ? 'creating'.tr : 'deleting'.tr)} · ${operation.currentRate.toStringAsFixed(1)}/s'
                                : 'cap_label'.tr,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5, color: C.text2, fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 7),
                        if (operation.running)
                          SizedBox(width: 13, height: 13, child: CircularProgressIndicator(strokeWidth: 2, color: statusColor))
                        else
                          DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: statusColor, boxShadow: [BoxShadow(color: statusColor.o(0.65), blurRadius: 8)]), child: const SizedBox(width: 9, height: 9)),
                        const SizedBox(width: 6),
                        Icon(expanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded, size: 18, color: C.text2),
                      ]),
                    ),
                    if (expanded) ...[
                      const SizedBox(height: 12),
                      Container(height: 1, color: Colors.white.o(0.12)),
                      const SizedBox(height: 12),
                      if (_showOperationDetails && operation.kind != OpKind.none)
                        _operationDetails(operation, statusColor)
                      else
                        _countDetails(count),
                    ],
                  ]),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _countDetails(int count) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text('on_device'.tr, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800))),
          ExactCount(count < 0 ? '—' : '$count', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: C.cyan, fontFeatures: const [FontFeature.tabularFigures()])),
        ]),
        const SizedBox(height: 4),
        Text('on_device_sub'.tr, style: const TextStyle(color: C.text2, fontSize: 11.5, height: 1.4)),
        const SizedBox(height: 10),
        GlassButton(label: 'refresh'.tr, icon: Icons.refresh_rounded, onPressed: app.refreshCount),
      ]);

  String _outcomeLabel(String outcome) => switch (outcome) {
        'created' => 'outcome_created'.tr,
        'deleted' => 'outcome_deleted'.tr,
        'failed' => 'outcome_failed'.tr,
        'unknown' => 'outcome_unknown'.tr,
        'duplicate' => 'outcome_duplicate'.tr,
        'pending' => 'outcome_pending'.tr,
        _ => outcome,
      };

  Color _outcomeColor(String outcome) => switch (outcome) {
        'created' || 'deleted' => C.ok,
        'failed' => C.err,
        _ => C.warn,
      };

  Widget _operationDetails(OpState operation, Color color) {
    final isCreate = operation.kind == OpKind.create;
    final fraction = operation.total > 0 ? (operation.processed / operation.total).clamp(0.0, 1.0) : 0.0;
    final title = operation.running
        ? (isCreate ? 'creating'.tr : 'deleting'.tr)
        : operation.phase == OpPhase.error
            ? 'op_error'.tr
            : operation.phase == OpPhase.stopped
                ? 'op_stopped'.tr
                : 'op_done'.tr;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Icon(isCreate ? Icons.person_add_alt_1_rounded : Icons.delete_sweep_rounded, size: 18, color: color),
        const SizedBox(width: 8),
        Expanded(child: Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800))),
        Directionality(textDirection: TextDirection.ltr, child: Text('${operation.processed}/${operation.total}', style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 12))),
      ]),
      const SizedBox(height: 9),
      ClipRRect(borderRadius: BorderRadius.circular(6), child: LinearProgressIndicator(value: operation.running && operation.total == 0 ? null : (operation.running ? fraction : 1), minHeight: 5, color: color, backgroundColor: Colors.white12)),
      const SizedBox(height: 9),
      Wrap(spacing: 12, runSpacing: 6, children: [
        _metric('metric_total'.tr, '${operation.total}'),
        _metric(isCreate ? 'created'.tr : 'deleted'.tr, '${isCreate ? operation.created : operation.deleted}', C.ok),
        if (isCreate) _metric('metric_duplicate'.tr, '${operation.duplicate}', C.warn),
        if (isCreate) _metric('skipped'.tr, '${operation.skipped}', C.warn),
        _metric('failed'.tr, '${operation.failed}', C.err),
        if (operation.unknown > 0) _metric('metric_unknown'.tr, '${operation.unknown}', C.warn),
        _metric('metric_pending'.tr, '${operation.pending}'),
        _metric('metric_remaining'.tr, '${operation.remaining}'),
        _metric('metric_progress'.tr, '${(fraction * 100).toStringAsFixed(1)}%'),
        _metric('metric_elapsed'.tr, _elapsed(operation.elapsedMs)),
        _metric('metric_speed'.tr, '${operation.currentRate.toStringAsFixed(1)}/s'),
        _metric('metric_avg_speed'.tr, '${operation.rate.toStringAsFixed(1)}/s'),
      ]),
      if (operation.lastOutcome.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 7),
          child: Directionality(
            textDirection: L10n.rtl ? TextDirection.rtl : TextDirection.ltr,
            child: Text(
              '${'last_item'.tr}: ${operation.lastItem} · ${_outcomeLabel(operation.lastOutcome)}${operation.lastItemError.isNotEmpty ? ' — ${'item_error'.tr}: ${operation.lastItemError}' : ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: operation.lastItemError.isNotEmpty ? C.err : _outcomeColor(operation.lastOutcome), fontSize: 10.5, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      if (operation.phase == OpPhase.error && operation.message.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 6), child: Text(operation.message == 'perm' ? 'perm_denied'.tr : operation.message, style: const TextStyle(color: C.err, fontSize: 11.5))),
      if (operation.phase == OpPhase.error && operation.message.startsWith('blocked')) ...[
        const SizedBox(height: 8),
        GlassButton(label: 'open_settings'.tr, icon: Icons.settings_applications_rounded, color: C.warn, onPressed: Bridge.openAppSettings),
      ],
      if (operation.running) ...[
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: GlassButton(label: operation.paused ? 'resume'.tr : 'pause'.tr, icon: operation.paused ? Icons.play_arrow_rounded : Icons.pause_rounded, color: C.warn, onPressed: app.togglePause)),
          const SizedBox(width: 8),
          Expanded(child: GlassButton(label: 'stop'.tr, icon: Icons.stop_circle_outlined, color: C.err, onPressed: app.stop)),
        ]),
      ],
    ]);
  }

  String _elapsed(int milliseconds) {
    final seconds = milliseconds ~/ 1000;
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final remainder = seconds % 60;
    String two(int value) => value.toString().padLeft(2, '0');
    return hours > 0 ? '$hours:${two(minutes)}:${two(remainder)}' : '${two(minutes)}:${two(remainder)}';
  }

  Widget _metric(String label, String value, [Color color = C.text2]) => Directionality(
        textDirection: TextDirection.ltr,
        child: Text('$label: $value', style: TextStyle(color: color, fontSize: 10.5, fontWeight: FontWeight.w700)),
      );
}
