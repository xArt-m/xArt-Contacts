import 'package:flutter/material.dart';
import '../core/bridge.dart';
import '../core/gen.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';
import '../ui/widgets.dart';

class DeletePage extends StatefulWidget {
  const DeletePage({super.key});
  @override
  State<DeletePage> createState() => _DeletePageState();
}

class _DeletePageState extends State<DeletePage> {
  final _phone = TextEditingController();
  final _count = TextEditingController(text: '100');
  int? preview;
  String? error;
  bool checking = false;

  @override
  void initState() {
    super.initState();
    _phone.addListener(_invalidatePreview);
    _count.addListener(_invalidatePreview);
    app.refreshCount();
  }

  void _invalidatePreview() {
    if (preview == null && error == null) return;
    setState(() {
      preview = null;
      error = null;
    });
  }

  @override
  void dispose() {
    _phone.removeListener(_invalidatePreview);
    _count.removeListener(_invalidatePreview);
    _phone.dispose();
    _count.dispose();
    super.dispose();
  }

  Future<void> _deleteAll() async {
    await app.refreshCount();
    final n = app.deviceCount.value;
    if (!mounted) return;
    if (n < 0) {
      setState(() => error = 'perm_denied'.tr);
      return;
    }
    if (n == 0) {
      setState(() => error = 'nothing_to_delete'.tr);
      return;
    }
    setState(() => error = null);
    final ok = await confirmDialog(context, 'confirm_delete'.tr, 'confirm_delete_body'.trf([n]), yes: 'delete'.tr, color: C.err);
    if (!ok) return;
    app.buzz(true);
    app.runDelete(expected: n);
  }

  String? _checkRange() {
    final p = _phone.text.trim();
    final n = int.tryParse(_count.text.trim()) ?? 0;
    if (!validPhone(p)) return 'err_phone'.tr;
    if (n < 1 || n > kMaxRange) return 'err_count'.trf([kMaxRange]);
    if (!rangeFits(p, n)) return 'err_range'.tr;
    return null;
  }

  Future<void> _previewRange() async {
    final e = _checkRange();
    setState(() {
      error = e;
      preview = null;
    });
    if (e != null) return;
    FocusScope.of(context).unfocus();
    setState(() => checking = true);
    final checkedPhone = _phone.text.trim();
    final checkedCount = int.parse(_count.text.trim());
    try {
      if (!await Bridge.permissions()) throw 'perm';
      final c = await Bridge.previewRange(checkedPhone, checkedCount);
      if (mounted && _phone.text.trim() == checkedPhone && int.tryParse(_count.text.trim()) == checkedCount) {
        setState(() => preview = c);
      }
    } catch (e) {
      if (mounted && _phone.text.trim() == checkedPhone && int.tryParse(_count.text.trim()) == checkedCount) {
        setState(() => error = e == 'perm' ? 'perm_denied'.tr : '$e');
      }
    }
    if (mounted) setState(() => checking = false);
  }

