import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/bridge.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';
import '../ui/widgets.dart';

/// Every number this app created that is still on the device (searchable, copyable).
class NumbersPage extends StatefulWidget {
  const NumbersPage({super.key});
  @override
  State<NumbersPage> createState() => _NumbersPageState();
}

class _NumbersPageState extends State<NumbersPage> {
  final _q = TextEditingController();
  List<({int dataId, int rawId, String number, String name})> all = const [];
  final Set<int> selectedDataIds = <int>{};
  int total = 0;
  bool loading = true;
  bool loadingMore = false;
  bool hasMore = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      if (!await Bridge.permissions()) throw 'perm';
      final r = await Bridge.listCreated();
      all = r.items;
      selectedDataIds.clear();
      total = r.total;
      hasMore = all.length < total;
      app.deviceCount.value = r.total;
    } catch (_) {
      error = 'perm_denied'.tr;
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _loadMore() async {
    if (loadingMore || loading || !hasMore) return;
    setState(() => loadingMore = true);
    try {
      final r = await Bridge.listCreated(offset: all.length);
      if (!mounted) return;
      setState(() {
        all = [...all, ...r.items];
        total = r.total;
        hasMore = all.length < total;
      });
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('perm_denied'.tr)));
    } finally {
      if (mounted) setState(() => loadingMore = false);
    }
  }

  Future<void> _deleteSelected() async {
    final ids = selectedDataIds.toList(growable: false);
    if (ids.isEmpty) return;
    final ok = await confirmDialog(context, 'confirm_delete'.tr, 'confirm_selected_rows'.trf([ids.length]), yes: 'delete'.tr, color: C.err);
    if (!ok || !mounted) return;
    app.buzz(true);
    final result = await app.runDelete(expected: ids.length, dataIds: ids);
    if (!mounted || result == null) return;
    final deletedIds = ((result.m['deletedDataIds'] as List?) ?? const []).whereType<num>().map((e) => e.toInt()).toSet();
    if (deletedIds.isNotEmpty) {
      setState(() {
        all = all.where((item) => !deletedIds.contains(item.dataId)).toList(growable: false);
        selectedDataIds.removeAll(deletedIds);
        total = (total - deletedIds.length).clamp(0, total).toInt();
        hasMore = all.length < total;
      });
    }
  }

  List<({int dataId, int rawId, String number, String name})> get _rows {
    final q = _q.text.trim().toLowerCase();
    if (q.isEmpty) return all;
    final qd = q.replaceAll(RegExp(r'\D'), '');
    return all.where((e) => e.name.toLowerCase().contains(q) || (qd.isNotEmpty && e.number.replaceAll(RegExp(r'\D'), '').contains(qd))).toList();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    return Scaffold(
      body: Stack(children: [
        const Positioned.fill(child: AuroraBackground()),
        SafeArea(
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 18, 0),
              child: Row(children: [
                IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.arrow_back_rounded)),
                Expanded(child: Text('numbers_title'.tr, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900))),
                IconButton(
                  tooltip: 'select_visible'.tr,
                  onPressed: rows.isEmpty ? null : () => setState(() {
                    final visibleIds = rows.map((e) => e.dataId).toSet();
                    if (selectedDataIds.containsAll(visibleIds)) {
                      selectedDataIds.removeAll(visibleIds);
                    } else {
                      selectedDataIds.addAll(visibleIds);
                    }
                  }),
                  icon: Icon(Icons.checklist_rounded, color: C.cyan),
                ),
                IconButton(onPressed: loading ? null : _load, icon: Icon(Icons.refresh_rounded, color: C.cyan)),
                IconButton(
                  onPressed: rows.isEmpty
                      ? null
                      : () async {
                          await Clipboard.setData(ClipboardData(text: rows.map((e) => e.number).join('\n')));
                          app.buzz(true);
                          if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('copied_visible'.tr)));
                        },
                  icon: Icon(Icons.copy_all_rounded, color: C.cyan),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 6, 18, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                TextField(controller: _q, onChanged: (_) => setState(() {}), decoration: InputDecoration(hintText: 'search'.tr, prefixIcon: const Icon(Icons.search_rounded))),
                const SizedBox(height: 8),
                Text('${'total'.tr}: $total${rows.length != all.length ? '   •   ${'shown'.tr}: ${rows.length}' : ''}${total > all.length ? '   •   ${'numbers_loaded'.trf([all.length, total])}' : ''}', style: const TextStyle(color: C.text2, fontSize: 12.5)),
                if (selectedDataIds.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  GlassButton(label: '${'delete_selected'.tr} (${selectedDataIds.length})', icon: Icons.delete_outline_rounded, color: C.err, onPressed: _deleteSelected),
                ],
              ]),
            ),
            Expanded(
              child: loading
                  ? Center(child: CircularProgressIndicator(color: C.cyan))
                  : error != null
                      ? Padding(padding: const EdgeInsets.all(18), child: Text(error!, style: const TextStyle(color: C.err)))
                      : (rows.isEmpty && !hasMore)
                          ? Center(child: Text('numbers_empty'.tr, style: const TextStyle(color: C.text2)))
                          : ListView.builder(
                              padding: const EdgeInsets.fromLTRB(18, 0, 18, 30),
                              itemCount: rows.length + (hasMore ? 1 : 0),
                              itemExtent: 58,
                              itemBuilder: (context, i) {
                                if (i == rows.length) {
                                  return Center(
                                    child: TextButton.icon(
                                      onPressed: loadingMore ? null : _loadMore,
                                      icon: loadingMore ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: C.cyan)) : Icon(Icons.expand_more_rounded, color: C.cyan),
                                      label: Text('load_more'.tr, style: TextStyle(color: C.cyan, fontWeight: FontWeight.w700)),
                                    ),
                                  );
                                }
                                final e = rows[i];
                                return Pressable(
                                  onTap: () async {
                                    await Clipboard.setData(ClipboardData(text: e.number));
                                    app.buzz();
                                  },
                                  child: Container(
                                    decoration: BoxDecoration(border: Border(bottom: BorderSide(color: Colors.white.o(0.07)))),
                                    child: Row(children: [
                                      Container(width: 38, height: 38, alignment: Alignment.center, decoration: BoxDecoration(shape: BoxShape.circle, color: C.blue.o(0.2)), child: Text('${i + 1}', style: TextStyle(fontSize: 11, color: C.cyan, fontWeight: FontWeight.w800))),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                                          Directionality(textDirection: TextDirection.ltr, child: Text(e.number, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, letterSpacing: 0.5))),
                                          Text(e.name, style: const TextStyle(color: C.text2, fontSize: 12), maxLines: 1, overflow: TextOverflow.ellipsis),
                                        ]),
                                      ),
                                      IconButton(
                                        tooltip: 'select_row'.tr,
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () => setState(() {
                                          if (!selectedDataIds.add(e.dataId)) selectedDataIds.remove(e.dataId);
                                        }),
                                        icon: Icon(selectedDataIds.contains(e.dataId) ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded, size: 20, color: selectedDataIds.contains(e.dataId) ? C.cyan : C.text2),
                                      ),
                                      const Icon(Icons.copy_rounded, size: 17, color: C.text2),
                                    ]),
                                  ),
                                );
                              },
                            ),
            ),
          ]),
        ),
      ]),
    );
  }
}
