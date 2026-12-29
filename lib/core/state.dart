import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'bridge.dart';
import 'i18n.dart';
import 'theme.dart';

enum OpKind { none, create, delete }
enum OpPhase { idle, running, paused, done, stopped, error }

/// Snapshot of the running / last operation. The capsule and pages listen to [AppState.op].
class OpState {
  final OpKind kind;
  final OpPhase phase;
  final int total, processed, created, skipped, failed, deleted;
  final double rate; // average contacts/s since the operation started
  final double instantRate; // contacts/s confirmed in the last second (native sliding window)
  final int elapsedMs;
  final int startedAtMs; // epoch ms when this op started (0 = unknown)
  final String message;

  /// Logical indexes that failed in the last create (for Retry-Failed). Range mode:
  /// indexes into the range. List mode: positions into the imported list.
  final List<int> failedIndexes;
  const OpState(
      {this.kind = OpKind.none,
      this.phase = OpPhase.idle,
      this.total = 0,
      this.processed = 0,
      this.created = 0,
      this.skipped = 0,
      this.failed = 0,
      this.deleted = 0,
      this.rate = 0,
      this.instantRate = 0,
      this.elapsedMs = 0,
      this.startedAtMs = 0,
      this.message = '',
      this.failedIndexes = const []});
  bool get running => phase == OpPhase.running || phase == OpPhase.paused;
  bool get paused => phase == OpPhase.paused;

  /// Contacts whose outcome is not decided yet.
  int get pending => (total - processed).clamp(0, total);

  /// Contacts not yet successfully done (for create: total-created; for delete: total-deleted).
  int get remaining {
    final done = kind == OpKind.create ? created : deleted;
    return (total - done).clamp(0, total);
  }

  double get progress => total > 0 ? (processed / total).clamp(0.0, 1.0) : 0.0;

  OpState copy(
          {OpKind? kind,
          OpPhase? phase,
          int? total,
          int? processed,
          int? created,
          int? skipped,
          int? failed,
          int? deleted,
          double? rate,
          double? instantRate,
          int? elapsedMs,
          int? startedAtMs,
          String? message,
          List<int>? failedIndexes}) =>
      OpState(
        kind: kind ?? this.kind,
        phase: phase ?? this.phase,
        total: total ?? this.total,
        processed: processed ?? this.processed,
        created: created ?? this.created,
        skipped: skipped ?? this.skipped,
        failed: failed ?? this.failed,
        deleted: deleted ?? this.deleted,
        rate: rate ?? this.rate,
        instantRate: instantRate ?? this.instantRate,
        elapsedMs: elapsedMs ?? this.elapsedMs,
        startedAtMs: startedAtMs ?? this.startedAtMs,
        message: message ?? this.message,
        failedIndexes: failedIndexes ?? this.failedIndexes,
      );
}

/// Applies ONE native progress event. Pure + testable.
///
/// Contract with the native engine: the native side emits one event per confirmed
/// contact (+1 each, in order, never coalesced). This function applies every event
/// the moment it arrives — no debounce, no throttle, no batching — and guards
/// monotonicity so a stale/out-of-order payload can never move a counter backwards.
OpState applyOpProgress(OpState o, String e, Map<String, dynamic> d) {
  if (!o.running) return o;
  int? iv(String k) => (d[k] as num?)?.toInt();
  double? dv(String k) => (d[k] as num?)?.toDouble();
  int mono(int? next, int cur) => next == null ? cur : (next > cur ? next : cur);

  if (e == 'creationProgress') {
    final created = mono(iv('created'), o.created);
    final skipped = mono(iv('skipped'), o.skipped);
    final failed = mono(iv('failed'), o.failed);
    final accounted = created + skipped + failed;
    var processed = mono(iv('processed'), o.processed);
    if (accounted > processed) processed = accounted;
    return o.copy(
      created: created,
      skipped: skipped,
      failed: failed,
      processed: processed,
      total: iv('total') ?? o.total,
      rate: dv('rate') ?? o.rate,
      instantRate: dv('instantRate') ?? o.instantRate,
      elapsedMs: iv('elapsedMs') ?? o.elapsedMs,
    );
  }
  if (e == 'deleteProgress') {
    final deleted = mono(iv('done') ?? iv('deleted'), o.deleted);
    final failed = iv('failed') ?? o.failed;
    var processed = mono(iv('processed'), o.processed);
    if (deleted > processed) processed = deleted;
    return o.copy(
      deleted: deleted,
      failed: failed,
      processed: processed,
      total: iv('total') ?? o.total,
      rate: dv('rate') ?? o.rate,
      instantRate: dv('instantRate') ?? o.instantRate,
      elapsedMs: iv('elapsedMs') ?? o.elapsedMs,
    );
  }
  return o;
}

