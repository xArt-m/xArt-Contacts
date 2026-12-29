import 'package:flutter/material.dart';
import '../core/bridge.dart';
import '../core/gen.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';
import '../ui/widgets.dart';
import 'numbers.dart';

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
  bool checking = false;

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

  /// 0 = cancel, 1 = create only new numbers, 2 = create all (including duplicates)
  Future<int> _dupDialog(int dup, int n, List<String> samples, {int historyOnly = 0}) async {
    final r = await showDialog<int>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: L10n.rtl ? TextDirection.rtl : TextDirection.ltr,
        child: AlertDialog(
          backgroundColor: const Color(0xF0101A2E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: C.warn.o(0.6))),
          title: Row(children: [Icon(Icons.warning_amber_rounded, color: C.warn), const SizedBox(width: 10), Expanded(child: Text('dup_title'.tr, style: const TextStyle(fontWeight: FontWeight.w800)))]),
          content: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text('dup_body'.trf([dup, n]), style: const TextStyle(color: C.text2, height: 1.6)),
              const SizedBox(height: 10),
              Directionality(textDirection: TextDirection.ltr, child: Text('${samples.join('\n')}${dup > samples.length ? '\n…' : ''}', style: TextStyle(color: C.warn, height: 1.6, fontWeight: FontWeight.w700))),
              if (historyOnly > 0) Padding(padding: const EdgeInsets.only(top: 8), child: Text('dup_history_note'.trf([historyOnly]), style: TextStyle(color: C.warn, fontSize: 12.5, height: 1.5))),
            ]),
          ),
          actionsOverflowAlignment: OverflowBarAlignment.end,
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, 0), child: Text('dup_cancel'.tr)),
            TextButton(onPressed: () => Navigator.pop(ctx, 2), child: Text('dup_all'.tr, style: TextStyle(color: C.warn))),
            TextButton(onPressed: () => Navigator.pop(ctx, 1), child: Text('dup_skip'.tr, style: TextStyle(color: C.cyan, fontWeight: FontWeight.w800))),
          ],
        ),
      ),
    );
    return r ?? 0;
  }

  Future<void> _startImport(List<ImportEntry> entries) async {
    final list = entries.take(5000).toList();
    if (list.isEmpty) return;
    FocusScope.of(context).unfocus();
    try {
      if (!await Bridge.permissions()) {
        if (mounted) setState(() => error = 'perm_denied'.tr);
        return;
      }
    } catch (_) {
      if (mounted) setState(() => error = 'perm_denied'.tr);
      return;
    }
    if (!mounted) return;
    if (app.confirmCreate) {
      final ok = await confirmDialog(context, 'confirm_create'.tr, 'confirm_create_body'.trf([list.length, list.first.number, list.last.number]), yes: 'start'.tr);
      if (!ok || !mounted) return;
    }
    app.buzz(true);
    app.runCreateFromList([for (final e in list) e.number], [for (final e in list) e.name]);
  }

  Future<void> _importDialog() async {
    final ctrl = TextEditingController();
    var parsed = parseImportText('');
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSt) => Directionality(
          textDirection: L10n.rtl ? TextDirection.rtl : TextDirection.ltr,
          child: AlertDialog(
            backgroundColor: const Color(0xF0101A2E),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: C.cyan.o(0.5))),
            title: Text('import_contacts'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
            content: SizedBox(
              width: 480,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('import_hint'.tr, style: const TextStyle(color: C.text2, fontSize: 12.5, height: 1.5)),
                const SizedBox(height: 10),
                TextField(
                  controller: ctrl,
                  maxLines: 8,
                  minLines: 4,
                  keyboardType: TextInputType.multiline,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(hintText: '09120000000'),
                  onChanged: (v) => setSt(() => parsed = parseImportText(v)),
                ),
                const SizedBox(height: 8),
                Text('import_preview'.trf([parsed.entries.length, parsed.invalid, parsed.duplicates]), style: TextStyle(color: C.cyan, fontWeight: FontWeight.w700, fontSize: 12.5)),
                if (parsed.entries.length > 5000) Padding(padding: const EdgeInsets.only(top: 6), child: Text('import_cap_note'.trf([5000]), style: TextStyle(color: C.warn, fontSize: 12.5))),
              ]),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text('cancel'.tr)),
              TextButton(
                onPressed: parsed.entries.isEmpty
                    ? null
                    : () {
                        Navigator.pop(ctx);
                        _startImport(parsed.entries);
                      },
                child: Text('start'.tr, style: TextStyle(color: C.cyan, fontWeight: FontWeight.w800)),
              ),
            ],
          ),
        ),
      ),
    );
    ctrl.dispose();
  }

  String _fmtBench(OpResult r) {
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
      'batches: ${r.i('batches')}  maxBatchMs: ${r.i('maxBatchMs')}',
      'providerErrors: ${r.i('providerErrors')}  stopped: ${r.stopped}',
    ];
    return lines.join('\n');
  }

  Future<void> _benchmarkDialog() async {
    final phoneCtrl = TextEditingController(text: _phone.text.trim());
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
                          if (ctx.mounted) setSt(() => report = _fmtBench(r));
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

  Future<void> _start() async {
    final e = _validate();
    setState(() => error = e);
    if (e != null) return;
    FocusScope.of(context).unfocus();
    final p = _phone.text.trim(), nm = _name.text.trim(), n = _n;
    setState(() => checking = true);
    var allowDup = false;
    var confirmed = false;
    try {
      if (!await Bridge.permissions()) {
        if (mounted) setState(() => error = 'perm_denied'.tr);
        return;
      }
      final pv = await Bridge.previewCreate(p, n);
      if (!mounted) return;
      if (pv.duplicates > 0) {
        final c = await _dupDialog(pv.duplicates, n, pv.samples, historyOnly: pv.historyDuplicates);
        if (c == 0 || !mounted) return;
        allowDup = c == 2;
        confirmed = true;
      }
    } catch (_) {
      if (mounted) setState(() => error = 'perm_denied'.tr);
      return;
    } finally {
      if (mounted) setState(() => checking = false);
    }
    if (!confirmed && app.confirmCreate) {
      final ok = await confirmDialog(context, 'confirm_create'.tr, 'confirm_create_body'.trf([n, phoneAt(p, 0) ?? p, phoneAt(p, n - 1) ?? p]), yes: 'start'.tr);
      if (!ok) return;
    }
    await app.remember(p, nm, _count.text.trim());
    app.buzz(true);
    app.runCreate(p, nm, n, allowDuplicates: allowDup);
  }

  @override
  Widget build(BuildContext context) {
    // Forms/buttons listen to runningN (changes only on start/stop transitions).
    // LiveOpPanel listens to app.op itself, so per-contact events rebuild ONLY the panel.
    return ValueListenableBuilder<bool>(
      valueListenable: app.runningN,
      builder: (context, busy, _) {
        final n = _n;
        final p = _phone.text.trim();
        final show = validPhone(p) && n >= 1 && n <= kMaxPerRun && rangeFits(p, n);
        return PageScaffold(
          title: 'nav_create'.tr,
          subtitle: 'create_sub'.tr,
          children: [
            Glass(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                XField(label: 'start_phone'.tr, controller: _phone, type: TextInputType.number, hint: '09120000000', enabled: !busy, icon: Icons.phone_iphone_rounded),
                const SizedBox(height: 14),
                XField(label: 'base_name'.tr, controller: _name, hint: 'xArt', enabled: !busy, icon: Icons.badge_outlined, ltr: false),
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
              GradientButton(label: 'start_create'.tr, icon: Icons.bolt_rounded, busy: checking, onPressed: _start),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: GlassButton(label: 'import_contacts'.tr, icon: Icons.file_upload_outlined, color: C.cyan, onPressed: busy ? null : _importDialog)),
              const SizedBox(width: 10),
              Expanded(child: GlassButton(label: 'benchmark'.tr, icon: Icons.speed_rounded, color: C.warn, onPressed: busy ? null : _benchmarkDialog)),
            ]),
            const SizedBox(height: 12),
            ValueListenableBuilder<int>(
              valueListenable: app.deviceCount,
              builder: (context, cnt, _) => Glass(
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NumbersPage())),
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
            const SizedBox(height: 14),
            // Fixed slot (always present): live per-contact counters while running + final result.
            ValueListenableBuilder<OpState>(
              valueListenable: app.op,
              builder: (context, o, _) => LiveOpPanel(op: o, kind: OpKind.create, onPauseToggle: app.togglePause, onRetry: app.retryFailed),
            ),
            const SizedBox(height: 14),
            Glass(padding: const EdgeInsets.all(14), child: Text('authorized_note'.tr, style: const TextStyle(color: C.text2, fontSize: 12, height: 1.6))),
          ],
        );
      },
    );
  }
}
