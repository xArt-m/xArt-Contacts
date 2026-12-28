import 'package:flutter/material.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';
import '../ui/widgets.dart';
import 'phone_history.dart';

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key});

  String _date(String raw) {
    final value = DateTime.tryParse(raw)?.toLocal();
    if (value == null) return raw;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${value.year}/${two(value.month)}/${two(value.day)}  ${two(value.hour)}:${two(value.minute)}';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Stack(children: [
          const Positioned.fill(child: AuroraBackground()),
          SafeArea(
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 18, 8),
                child: Row(children: [
                  IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.arrow_back_rounded)),
                  Expanded(child: Text('history_title'.tr, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900))),
                  IconButton(tooltip: 'number_history'.tr, onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PhoneHistoryPage())), icon: Icon(Icons.phone_callback_rounded, color: C.cyan)),
                  ValueListenableBuilder<List<OperationRecord>>(
                    valueListenable: app.history,
                    builder: (context, items, _) => Text('${items.length}', style: TextStyle(color: C.cyan, fontWeight: FontWeight.w900, fontSize: 16)),
                  ),
                ]),
              ),
              Expanded(
                child: ValueListenableBuilder<List<OperationRecord>>(
                  valueListenable: app.history,
                  builder: (context, items, _) => items.isEmpty
                      ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.history_rounded, size: 46, color: C.cyan.o(0.7)), const SizedBox(height: 10), Text('history_empty'.tr, style: const TextStyle(color: C.text2))]))
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(18, 6, 18, 32),
                          itemCount: items.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final r = items[index];
                            final create = r.kind == 'create';
                            final color = r.status == 'error' ? C.err : (r.status == 'running' ? C.warn : (create ? C.cyan : C.purple));
                            final stateLabel = switch (r.status) {
                              'running' => 'history_running'.tr,
                              'error' => 'history_error'.tr,
                              'stopped' => 'op_stopped'.tr,
                              _ => 'op_done'.tr,
                            };
                            return Glass(
                              tint: color,
                              padding: const EdgeInsets.all(15),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                Row(children: [
                                  Container(width: 40, height: 40, decoration: BoxDecoration(color: color.o(0.14), shape: BoxShape.circle, border: Border.all(color: color.o(0.35))), child: Icon(create ? Icons.person_add_alt_1_rounded : Icons.delete_sweep_rounded, color: color, size: 20)),
                                  const SizedBox(width: 11),
                                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(create ? 'history_create'.tr : 'history_delete'.tr, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)), const SizedBox(height: 2), Text(_date(r.startedAt), style: const TextStyle(color: C.text2, fontSize: 11.5))])),
                                  Pill(stateLabel, color: color),
                                ]),
                                const SizedBox(height: 12),
                                Directionality(textDirection: TextDirection.ltr, child: Text('${r.from}${r.to.isEmpty || r.to == r.from ? '' : '  →  ${r.to}'}', style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 13))),
                                if (create && r.name.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text('${'base_name'.tr}: ${r.name}', style: const TextStyle(color: C.text2, fontSize: 12))),
                                const SizedBox(height: 10),
                                Wrap(spacing: 8, runSpacing: 6, children: [
                                  _Metric(label: 'history_requested'.tr, value: r.requested, color: C.text2),
                                  _Metric(label: create ? 'created'.tr : 'deleted'.tr, value: r.completed, color: C.ok),
                                  if (r.duplicate > 0) _Metric(label: 'metric_duplicate'.tr, value: r.duplicate, color: C.warn),
                                  if (r.skipped > 0) _Metric(label: 'skipped'.tr, value: r.skipped, color: C.warn),
                                  if (r.failed > 0) _Metric(label: 'failed'.tr, value: r.failed, color: C.err),
                                  if (r.unknown > 0) _Metric(label: 'metric_unknown'.tr, value: r.unknown, color: C.warn),
                                  if (r.pending > 0) _Metric(label: 'metric_pending'.tr, value: r.pending, color: C.warn),
                                ]),
                              ]),
                            );
                          },
                        ),
                ),
              ),
            ]),
          ),
        ]),
      );
}

class _Metric extends StatelessWidget {
  final String label;
  final int value;
  final Color color;
  const _Metric({required this.label, required this.value, required this.color});
  @override
  Widget build(BuildContext context) => Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6), decoration: BoxDecoration(color: color.o(0.1), borderRadius: BorderRadius.circular(20), border: Border.all(color: color.o(0.25))), child: Text('$label: $value', style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w700)));
}