/// Crash-recovery rule: an operation that was running/paused when the process
/// died is reported as stopped-with-recovery-note on next launch (the native
/// engine cannot survive process death, so nothing is ever claimed as done).
/// Terminal states pass through unchanged. Pure + testable.
OpState recoveredOp(OpState saved) {
  if (saved.phase == OpPhase.running || saved.phase == OpPhase.paused) {
    return saved.copy(phase: OpPhase.stopped, message: 'recovered_op');
  }
  return saved;
}

class AppState extends ChangeNotifier {
  final ValueNotifier<String> langN = ValueNotifier<String>('fa');
  final ValueNotifier<OpState> op = ValueNotifier<OpState>(const OpState());

  /// True only while an operation runs. Pages listen to this for form/button state
  /// so per-contact [op] events never rebuild the whole page — only the live
  /// panel and the capsule (which listen to [op] directly) update, once per event.
  final ValueNotifier<bool> runningN = ValueNotifier<bool>(false);

  void _setOp(OpState v) {
    final prev = op.value;
    op.value = v;
    final r = v.running;
    if (runningN.value != r) runningN.value = r;
    if (booted && (v.phase != prev.phase || (v.processed != prev.processed && v.processed % 100 == 0))) {
      _persistOp(v);
    }
  }

  void _persistOp(OpState v) {
    SharedPreferences.getInstance().then((p) async {
      await p.setString('op_kind', v.kind.name);
      await p.setString('op_phase', v.phase.name);
      await p.setInt('op_total', v.total);
      await p.setInt('op_processed', v.processed);
      await p.setInt('op_created', v.created);
      await p.setInt('op_skipped', v.skipped);
      await p.setInt('op_deleted', v.deleted);
      await p.setInt('op_failed', v.failed);
    }).catchError((_) {});
  }

  OpState _loadPersistedOp(SharedPreferences p) {
    OpKind kindFor(String? n) => OpKind.values.firstWhere((e) => e.name == n, orElse: () => OpKind.none);
    OpPhase phaseFor(String? n) => OpPhase.values.firstWhere((e) => e.name == n, orElse: () => OpPhase.idle);
    final saved = OpState(
      kind: kindFor(p.getString('op_kind')),
      phase: phaseFor(p.getString('op_phase')),
      total: p.getInt('op_total') ?? 0,
      processed: p.getInt('op_processed') ?? 0,
      created: p.getInt('op_created') ?? 0,
      skipped: p.getInt('op_skipped') ?? 0,
      deleted: p.getInt('op_deleted') ?? 0,
      failed: p.getInt('op_failed') ?? 0,
    );
    return recoveredOp(saved);
  }
  final ValueNotifier<int> deviceCount = ValueNotifier<int>(-1); // -1 = unknown yet
  String lang = 'fa';
  double glass = 0.5;
  int themeIdx = 0;
  bool lite = false;
  bool haptics = true;
  bool confirmCreate = true;
  bool ultraFast = false; // skip the display-name row when inserting (max speed mode)
  // Retry-Failed spec of the last create (range mode or list mode)
  String _retryMode = 'range';
  String _retryPhone = '';
  String _retryName = '';
  List<String> _retryNumbers = const [];
  List<String> _retryNames = const [];
  String lastPhone = '', lastName = '', lastCount = '10000';
  bool booted = false;

