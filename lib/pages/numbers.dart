import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/bridge.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';
import '../ui/widgets.dart';

/// Two searchable lists:
///  - On device: numbers this app created that are still in the address book.
///  - History: latest recorded status per number (created / deleted / failed / legacy),
///    including numbers already deleted — history is never erased by deletion.
class NumbersPage extends StatefulWidget {
  const NumbersPage({super.key});
  @override
  State<NumbersPage> createState() => _NumbersPageState();
}

class _NumbersPageState extends State<NumbersPage> {
  final _q = TextEditingController();
  List<({String number, String name})> all = const [];
  int total = 0;
  List<({String number, String status, int epochMs})> histAll = const [];
  int histTotal = 0, histDeleted = 0;
  bool historyMode = false;
  bool loading = true;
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
      if (historyMode) {
        final r = await Bridge.listHistory();
        histAll = r.items;
        histTotal = r.total;
        histDeleted = r.deletedCount;
      } else {
        final r = await Bridge.listCreated();
        all = r.items;
        total = r.total;
        app.deviceCount.value = r.total;
      }
    } catch (_) {
      error = 'perm_denied'.tr;
    }
    if (mounted) setState(() => loading = false);
  }

  List<({String number, String name})> get _rows {
    final q = _q.text.trim().toLowerCase();
    if (q.isEmpty) return all;
    final qd = q.replaceAll(RegExp(r'\D'), '');
    return all.where((e) => e.name.toLowerCase().contains(q) || (qd.isNotEmpty && e.number.replaceAll(RegExp(r'\D'), '').contains(qd))).toList();
  }

  List<({String number, String status, int epochMs})> get _hrows {
    final q = _q.text.trim().toLowerCase();
    if (q.isEmpty) return histAll;
    final qd = q.replaceAll(RegExp(r'\D'), '');
    return histAll.where((e) => e.status.toLowerCase().contains(q) || (qd.isNotEmpty && e.number.contains(qd))).toList();
  }

  String _fmtDate(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  (String, Color) _statusOf(String st) {
    switch (st) {
      case 'DELETED':
        return ('deleted'.tr, C.err);
      case 'FAILED':
        return ('failed'.tr, C.warn);
      case 'PREVIOUS':
        return ('previously_created'.tr, C.text2);
      default:
        return ('created'.tr, C.ok);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final hrows = _hrows;
    final curCount = historyMode ? hrows.length : rows.length;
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
                IconButton(onPressed: loading ? null : _load, icon: Icon(Icons.refresh_rounded, color: C.cyan)),
                IconButton(
                  onPressed: curCount == 0
                      ? null
                      : () async {
                          final nums = historyMode ? hrows.map((e) => e.number) : rows.map((e) => e.number);
                          await Clipboard.setData(ClipboardData(text: nums.join('\n')));
                          app.buzz(true);
                          if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('copied_all'.tr)));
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
                Row(children: [
                  ChipX(
                    label: 'on_device'.tr,
                    selected: !historyMode,
                    onTap: historyMode
                        ? () {
                            setState(() => historyMode = false);
                            _load();
                          }
                        : null,
                  ),
                  const SizedBox(width: 8),
                  ChipX(
                    label: 'history'.tr,
                    selected: historyMode,
                    onTap: !historyMode
                        ? () {
                            setState(() => historyMode = true);
                            _load();
                          }
                        : null,
                  ),
                ]),
                const SizedBox(height: 8),
                Text(
                  historyMode
                      ? '${'total'.tr}: $histTotal   •   ${'deleted'.tr}: $histDeleted${hrows.length != histAll.length ? '   •   ${'shown'.tr}: ${hrows.length}' : ''}   •   ${'history_deleted_note'.tr}'
                      : '${'total'.tr}: $total${rows.length != all.length ? '   •   ${'shown'.tr}: ${rows.length}' : ''}${total > all.length ? '   •   ${'list_capped'.trf([all.length])}' : ''}',
                  style: const TextStyle(color: C.text2, fontSize: 12.5),
                ),
              ]),
            ),
            Expanded(
              child: loading
                  ? Center(child: CircularProgressIndicator(color: C.cyan))
                  : error != null
                      ? Padding(padding: const EdgeInsets.all(18), child: Text(error!, style: const TextStyle(color: C.err)))
                      : curCount == 0
                          ? Center(child: Text('numbers_empty'.tr, style: const TextStyle(color: C.text2)))
                          : ListView.builder(
                              padding: const EdgeInsets.fromLTRB(18, 0, 18, 30),
                              itemCount: curCount,
                              itemExtent: 58,
                              itemBuilder: (context, i) {
                                if (historyMode) {
                                  final e = hrows[i];
                                  final (label, col) = _statusOf(e.status);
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
                                            Text(_fmtDate(e.epochMs), style: const TextStyle(color: C.text2, fontSize: 12), maxLines: 1, overflow: TextOverflow.ellipsis),
                                          ]),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), color: col.o(0.14), border: Border.all(color: col.o(0.45))),
                                          child: Text(label, style: TextStyle(color: col, fontSize: 11, fontWeight: FontWeight.w700)),
                                        ),
                                      ]),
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
