import 'package:flutter/material.dart';
import '../core/gen.dart';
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

  Future<void> _start() async {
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
        final show = validPhone(p) && n >= 1 && n <= kMaxPerRun && rangeFits(p, n);
        final last = o.kind == OpKind.create && !o.running && o.phase != OpPhase.idle;
        return PageScaffold(
          title: 'nav_create'.tr,
          subtitle: 'create_sub'.tr,
          children: [
            Glass(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                XField(label: 'start_phone'.tr, controller: _phone, type: TextInputType.number, hint: '09120000000', enabled: !busy, icon: Icons.phone_iphone_rounded),
                const SizedBox(height: 14),
                XField(label: 'base_name'.tr, controller: _name, hint: 'xArt', enabled: !busy, icon: Icons.badge_outlined, ltr: false),
                const SizedBox(height: 5),
                Text('name_pattern_hint'.tr, style: const TextStyle(color: C.text2, fontSize: 11.5)),
                const SizedBox(height: 14),
                XField(label: 'count'.tr, controller: _count, type: TextInputType.number, enabled: !busy, icon: Icons.numbers_rounded),
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final c in const [100, 1000, 5000, 10000]) ChipX(label: '$c', selected: _n == c, onTap: busy ? null : () => setState(() => _count.text = '$c')),
                  ChipX(label: 'custom'.tr, selected: !const [100, 1000, 5000, 10000].contains(_n), onTap: busy ? null : () => setState(() => _count.clear())),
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