  Future<void> boot() async {
    final p = await SharedPreferences.getInstance();
    lang = p.getString('lang') ?? 'fa';
    glass = p.getDouble('transp') ?? 0.5;
    themeIdx = p.getInt('theme') ?? 0;
    lite = p.getBool('lite') ?? false;
    haptics = p.getBool('haptics') ?? true;
    confirmCreate = p.getBool('confirmCreate') ?? true;
    ultraFast = p.getBool('ultraFast') ?? false;
    lastPhone = p.getString('lastPhone') ?? '';
    lastName = p.getString('lastName') ?? '';
    lastCount = p.getString('lastCount') ?? '10000';
    L10n.lang = lang;
    langN.value = lang;
    GlassCfg.level.value = glass;
    GlassCfg.lite.value = lite;
    ThemeCfg.index.value = themeIdx;
    Bridge.init();
    Bridge.onEvent = _onEvent;
    final restored = _loadPersistedOp(p);
    if (restored.phase != OpPhase.idle) {
      op.value = restored;
      runningN.value = restored.running;
    }
    booted = true;
    notifyListeners();
  }

  void _onEvent(String e, Map<String, dynamic> d) {
    // Every single event is applied immediately (no debounce/throttle anywhere).
    _setOp(applyOpProgress(op.value, e, d));
  }

  Future<void> _save(String k, Object v) async {
    final p = await SharedPreferences.getInstance();
    if (v is String) await p.setString(k, v);
    if (v is bool) await p.setBool(k, v);
    if (v is double) await p.setDouble(k, v);
    if (v is int) await p.setInt(k, v);
  }

  Future<void> setLang(String v) async {
    lang = v;
    L10n.lang = v;
    langN.value = v;
    await _save('lang', v);
    notifyListeners();
  }

  Future<void> setGlass(double v) async {
    glass = v;
    GlassCfg.level.value = v;
    notifyListeners();
    await _save('transp', v);
  }

  Future<void> setTheme(int i) async {
    themeIdx = i;
    ThemeCfg.index.value = i;
    await _save('theme', i);
    notifyListeners();
  }

  Future<void> setFlag(String k, bool v) async {
    if (k == 'lite') {
      lite = v;
      GlassCfg.lite.value = v;
    } else if (k == 'haptics') {
      haptics = v;
    } else if (k == 'confirmCreate') {
      confirmCreate = v;
    } else if (k == 'ultraFast') {
      ultraFast = v;
    }
    await _save(k, v);
    notifyListeners();
  }

  Future<void> remember(String phone, String name, String count) async {
    lastPhone = phone;
    lastName = name;
    lastCount = count;
    await _save('lastPhone', phone);
    await _save('lastName', name);
    await _save('lastCount', count);
  }

  void buzz([bool strong = false]) {
    if (!haptics) return;
    strong ? HapticFeedback.mediumImpact() : HapticFeedback.selectionClick();
  }

  Future<void> refreshCount() async {
    try {
      if (!await Bridge.permissions()) return;
      deviceCount.value = await Bridge.countCreated();
    } catch (_) {}
  }