  Future<void> _deleteRange() async {
    final c = preview ?? 0;
    final phone = _phone.text.trim();
    final count = int.tryParse(_count.text.trim());
    if (c <= 0 || count == null || !validPhone(phone) || !rangeFits(phone, count)) return;
    final ok = await confirmDialog(context, 'confirm_delete'.tr, 'confirm_range_body'.trf([c, phone]), yes: 'delete'.tr, color: C.err);
    if (!ok) return;
    app.buzz(true);
    setState(() => preview = null);
    app.runDelete(phone: phone, count: count, expected: c);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<OpState>(
      valueListenable: app.op,
      builder: (context, o, _) {
        final busy = o.running;
        final last = o.kind == OpKind.delete && !o.running && o.phase != OpPhase.idle;
        return PageScaffold(
          title: 'nav_delete'.tr,
          subtitle: 'delete_sub'.tr,
          children: [
            Glass(
              tint: C.err,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Icon(Icons.contacts_rounded, color: C.err, size: 28),
                  const SizedBox(width: 12),
                  Expanded(child: Text('on_device'.tr, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5))),
                  ValueListenableBuilder<int>(valueListenable: app.deviceCount, builder: (context, n, _) => ExactCount(n < 0 ? '—' : '$n', style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900, fontFeatures: [FontFeature.tabularFigures()]))),
                  IconButton(onPressed: busy ? null : app.refreshCount, icon: Icon(Icons.refresh_rounded, color: C.cyan)),
                ]),
                const SizedBox(height: 6),
                Text('delete_all_sub'.tr, style: const TextStyle(color: C.text2, fontSize: 12, height: 1.5)),
                const SizedBox(height: 14),
                if (busy)
                  GlassButton(label: 'stop'.tr, icon: Icons.stop_circle_outlined, color: C.err, onPressed: app.stop)
                else
                  GlassButton(label: 'delete_all'.tr, icon: Icons.delete_forever_rounded, color: C.err, onPressed: _deleteAll),
              ]),
            ),
            SectionTitle('delete_range'.tr),
            Glass(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('range_sub'.tr, style: const TextStyle(color: C.text2, fontSize: 12, height: 1.5)),
                const SizedBox(height: 12),
                XField(label: 'start_phone'.tr, controller: _phone, type: TextInputType.number, hint: '09120000000', enabled: !busy, icon: Icons.phone_iphone_rounded),
                const SizedBox(height: 12),
                XField(label: '${'count'.tr} (1–$kMaxRange)', controller: _count, type: TextInputType.number, enabled: !busy, icon: Icons.numbers_rounded),
                const SizedBox(height: 14),
                Row(children: [
                  Expanded(child: GlassButton(label: checking ? '…' : 'check'.tr, icon: Icons.search_rounded, onPressed: busy || checking ? null : _previewRange)),
                  const SizedBox(width: 10),
                  Expanded(child: GlassButton(label: preview == null ? 'delete'.tr : '${'delete'.tr} ($preview)', icon: Icons.delete_outline_rounded, color: C.err, onPressed: busy || (preview ?? 0) <= 0 ? null : _deleteRange)),
                ]),
                if (preview != null && preview == 0) Padding(padding: const EdgeInsets.only(top: 10), child: Text('no_match'.tr, style: const TextStyle(color: C.warn, fontSize: 12.5))),
              ]),
            ),
            if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: const TextStyle(color: C.err, fontSize: 12.5))),
            if (last) ...[
              SectionTitle('last_result'.tr),
              Row(children: [
                StatTile(label: 'deleted'.tr, value: o.deleted, color: C.ok),
                const SizedBox(width: 10),
                StatTile(label: 'remaining'.tr, value: o.failed, color: o.failed > 0 ? C.warn : C.cyan),
              ]),
              if (o.message.isNotEmpty && o.phase != OpPhase.error) Padding(padding: const EdgeInsets.only(top: 8), child: Directionality(textDirection: TextDirection.ltr, child: Text('${'method'.tr}: ${o.message}', style: const TextStyle(color: C.text2, fontSize: 11.5)))),
              if (o.failed > 0 || o.phase == OpPhase.error) ...[
                const SizedBox(height: 12),
                Glass(
                  tint: C.warn,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text('blocked_hint'.tr, style: const TextStyle(height: 1.6, fontSize: 12.5)),
                    if (o.message.isNotEmpty && o.message != 'perm') Padding(padding: const EdgeInsets.only(top: 6), child: Directionality(textDirection: TextDirection.ltr, child: Text(o.message, style: const TextStyle(color: C.text2, fontSize: 11)))),
                    const SizedBox(height: 10),
                    GlassButton(label: 'open_settings'.tr, icon: Icons.settings_applications_rounded, color: C.warn, onPressed: Bridge.openAppSettings),
                  ]),
                ),
              ],
            ],
          ],
        );
      },
    );
  }
}
