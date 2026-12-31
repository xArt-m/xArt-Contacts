import 'package:flutter/material.dart';
import '../core/bridge.dart';
import '../core/gen.dart';
import '../core/import_contacts.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';
import '../ui/widgets.dart';

class CreatePage extends StatefulWidget {
  const CreatePage({super.key});
  @override
  State<CreatePage> createState() => _CreatePageState();
}

class _CreatePageState extends State<CreatePage> {
  late final TextEditingController _phone = TextEditingController(text: app.lastPhone);
  late final TextEditingController _name = TextEditingController(text: app.lastName);
  late final TextEditingController _count = TextEditingController(text: app.lastCount.isEmpty ? '$kDefaultCount' : app.lastCount);
  String? error;
  List<ImportedContact> _importedContacts = const [];

  @override
  void dispose() {
    _phone.dispose();
    _name.dispose();
    _count.dispose();
    super.dispose();
  }

  int get _n => int.tryParse(_count.text.trim()) ?? 0;

  String? _validate() {
    final p = _phone.text.trim();
    if (!validPhone(p)) return 'err_phone'.tr;
    final n = _n;
    if (n < 1 || n > kMaxPerRun) return 'err_count'.trf([kMaxPerRun]);
    if (!rangeFits(p, n)) return 'err_range'.tr;
    if (_name.text.trim().length > 60) return 'err_name'.tr;
    return null;
  }

  Future<void> _useImported(String content) async {
    final contacts = parseContactImport(content);
    if (contacts.isEmpty) {
      if (mounted) setState(() => error = 'import_empty'.tr);
      return;
    }
    if (contacts.length > kMaxPerRun) {
      if (mounted) setState(() => error = 'err_count'.trf([kMaxPerRun]));
      return;
    }
    setState(() {
      error = null;
      _importedContacts = contacts;
      _phone.text = contacts.first.phone;
      _name.text = contacts.first.name;
      _count.text = '${contacts.length}';
    });
  }