  // ------------------------------------------------------------ operations
  Future<void> runCreate(String phone, String name, int count, {bool allowDuplicates = false}) async {
    if (op.value.running) return;
    _setOp(OpState(kind: OpKind.create, phase: OpPhase.running, total: count, startedAtMs: DateTime.now().millisecondsSinceEpoch));
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      _retryMode = 'range';
      _retryPhone = phone;
      _retryName = name;
      final r = await Bridge.create(phone: phone, name: name, count: count, batchId: 'xart_${DateTime.now().microsecondsSinceEpoch}', allowDuplicates: allowDuplicates, skipNameRow: ultraFast);
      _setOp(op.value.copy(
        phase: r.error != null ? OpPhase.error : (r.stopped ? OpPhase.stopped : OpPhase.done),
        created: r.i('created'), skipped: r.i('skipped'), failed: r.i('failed'), processed: r.i('processed'), rate: r.d('rate'), instantRate: r.d('instantRate'), elapsedMs: r.i('elapsedMs'), message: r.error ?? '', failedIndexes: r.listInts('failedIndexes'),
      ));
      buzz(true);
    } on PlatformException catch (e) {
      _setOp(op.value.copy(phase: OpPhase.error, message: e.code == 'permission' ? 'perm' : (e.message ?? '')));
    } catch (e) {
      _setOp(op.value.copy(phase: OpPhase.error, message: '$e'));
    }
    refreshCount();
  }

  Future<void> runDelete({String? phone, int count = 0, required int expected}) async {
    if (op.value.running) return;
    _setOp(OpState(kind: OpKind.delete, phase: OpPhase.running, total: expected, startedAtMs: DateTime.now().millisecondsSinceEpoch));
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      final r = phone == null ? await Bridge.deleteCreated() : await Bridge.deleteRange(phone, count);
      _setOp(op.value.copy(
        phase: r.error != null ? OpPhase.error : (r.stopped ? OpPhase.stopped : OpPhase.done),
        deleted: r.i('deleted'), failed: r.i('remaining'), processed: r.i('requested'), total: r.i('requested'), rate: r.d('rate'), instantRate: r.d('instantRate'), elapsedMs: r.i('elapsedMs'), message: r.error ?? ((r.m['method'] as String?) ?? ''), failedIndexes: const [],
      ));
      buzz(true);
    } on PlatformException catch (e) {
      _setOp(op.value.copy(phase: OpPhase.error, message: e.code == 'permission' ? 'perm' : (e.message ?? '')));
    } catch (e) {
      _setOp(op.value.copy(phase: OpPhase.error, message: '$e'));
    }
    refreshCount();
  }

  /// Pause/resume the native engine. Local phase flips instantly; the native
  /// worker blocks between batches while paused (counter freezes, resumes exactly).
  Future<void> togglePause() async {
    final o = op.value;
    if (!o.running) return;
    final target = !o.paused;
    _setOp(o.copy(phase: target ? OpPhase.paused : OpPhase.running));
    try {
      await Bridge.setPaused(target);
    } catch (_) {}
  }

  /// Runs [runChunk] over [total] items in chunks, chaining the native global
  /// counters (base*) so progress/final numbers are for the whole logical op.
  Future<({int created, int skipped, int failed, List<int> failedIndexes, String? error, bool stopped, int elapsedMs, double rate})> _runChunkedCreate({
    required int total,
    required int chunkSize,
    required Future<OpResult> Function(int start, int end, int baseC, int baseS, int baseF) runChunk,
    required int Function(int failedIndex, int chunkStart) mapFailed,
  }) async {
    var baseC = 0, baseS = 0, baseF = 0;
    final failedAll = <int>[];
    String? err;
    var stopped = false;
    final sw = Stopwatch()..start();
    for (var start = 0; start < total; start += chunkSize) {
      final end = (start + chunkSize > total) ? total : start + chunkSize;
      final r = await runChunk(start, end, baseC, baseS, baseF);
      baseC = r.i('created');
      baseS = r.i('skipped');
      baseF = r.i('failed');
      for (final fi in r.listInts('failedIndexes')) {
        failedAll.add(mapFailed(fi, start));
      }
      err = r.error;
      stopped = r.stopped;
      if (stopped) break;
    }
    sw.stop();
    final elapsed = sw.elapsedMilliseconds;
    return (
      created: baseC,
      skipped: baseS,
      failed: baseF,
      failedIndexes: failedAll,
      error: err,
      stopped: stopped,
      elapsedMs: elapsed,
      rate: elapsed > 0 ? baseC * 1000.0 / elapsed : 0.0
    );
  }

  void _finishCreateOp(dynamic res) {
    _setOp(op.value.copy(
      phase: res.error != null ? OpPhase.error : (res.stopped ? OpPhase.stopped : OpPhase.done),
      created: res.created,
      skipped: res.skipped,
      failed: res.failed,
      processed: res.created + res.skipped + res.failed,
      rate: res.rate,
      instantRate: 0,
      elapsedMs: res.elapsedMs,
      message: res.error ?? '',
      failedIndexes: res.failedIndexes,
    ));
  }

  /// Create from an explicit imported list ( chunked at 2000 per native call).
  Future<void> runCreateFromList(List<String> numbers, List<String> names) async {
    if (op.value.running || numbers.isEmpty) return;
    _retryMode = 'list';
    _retryNumbers = List<String>.of(numbers);
    _retryNames = List<String>.of(names);
    _retryPhone = '';
    _retryName = '';
    _setOp(OpState(kind: OpKind.create, phase: OpPhase.running, total: numbers.length, startedAtMs: DateTime.now().millisecondsSinceEpoch));
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      final res = await _runChunkedCreate(
        total: numbers.length,
        chunkSize: 2000,
        runChunk: (s, e, bC, bS, bF) => Bridge.createFromList(
          numbers: numbers.sublist(s, e),
          names: names.sublist(s, e),
          batchId: 'xart_${DateTime.now().microsecondsSinceEpoch}_$s',
          skipNameRow: ultraFast,
          seqTotal: numbers.length,
          baseCreated: bC,
          baseSkipped: bS,
          baseFailed: bF,
        ),
        mapFailed: (fi, s) => fi + s,
      );
      _finishCreateOp(res);
      buzz(true);
    } on PlatformException catch (e) {
      _setOp(op.value.copy(phase: OpPhase.error, message: e.code == 'permission' ? 'perm' : (e.message ?? '')));
    } catch (e) {
      _setOp(op.value.copy(phase: OpPhase.error, message: '$e'));
    }
    refreshCount();
  }

  /// Re-runs only the indexes that failed in the last create (range or list mode).
  Future<void> retryFailed() async {
    final prev = op.value;
    if (prev.running || prev.kind != OpKind.create || prev.failedIndexes.isEmpty) return;
    final targets = List<int>.of(prev.failedIndexes);
    _setOp(OpState(kind: OpKind.create, phase: OpPhase.running, total: targets.length, startedAtMs: DateTime.now().millisecondsSinceEpoch));
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      final dynamic res;
      if (_retryMode == 'list') {
        final subNumbers = [for (final p in targets) _retryNumbers[p]];
        final subNames = [for (final p in targets) (_retryNames.length > p ? _retryNames[p] : '')];
        res = await _runChunkedCreate(
          total: targets.length,
          chunkSize: 2000,
          runChunk: (s, e, bC, bS, bF) => Bridge.createFromList(
            numbers: subNumbers.sublist(s, e),
            names: subNames.sublist(s, e),
            batchId: 'xart_retry_${DateTime.now().microsecondsSinceEpoch}_$s',
            skipNameRow: ultraFast,
            seqTotal: targets.length,
            baseCreated: bC,
            baseSkipped: bS,
            baseFailed: bF,
          ),
          mapFailed: (fi, s) => targets[s + fi],
        );
      } else {
        res = await _runChunkedCreate(
          total: targets.length,
          chunkSize: 5000,
          runChunk: (s, e, bC, bS, bF) => Bridge.createIndexes(
            phone: _retryPhone,
            name: _retryName,
            indexes: targets.sublist(s, e),
            batchId: 'xart_retry_${DateTime.now().microsecondsSinceEpoch}_$s',
            skipNameRow: ultraFast,
            seqTotal: targets.length,
            baseCreated: bC,
            baseSkipped: bS,
            baseFailed: bF,
          ),
          mapFailed: (fi, s) => fi,
        );
      }
      _finishCreateOp(res);
      buzz(true);
    } on PlatformException catch (e) {
      _setOp(op.value.copy(phase: OpPhase.error, message: e.code == 'permission' ? 'perm' : (e.message ?? '')));
    } catch (e) {
      _setOp(op.value.copy(phase: OpPhase.error, message: '$e'));
    }
    refreshCount();
  }

  Future<void> stop() async {
    if (!op.value.running) return;
    await Bridge.stop();
  }

  void clearOp() => _setOp(const OpState());
}

final AppState app = AppState();
