import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'bridge.dart';
import 'gen.dart';
import 'i18n.dart';
import 'theme.dart';

enum OpKind { none, create, delete }
enum OpPhase { idle, running, done, stopped, error }

/// Snapshot of the running / last operation. The capsule and pages listen to [AppState.op].
class OpState {
  final OpKind kind;
  final OpPhase phase;
  final int total, processed, created, skipped, failed, duplicate, deleted, pending, remaining, unknown, elapsedMs;
  final bool paused;
  final double rate, currentRate;
  final String message, lastItem, lastOutcome, lastItemError;

  const OpState({
    this.kind = OpKind.none,
    this.phase = OpPhase.idle,
    this.total = 0,
    this.processed = 0,
    this.created = 0,
    this.skipped = 0,
    this.failed = 0,
    this.duplicate = 0,
    this.deleted = 0,
    this.pending = 0,
    this.remaining = 0,
    this.unknown = 0,
    this.elapsedMs = 0,
    this.paused = false,
    this.rate = 0,
    this.currentRate = 0,
    this.message = '',
    this.lastItem = '',
    this.lastOutcome = '',
    this.lastItemError = '',
  });

  bool get running => phase == OpPhase.running;

  OpState copy({
    OpKind? kind,
    OpPhase? phase,
    int? total,
    int? processed,
    int? created,
    int? skipped,
    int? failed,
    int? duplicate,
    int? deleted,
    int? pending,
    int? remaining,
    int? unknown,
    int? elapsedMs,
    bool? paused,
    double? rate,
    double? currentRate,
    String? message,
    String? lastItem,
    String? lastOutcome,
    String? lastItemError,
  }) =>
      OpState(
        kind: kind ?? this.kind,
        phase: phase ?? this.phase,
        total: total ?? this.total,
        processed: processed ?? this.processed,
        created: created ?? this.created,
        skipped: skipped ?? this.skipped,
        failed: failed ?? this.failed,
        duplicate: duplicate ?? this.duplicate,
        deleted: deleted ?? this.deleted,
        pending: pending ?? this.pending,
        remaining: remaining ?? this.remaining,
        unknown: unknown ?? this.unknown,
        elapsedMs: elapsedMs ?? this.elapsedMs,
        paused: paused ?? this.paused,
        rate: rate ?? this.rate,
        currentRate: currentRate ?? this.currentRate,
        message: message ?? this.message,
        lastItem: lastItem ?? this.lastItem,
        lastOutcome: lastOutcome ?? this.lastOutcome,
        lastItemError: lastItemError ?? this.lastItemError,
      );
}

class AppState extends ChangeNotifier {
  final ValueNotifier<String> langN = ValueNotifier<String>('en');
  final ValueNotifier<OpState> op = ValueNotifier<OpState>(const OpState());
  final ValueNotifier<int> deviceCount = ValueNotifier<int>(-1); // -1 = unknown yet
  Stopwatch? _operationClock;
  Timer? _elapsedTicker;
  String lang = 'en';
  double glass = 0.35;
  int themeIdx = 0;
  final int batchSize = 400;
  bool lite = false;
  bool haptics = true;
  String lastPhone = '', lastName = '', lastCount = '10000';
  bool booted = false;

  Future<void> boot() async {
    final p = await SharedPreferences.getInstance();
    lang = p.getString('lang') ?? 'en';
    glass = p.getDouble('transp') ?? 0.35;
    themeIdx = p.getInt('theme') ?? 0;
    lite = p.getBool('lite') ?? false;
    haptics = p.getBool('haptics') ?? true;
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
    final o = op.value;
    if (!o.running) return;
    if (e == 'creationProgress') {
      op.value = o.copy(
        total: (d['total'] as num?)?.toInt(), created: (d['created'] as num?)?.toInt(),
        skipped: (d['skipped'] as num?)?.toInt(), failed: (d['failed'] as num?)?.toInt(), unknown: (d['unknown'] as num?)?.toInt(),
        duplicate: (d['duplicate'] as num?)?.toInt(), processed: (d['processed'] as num?)?.toInt(),
        pending: (d['pending'] as num?)?.toInt(), remaining: (d['remaining'] as num?)?.toInt(), elapsedMs: (d['elapsedMs'] as num?)?.toInt(),
        rate: (d['rate'] as num?)?.toDouble(), currentRate: (d['currentRate'] as num?)?.toDouble(),
        lastItem: (d['phone'] as String?) ?? '', lastOutcome: (d['outcome'] as String?) ?? '', lastItemError: (d['itemError'] as String?) ?? '',
      );
    } else if (e == 'deleteProgress') {
      op.value = o.copy(deleted: (d['done'] as num?)?.toInt(), processed: (d['processed'] as num?)?.toInt(),
        failed: (d['failed'] as num?)?.toInt(), unknown: (d['unknown'] as num?)?.toInt(),
        total: (d['total'] as num?)?.toInt(), pending: (d['pending'] as num?)?.toInt(), remaining: (d['remaining'] as num?)?.toInt(),
        elapsedMs: (d['elapsedMs'] as num?)?.toInt(), rate: (d['rate'] as num?)?.toDouble(), currentRate: (d['currentRate'] as num?)?.toDouble(),
        lastItem: (d['phone'] as String?) ?? ((d['dataId'] ?? d['rawContactId'])?.toString() ?? ''), lastOutcome: (d['outcome'] as String?) ?? '',
        lastItemError: (d['itemError'] as String?) ?? '');
    }
  }