  Future<void> _pasteImport() async {
    final controller = TextEditingController();
    final content = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xF0101A2E),
        title: Text('paste_import'.tr),
        content: SizedBox(width: 420, child: TextField(controller: controller, autofocus: true, minLines: 7, maxLines: 12, keyboardType: TextInputType.multiline, decoration: InputDecoration(hintText: 'import_hint'.tr))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text('cancel'.tr)),
          TextButton(onPressed: () => Navigator.pop(ctx, controller.text), child: Text('import_action'.tr)),
        ],
      ),
    );
    controller.dispose();
    if (content != null) await _useImported(content);
  }

  Future<void> _pickImport() async {
    try {
      final file = await Bridge.pickContactFile();
      if (file != null) await _useImported(file.content);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  Future<void> _startImported() async {
    if (_importedContacts.isEmpty) return;
    FocusScope.of(context).unfocus();
    final contacts = List<ImportedContact>.unmodifiable(_importedContacts);
    await app.remember(contacts.first.phone, contacts.first.name, '${contacts.length}');
    app.buzz(true);
    app.runCreate(
      contacts.first.phone,
      'imported',
      contacts.length,
      contacts: contacts.map((e) => e.toMap()).toList(growable: false),
    );
  }

  Future<void> _start() async {
    if (_importedContacts.isNotEmpty) {
      await _startImported();
      return;
    }
    final validationError = _validate();
    setState(() => error = validationError);
    if (validationError != null) return;
    FocusScope.of(context).unfocus();
    final phone = _phone.text.trim();
    final name = _name.text.trim();
    final count = _n;
    await app.remember(phone, name, _count.text.trim());
    app.buzz(true);
    app.runCreate(phone, name, count);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<OpState>(
      valueListenable: app.op,
      builder: (context, o, _) {
        final busy = o.running;
        final n = _n;
        final p = _phone.text.trim();
        final show = _importedContacts.isEmpty && validPhone(p) && n >= 1 && n <= kMaxPerRun && rangeFits(p, n);
        final last = o.kind == OpKind.create && !o.running && o.phase != OpPhase.idle;
        return PageScaffold(
          title: 'nav_create'.tr,
          subtitle: 'create_sub'.tr,
          children: [
            Glass(
              tint: C.cyan,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('import_title'.tr, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  ChipX(label: 'paste_import'.tr, selected: false, onTap: busy ? null : _pasteImport),
                  ChipX(label: 'file_import'.tr, selected: false, onTap: busy ? null : _pickImport),
                  if (_importedContacts.isNotEmpty) ChipX(label: 'clear_import'.tr, selected: true, onTap: busy ? null : () => setState(() => _importedContacts = const [])),
                ]),
                if (_importedContacts.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text('import_loaded'.trf([_importedContacts.length]), style: TextStyle(color: C.cyan, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 5),
                  Text(_importedContacts.take(3).map((e) => '${e.name.isEmpty ? '—' : e.name}  ${e.phone}').join('\n'), maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text2, fontSize: 11.5, height: 1.45)),
                ],
              ]),
            ),
            const SizedBox(height: 12),
            Glass(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                XField(label: 'start_phone'.tr, controller: _phone, type: TextInputType.number, hint: '09120000000', enabled: !busy && _importedContacts.isEmpty, icon: Icons.phone_iphone_rounded),
                const SizedBox(height: 14),
                XField(label: 'base_name'.tr, controller: _name, hint: 'xArt', enabled: !busy && _importedContacts.isEmpty, icon: Icons.badge_outlined, ltr: false),
                const SizedBox(height: 5),
                Text('name_pattern_hint'.tr, style: const TextStyle(color: C.text2, fontSize: 11.5)),
                const SizedBox(height: 14),
                XField(label: 'count'.tr, controller: _count, type: TextInputType.number, enabled: !busy && _importedContacts.isEmpty, icon: Icons.numbers_rounded),
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final c in const [100, 1000, 5000, 10000]) ChipX(label: '$c', selected: _n == c, onTap: busy || _importedContacts.isNotEmpty ? null : () => setState(() => _count.text = '$c')),
                  ChipX(label: 'custom'.tr, selected: !const [100, 1000, 5000, 10000].contains(_n), onTap: busy || _importedContacts.isNotEmpty ? null : () => setState(() => _count.clear())),
                ]),
                const SizedBox(height: 6),
                Text('count_hint'.trf([kMaxPerRun]), style: const TextStyle(color: C.text2, fontSize: 11.5)),
                if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: const TextStyle(color: C.err, fontSize: 12.5))),
              ]),
            ),
            if (show) ...[
              const SizedBox(height: 12),
              Glass(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('preview'.tr, style: TextStyle(color: C.cyan, fontWeight: FontWeight.w700, fontSize: 12.5)),
                  const SizedBox(height: 8),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text([for (final i in {0, if (n > 1) 1, if (n > 2) n - 1}) '${nameAt(_name.text, i)}  —  ${phoneAt(p, i)}'].join('\n'), style: const TextStyle(height: 1.7, fontSize: 13)),
                  ),
                ]),
              ),
            ],
            const SizedBox(height: 14),
            if (busy)
              GlassButton(label: 'stop'.tr, icon: Icons.stop_circle_outlined, color: C.err, onPressed: app.stop)
            else
              GradientButton(label: 'start_create'.tr, icon: Icons.bolt_rounded, onPressed: _start),
            const SizedBox(height: 12),
            ValueListenableBuilder<int>(
              valueListenable: app.deviceCount,
              builder: (context, cnt, _) => Glass(
                padding: const EdgeInsets.all(14),
                child: Row(children: [
                  Icon(Icons.format_list_numbered_rounded, color: C.cyan, size: 28),
                  const SizedBox(width: 12),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('numbers_title'.tr, style: const TextStyle(fontWeight: FontWeight.w800)), Text('numbers_sub'.tr, style: const TextStyle(color: C.text2, fontSize: 12))])),
                  Text(cnt < 0 ? '' : '$cnt', style: TextStyle(color: C.cyan, fontWeight: FontWeight.w900, fontSize: 17)),
                  const SizedBox(width: 4),
                  Icon(L10n.rtl ? Icons.chevron_left_rounded : Icons.chevron_right_rounded, color: C.text2),
                ]),
              ),
            ),
            if (last) ...[
              SectionTitle('last_result'.tr),
              Row(children: [
                StatTile(label: 'created'.tr, value: o.created, color: C.ok),
                const SizedBox(width: 10),
                StatTile(label: 'skipped'.tr, value: o.skipped, color: C.warn),
                const SizedBox(width: 10),
                StatTile(label: 'failed'.tr, value: o.failed, color: C.err),
              ]),
            ],
            const SizedBox(height: 14),
            Glass(padding: const EdgeInsets.all(14), child: Text('authorized_note'.tr, style: const TextStyle(color: C.text2, fontSize: 12, height: 1.6))),
          ],
        );
      },
    );
  }
}
