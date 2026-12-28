import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'bridge.dart';
import 'i18n.dart';
import 'theme.dart';

enum OpKind { none, create, delete }
enum OpPhase { idle, running, done, stopped, error }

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
      this.message = ''});
  bool get running => phase == OpPhase.running;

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
          String? message}) =>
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

class AppState extends ChangeNotifier {
  final ValueNotifier<String> langN = ValueNotifier<String>('fa');
  final ValueNotifier<OpState> op = ValueNotifier<OpState>(const OpState());

  /// True only while an operation runs. Pages listen to this for form/button state
  /// so per-contact [op] events never rebuild the whole page — only the live
  /// panel and the capsule (which listen to [op] directly) update, once per event.
  final ValueNotifier<bool> runningN = ValueNotifier<bool>(false);

  void _setOp(OpState v) {
    op.value = v;
    final r = v.running;
    if (runningN.value != r) runningN.value = r;
  }
  final ValueNotifier<int> deviceCount = ValueNotifier<int>(-1); // -1 = unknown yet
  String lang = 'fa';
  double glass = 0.5;
  int themeIdx = 0;
  bool lite = false;
  bool haptics = true;
  bool confirmCreate = true;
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
      final r = await Bridge.create(phone: phone, name: name, count: count, batchId: 'xart_${DateTime.now().microsecondsSinceEpoch}', allowDuplicates: allowDuplicates);
      _setOp(op.value.copy(
        phase: r.error != null ? OpPhase.error : (r.stopped ? OpPhase.stopped : OpPhase.done),
        created: r.i('created'), skipped: r.i('skipped'), failed: r.i('failed'), processed: r.i('processed'), rate: r.d('rate'), instantRate: r.d('instantRate'), elapsedMs: r.i('elapsedMs'), message: r.error ?? '',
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
        deleted: r.i('deleted'), failed: r.i('remaining'), processed: r.i('requested'), total: r.i('requested'), rate: r.d('rate'), instantRate: r.d('instantRate'), elapsedMs: r.i('elapsedMs'), message: r.error ?? ((r.m['method'] as String?) ?? ''),
      ));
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
