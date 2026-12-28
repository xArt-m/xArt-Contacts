import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/bridge.dart';
import '../core/i18n.dart';
import '../core/theme.dart';
import '../ui/widgets.dart';

class PhoneHistoryPage extends StatefulWidget {
  const PhoneHistoryPage({super.key});
  @override
  State<PhoneHistoryPage> createState() => _PhoneHistoryPageState();
}

class _PhoneHistoryPageState extends State<PhoneHistoryPage> {
  static const _pageSize = 500;
  final _query = TextEditingController();
  final List<({String phone, String status, int createdAt, int? deletedAt})> _items = [];
  String _filter = 'all';
  bool _loading = true;
  bool _loadingMore = false;
  bool _exporting = false;
  int _total = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _load({required bool reset}) async {
    if (reset) {
      setState(() {
        _loading = true;
        _error = null;
        _items.clear();
      });
    } else {
      if (_loadingMore || _items.length >= _total) return;
      setState(() => _loadingMore = true);
    }
    try {
      final page = await Bridge.listPhoneHistory(offset: _items.length, limit: _pageSize, filter: _filter);
      if (!mounted) return;
      setState(() {
        _items.addAll(page.items);
        _total = page.total;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = '$e');
      }
    } finally {
      if (mounted) setState(() {
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  List<({String phone, String status, int createdAt, int? deletedAt})> get _visible {
    final q = _query.text.trim().replaceAll(RegExp(r'\D'), '');
    if (q.isEmpty) return _items;
    return _items.where((item) => item.phone.replaceAll(RegExp(r'\D'), '').contains(q)).toList();
  }

  String _formatTime(int? value) {
    if (value == null) return '—';
    final date = DateTime.fromMillisecondsSinceEpoch(value).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
  }

  Future<void> _exportLoaded() async {
    if (_total == 0 || _exporting) return;
    setState(() => _exporting = true);
    try {
      final all = List.of(_items);
      var offset = all.length;
      while (offset < _total) {
        final page = await Bridge.listPhoneHistory(offset: offset, limit: 5000, filter: _filter);
        if (page.items.isEmpty) break;
        all.addAll(page.items);
        offset += page.items.length;
      }
      final digits = _query.text.trim().replaceAll(RegExp(r'\D'), '');
      final rows = digits.isEmpty ? all : all.where((e) => e.phone.replaceAll(RegExp(r'\D'), '').contains(digits)).toList();
      if (rows.isEmpty) return;
      final csv = StringBuffer('phone,status,created_at,deleted_at\n');
      for (final row in rows) {
        csv.writeln('${row.phone},${row.status},${_formatTime(row.createdAt)},${_formatTime(row.deletedAt)}');
      }
      await Clipboard.setData(ClipboardData(text: csv.toString()));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('history_exported'.trf([rows.length]))));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _visible;
    return Scaffold(
      body: Stack(children: [
        const Positioned.fill(child: AuroraBackground()),
        SafeArea(child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 18, 8),
            child: Row(children: [
              IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.arrow_back_rounded)),
              Expanded(child: Text('number_history'.tr, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900))),
              IconButton(tooltip: 'export_report'.tr, onPressed: rows.isEmpty ? null : _exportLoaded, icon: Icon(Icons.ios_share_rounded, color: C.cyan)),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Wrap(spacing: 8, children: [
                for (final pair in const [('all', 'history_filter_all'), ('active', 'history_filter_active'), ('deleted', 'history_filter_deleted'), ('historical', 'history_filter_legacy')])
                  ChipX(label: pair.$2.tr, selected: _filter == pair.$1, onTap: _filter == pair.$1 ? null : () { _filter = pair.$1; _load(reset: true); }),
              ]),
              const SizedBox(height: 8),
              TextField(controller: _query, onChanged: (_) => setState(() {}), decoration: InputDecoration(hintText: 'search'.tr, prefixIcon: const Icon(Icons.search_rounded))),
              const SizedBox(height: 7),
              Text('${'total'.tr}: $_total${_items.length < _total ? '   •   ${'numbers_loaded'.trf([_items.length, _total])}' : ''}', style: const TextStyle(color: C.text2, fontSize: 12)),
              if (rows.isNotEmpty && _items.length < _total) Align(alignment: AlignmentDirectional.centerEnd, child: TextButton(onPressed: _loadingMore ? null : () => _load(reset: false), child: Text(_loadingMore ? '…' : 'load_more'.tr))),
            ]),
          ),
          Expanded(child: _loading
              ? Center(child: CircularProgressIndicator(color: C.cyan))
              : _error != null
                  ? Padding(padding: const EdgeInsets.all(18), child: Text(_error!, style: const TextStyle(color: C.err)))
                  : rows.isEmpty
                      ? Center(child: Text('history_empty'.tr, style: const TextStyle(color: C.text2)))
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(18, 0, 18, 28),
                          itemCount: rows.length,
                          itemBuilder: (context, index) {
                            final item = rows[index];
                            final deleted = item.status == 'deleted';
                            final color = deleted ? C.err : C.cyan;
                            return ListTile(
                              dense: true,
                              leading: Icon(deleted ? Icons.person_remove_alt_1_rounded : Icons.person_add_alt_1_rounded, color: color),
                              title: Directionality(textDirection: TextDirection.ltr, child: Text(item.phone, style: const TextStyle(fontWeight: FontWeight.w800))),
                              subtitle: Text('${item.status}  •  ${_formatTime(item.createdAt)}${item.deletedAt == null ? '' : '  →  ${_formatTime(item.deletedAt)}'}', style: TextStyle(color: color, fontSize: 11)),
                            );
                          },
                        )),
        ])),
      ]),
    );
  }
}
