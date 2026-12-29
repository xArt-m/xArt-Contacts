import 'package:flutter/material.dart';
import '../core/bridge.dart';
import '../core/gen.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';
import '../ui/engines.dart';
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
  int writers = 0; // 0 = auto (adaptive)
  int batchSize = kDefaultBatchSize;
  Map<String, dynamic>? savedRun;
  bool benchRunning = false;
  List<Map<String, dynamic>> benchRows = const [];
  String benchReport = '';

  @override
  void initState() {
    super.initState();
    _loadSavedRun();
  }

  Future<void> _loadSavedRun() async {
    try {
      final s = await Bridge.runState();
      if (mounted && s.isNotEmpty) setState(() => savedRun = s);
    } catch (_) {}
  }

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
  Future<int> _dupDialog(int dup, int n, List<String> samples) async {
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

  Future<void> _start({bool resume = false}) async {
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
        final c = await _dupDialog(pv.duplicates, n, pv.samples);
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
    if (mounted) setState(() => savedRun = null);
    app.runCreate(p, nm, n, allowDuplicates: allowDup, writers: writers, resume: resume);
  }

  Future<void> _resumeSaved() async {
    final s = savedRun;
    if (s == null) return;
    final p = '${s['startPhone'] ?? ''}';
    final nm = '${s['baseName'] ?? ''}';
    final n = int.tryParse('${s['count'] ?? ''}') ?? 0;
    if (!validPhone(p) || n < 1 || !rangeFits(p, n)) {
      setState(() => error = 'err_range'.tr);
      return;
    }
    _phone.text = p;
    _name.text = nm;
    _count.text = '$n';
    await app.remember(p, nm, '$n');
    app.buzz(true);
    if (mounted) setState(() => savedRun = null);
    app.runCreate(p, nm, n, allowDuplicates: s['allowDup'] == '1', writers: writers, resume: true);
  }

  Future<void> _discardSaved() async {
    await Bridge.clearRunState();
    if (mounted) setState(() => savedRun = null);
  }

  Future<void> _benchmark({bool matrix = false, bool batchMatrix = false}) async {
    final e = _validate();
    setState(() => error = e);
    if (e != null) return;
    FocusScope.of(context).unfocus();
    final p = _phone.text.trim(), nm = _name.text.trim();
    setState(() {
      benchRunning = true;
      benchRows = const [];
      benchReport = '';
    });
    try {
      if (!await Bridge.permissions()) throw 'perm';
      final r = batchMatrix
          ? await Bridge.benchmark(
              phone: p,
              name: nm,
              sizes: const [10000],
              writers: 1,
              batchSize: kDefaultBatchSize,
              writerCounts: const [1],
              batchSizes: const [10, 25, 50, 100, 200],
            )
          : matrix
              ? await Bridge.benchmark(
                  phone: p,
                  name: nm,
                  sizes: const [500, 1000],
                  writers: writers,
                  batchSize: batchSize,
                  writerCounts: const [1, 2, 4, 8],
                  batchSizes: const [10, 25, 50, 100, 200],
                )
              : await Bridge.benchmark(
                  phone: p,
                  name: nm,
                  sizes: const [500, 1000, 5000, 10000],
                  writers: writers,
                  batchSize: batchSize,
                );
      if (mounted) {
        setState(() {
          benchRows = r.rows;
          benchReport = r.report;
        });
      }
    } catch (_) {
      if (mounted) setState(() => error = 'perm_denied'.tr);
    } finally {
      if (mounted) setState(() => benchRunning = false);
      app.refreshCount();
    }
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
        final showDashboard = o.kind == OpKind.create && (o.running || last) && o.engines.isNotEmpty;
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
                  for (final c in const [100, 500, 1000, 5000, 10000]) ChipX(label: '$c', selected: _n == c, onTap: busy ? null : () => setState(() => _count.text = '$c')),
                  ChipX(label: 'custom'.tr, selected: !const [100, 500, 1000, 5000, 10000].contains(_n), onTap: busy ? null : () => setState(() => _count.clear())),
                ]),
                const SizedBox(height: 6),
                Text('count_hint'.trf([kMaxPerRun]), style: const TextStyle(color: C.text2, fontSize: 11.5)),
                const SizedBox(height: 14),
                Text('${'writers'.tr}: 1', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                const SizedBox(height: 4),
                Text('writers_sub'.tr, style: const TextStyle(color: C.text2, fontSize: 11.5)),
                const SizedBox(height: 12),
                Text('${'batch_size'.tr}: $kDefaultBatchSize', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                const SizedBox(height: 4),
                Text('batch_fixed_note'.tr, style: const TextStyle(color: C.text2, fontSize: 11.5)),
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
              Row(children: [
                Expanded(child: GlassButton(label: o.paused ? 'resume'.tr : 'pause'.tr, icon: o.paused ? Icons.play_arrow_rounded : Icons.pause_rounded, color: C.warn, onPressed: o.paused ? app.resumeRun : app.pause)),
                const SizedBox(width: 10),
                Expanded(child: GlassButton(label: 'stop'.tr, icon: Icons.stop_circle_outlined, color: C.err, onPressed: app.stop)),
              ])
            else
              GradientButton(label: 'start_create'.tr, icon: Icons.bolt_rounded, busy: checking, onPressed: () => _start()),
            if (savedRun != null && !busy) ...[
              const SizedBox(height: 12),
              Glass(
                tint: C.warn,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    Icon(Icons.history_rounded, color: C.warn),
                    const SizedBox(width: 10),
                    Expanded(child: Text('resume_prev'.tr, style: const TextStyle(fontWeight: FontWeight.w800))),
                  ]),
                  const SizedBox(height: 6),
                  Text('resume_prev_body'.tr, style: const TextStyle(color: C.text2, fontSize: 12, height: 1.5)),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: GlassButton(label: 'resume'.tr, icon: Icons.play_arrow_rounded, color: C.warn, onPressed: _resumeSaved)),
                    const SizedBox(width: 10),
                    Expanded(child: GlassButton(label: 'dismiss'.tr, icon: Icons.delete_outline_rounded, onPressed: _discardSaved)),
                  ]),
                ]),
              ),
            ],
            if (showDashboard) ...[
              const SizedBox(height: 14),
              EngineDashboard(o: o),
            ],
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
            SectionTitle('benchmark'.tr),
            Glass(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('benchmark_note'.tr, style: const TextStyle(color: C.text2, fontSize: 12, height: 1.6)),
                const SizedBox(height: 6),
                Text('benchmark_matrix_note'.tr, style: const TextStyle(color: C.text2, fontSize: 11.5, height: 1.5)),
                const SizedBox(height: 12),
                if (benchRunning)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Center(child: SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.4, color: C.cyan))),
                  )
                else
                  Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    GlassButton(label: 'benchmark_run'.tr, icon: Icons.speed_rounded, color: C.purple, onPressed: busy ? null : () => _benchmark()),
                    const SizedBox(height: 8),
                    GlassButton(label: 'benchmark_matrix'.tr, icon: Icons.account_tree_rounded, color: C.blue, onPressed: busy ? null : () => _benchmark(matrix: true)),
                    const SizedBox(height: 8),
                    GlassButton(label: 'benchmark_batch_matrix'.tr, icon: Icons.speed_rounded, color: C.cyan, onPressed: busy ? null : () => _benchmark(batchMatrix: true)),
                  ]),
                if (benchRows.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  for (final r in benchRows)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          'n=${r['count']}  w=${r['writersRequested'] ?? r['writers']}  b=${r['batchSizeRequested'] ?? r['batchSize']}  '
                          'created=${r['created']}  verified=${r['verified']}  failed=${r['failed']}  unknown=${r['unknown']}  '
                          'batches=${r['completedBatches'] ?? 0}/${r['totalBatches'] ?? 0}  errors=${r['errorCount'] ?? 0}  '
                          'tx=${r['providerTransactions'] ?? 0}  queries=${r['providerQueries'] ?? 0}  channel=${r['methodChannelCalls'] ?? 1}  '
                          'prep=${fmtMs((r['prepMs'] as num?)?.toDouble() ?? 0)}  native=${fmtMs((r['nativeMs'] as num?)?.toDouble() ?? 0)}  '
                          'verify=${fmtMs((r['verificationMs'] as num?)?.toDouble() ?? 0)}  '
                          'time=${fmtMs((r['totalMs'] as num?)?.toDouble() ?? 0)}  rate=${((r['rate'] as num?)?.toDouble() ?? 0).toStringAsFixed(0)}/s  '
                          'deleted=${r['deleted']}  remaining=${r['remaining']}${r['error'] == null ? '' : '  error=${r['error']}'}',
                          style: const TextStyle(fontSize: 11.5, height: 1.5),
                        ),
                      ),
                    ),
                ],
                if (benchReport.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ExpansionTile(
                    title: Text('benchmark_report'.tr, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                    children: [
                      SelectableText(
                        benchReport,
                        style: const TextStyle(fontSize: 10, fontFamily: 'monospace', height: 1.4),
                      ),
                    ],
                  ),
                ],
              ]),
            ),
            const SizedBox(height: 14),
            Glass(padding: const EdgeInsets.all(14), child: Text('authorized_note'.tr, style: const TextStyle(color: C.text2, fontSize: 12, height: 1.6))),
          ],
        );
      },
    );
  }
}