  void _startOperationClock() {
    _elapsedTicker?.cancel();
    _operationClock = Stopwatch()..start();
    _elapsedTicker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (op.value.running && _operationClock != null) {
        op.value = op.value.copy(elapsedMs: _operationClock!.elapsedMilliseconds);
      }
    });
  }

  int _stopOperationClock() {
    _elapsedTicker?.cancel();
    _elapsedTicker = null;
    final clock = _operationClock;
    clock?.stop();
    _operationClock = null;
    return clock?.elapsedMilliseconds ?? 0;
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
  Future<OpResult?> runCreate(
    String phone,
    String name,
    int count, {
    List<Map<String, Object?>> historicalRanges = const [],
    List<Map<String, Object?>>? contacts,
  }) async {
    if (op.value.running) return null;
    op.value = OpState(kind: OpKind.create, phase: OpPhase.running, total: count, pending: count, remaining: count);
    _startOperationClock();
    OpResult? operationResult;
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      final result = contacts == null
          ? await Bridge.create(
              phone: phone,
              name: name,
              count: count,
              batchId: DateTime.now().microsecondsSinceEpoch.toString(),
              batchSize: batchSize,
              historicalRanges: historicalRanges,
            )
          : await Bridge.createList(
              contacts: contacts,
              batchId: DateTime.now().microsecondsSinceEpoch.toString(),
              batchSize: batchSize,
              historicalRanges: historicalRanges,
            );
      operationResult = result;
      final phase = result.error != null ? OpPhase.error : (result.stopped ? OpPhase.stopped : OpPhase.done);
      final elapsedMs = _stopOperationClock();
      op.value = op.value.copy(
        phase: phase,
        created: result.i('created'),
        skipped: result.i('skipped'),
        failed: result.i('failed'),
        unknown: result.i('unknown'),
        duplicate: result.i('duplicate'),
        processed: result.i('processed'),
        pending: result.i('pending'),
        remaining: result.i('remaining'),
        elapsedMs: result.i('elapsedMs') > 0 ? result.i('elapsedMs') : elapsedMs,
        rate: result.d('rate'),
        currentRate: result.d('currentRate'),
        message: result.error ?? '',
      );
      buzz(true);
    } on PlatformException catch (error) {
      final elapsedMs = _stopOperationClock();
      final pending = (count - op.value.processed).clamp(0, count).toInt();
      op.value = op.value.copy(
        phase: OpPhase.error,
        pending: pending,
        remaining: pending,
        elapsedMs: elapsedMs,
        message: error.code == 'permission' ? 'perm' : (error.message ?? ''),
      );
    } catch (error) {
      final elapsedMs = _stopOperationClock();
      final pending = (count - op.value.processed).clamp(0, count).toInt();
      op.value = op.value.copy(phase: OpPhase.error, pending: pending, remaining: pending, elapsedMs: elapsedMs, message: '$error');
    }
    refreshCount();
    return operationResult;
  }

  Future<OpResult?> runDelete({String? phone, int count = 0, required int expected, List<int>? dataIds}) async {
    if (op.value.running) return null;
    op.value = OpState(kind: OpKind.delete, phase: OpPhase.running, total: expected, pending: expected, remaining: expected);
    _startOperationClock();
    OpResult? operationResult;
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      final result = dataIds != null
          ? await Bridge.deletePhoneRows(dataIds)
          : phone == null
              ? await Bridge.deleteCreated()
              : await Bridge.deleteRange(phone, count);
      operationResult = result;
      final phase = result.error != null ? OpPhase.error : (result.stopped ? OpPhase.stopped : OpPhase.done);
      final elapsedMs = _stopOperationClock();
      final deleted = result.i('deleted');
      final failed = result.i('failed');
      final unknown = result.i('unknown');
      final pending = result.i('pending');
      op.value = op.value.copy(
        phase: phase,
        deleted: deleted,
        failed: failed,
        unknown: unknown,
        processed: deleted + failed + unknown,
        total: result.i('requested'),
        pending: pending,
        remaining: result.i('remaining'),
        elapsedMs: result.i('elapsedMs') > 0 ? result.i('elapsedMs') : elapsedMs,
        rate: result.d('rate'),
        currentRate: result.d('currentRate'),
        message: result.error ?? ((result.m['method'] as String?) ?? ''),
      );
      buzz(true);
    } on PlatformException catch (error) {
      final elapsedMs = _stopOperationClock();
      op.value = op.value.copy(phase: OpPhase.error, elapsedMs: elapsedMs, message: error.code == 'permission' ? 'perm' : (error.message ?? ''));
    } catch (error) {
      final elapsedMs = _stopOperationClock();
      op.value = op.value.copy(phase: OpPhase.error, elapsedMs: elapsedMs, message: '$error');
    }
    refreshCount();
    return operationResult;
  }

  Future<void> stop() async {
    if (!op.value.running) return;
    await Bridge.stop();
  }

  Future<void> togglePause() async {
    if (!op.value.running) return;
    final pause = !op.value.paused;
    if (pause) {
      await Bridge.pause();
    } else {
      await Bridge.resume();
    }
    op.value = op.value.copy(paused: pause);
  }

  void clearOp() {
    _stopOperationClock();
    op.value = const OpState();
  }
}

final AppState app = AppState();
