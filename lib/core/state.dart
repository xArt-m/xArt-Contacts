import 'dart:async';
import 'dart:convert';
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

class OperationRecord {
  final String id, kind, startedAt, from, to, name, status;
  final int requested, completed, skipped, failed, duplicate, unknown, pending;
  const OperationRecord({required this.id, required this.kind, required this.startedAt, required this.from, required this.to, required this.name, required this.status, required this.requested, this.completed = 0, this.skipped = 0, this.failed = 0, this.duplicate = 0, this.unknown = 0, this.pending = 0});

  OperationRecord copy({String? status, int? requested, int? completed, int? skipped, int? failed, int? duplicate, int? unknown, int? pending}) => OperationRecord(
        id: id, kind: kind, startedAt: startedAt, from: from, to: to, name: name, status: status ?? this.status,
        requested: requested ?? this.requested, completed: completed ?? this.completed, skipped: skipped ?? this.skipped, failed: failed ?? this.failed, duplicate: duplicate ?? this.duplicate, unknown: unknown ?? this.unknown, pending: pending ?? this.pending);

  Map<String, Object?> toJson() => {'id': id, 'kind': kind, 'startedAt': startedAt, 'from': from, 'to': to, 'name': name, 'status': status, 'requested': requested, 'completed': completed, 'skipped': skipped, 'failed': failed, 'duplicate': duplicate, 'unknown': unknown, 'pending': pending};
  factory OperationRecord.fromJson(Map<String, dynamic> j) => OperationRecord(
        id: '${j['id'] ?? ''}', kind: '${j['kind'] ?? 'create'}', startedAt: '${j['startedAt'] ?? ''}', from: '${j['from'] ?? ''}', to: '${j['to'] ?? ''}',
        name: '${j['name'] ?? ''}', status: '${j['status'] ?? 'done'}', requested: (j['requested'] as num?)?.toInt() ?? 0,
        completed: (j['completed'] as num?)?.toInt() ?? 0, skipped: (j['skipped'] as num?)?.toInt() ?? 0, failed: (j['failed'] as num?)?.toInt() ?? 0, duplicate: (j['duplicate'] as num?)?.toInt() ?? 0, unknown: (j['unknown'] as num?)?.toInt() ?? 0, pending: (j['pending'] as num?)?.toInt() ?? 0);
}

class AppState extends ChangeNotifier {
  final ValueNotifier<String> langN = ValueNotifier<String>('en');
  final ValueNotifier<OpState> op = ValueNotifier<OpState>(const OpState());
  final ValueNotifier<int> deviceCount = ValueNotifier<int>(-1); // -1 = unknown yet
  final ValueNotifier<List<OperationRecord>> history = ValueNotifier<List<OperationRecord>>(<OperationRecord>[]);
  Future<void> _historyWrite = Future<void>.value();
  Stopwatch? _operationClock;
  Timer? _elapsedTicker;
  String lang = 'en';
  double glass = 0.35;
  int themeIdx = 0;
  int batchSize = 200;
  bool lite = false;
  bool haptics = true;
  bool confirmCreate = true;
  String lastPhone = '', lastName = '', lastCount = '10000';
  bool booted = false;

  Future<void> boot() async {
    final p = await SharedPreferences.getInstance();
    lang = p.getString('lang') ?? 'en';
    glass = p.getDouble('transp') ?? 0.35;
    themeIdx = p.getInt('theme') ?? 0;
    batchSize = (p.getInt('batchSize') ?? 200).clamp(1, 500).toInt();
    lite = p.getBool('lite') ?? false;
    haptics = p.getBool('haptics') ?? true;
    confirmCreate = p.getBool('confirmCreate') ?? true;
    lastPhone = p.getString('lastPhone') ?? '';
    lastName = p.getString('lastName') ?? '';
    lastCount = p.getString('lastCount') ?? '10000';
    try {
      final rawHistory = p.getString('operationHistory');
      if (rawHistory != null) {
        final decoded = jsonDecode(rawHistory) as List;
        history.value = decoded.whereType<Map>().map((e) {
          final record = OperationRecord.fromJson(Map<String, dynamic>.from(e));
          return record.status == 'running' ? record.copy(status: 'stopped') : record;
        }).toList();
      }
    } catch (_) {
      history.value = <OperationRecord>[];
    }
    L10n.lang = lang;
    langN.value = lang;
    GlassCfg.level.value = glass;
    GlassCfg.lite.value = lite;
    ThemeCfg.index.value = themeIdx;
    await _saveHistory();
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

  Future<void> _saveHistory() {
    final snapshot = jsonEncode(history.value.map((e) => e.toJson()).toList());
    _historyWrite = _historyWrite.then((_) async {
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString('operationHistory', snapshot);
      } catch (_) {
        // History persistence must never block contact operations.
      }
    });
    return _historyWrite;
  }

  Future<void> _putHistory(OperationRecord record) async {
    final next = <OperationRecord>[record, ...history.value.where((e) => e.id != record.id)].take(250).toList();
    history.value = next;
    await _saveHistory();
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

  Future<void> setBatchSize(int value) async {
    batchSize = value.clamp(1, 500).toInt();
    notifyListeners();
    await _save('batchSize', batchSize);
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
  Future<OpResult?> runCreate(String phone, String name, int count, {bool allowDuplicates = false, List<Map<String, Object?>> historicalRanges = const [], List<Map<String, Object?>>? contacts, int? batchSizeOverride}) async {
    if (op.value.running) return null;
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final lastPhone = contacts == null || contacts.isEmpty ? (phoneAt(phone, count - 1) ?? phone) : '${contacts.last['phone'] ?? phone}';
    final record = OperationRecord(id: id, kind: 'create', startedAt: DateTime.now().toIso8601String(), from: phone, to: lastPhone, name: name, status: 'running', requested: count, pending: count);
    op.value = OpState(kind: OpKind.create, phase: OpPhase.running, total: count, pending: count, remaining: count);
    _startOperationClock();
    unawaited(_putHistory(record));
    var finalRecord = record;
    OpResult? operationResult;
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      final effectiveBatchSize = batchSizeOverride ?? batchSize;
      final r = contacts == null
          ? await Bridge.create(phone: phone, name: name, count: count, batchId: 'xart_$id', allowDuplicates: allowDuplicates, batchSize: effectiveBatchSize, historicalRanges: historicalRanges)
          : await Bridge.createList(contacts: contacts, batchId: 'xart_$id', allowDuplicates: allowDuplicates, batchSize: effectiveBatchSize, historicalRanges: historicalRanges);
      operationResult = r;
      final phase = r.error != null ? OpPhase.error : (r.stopped ? OpPhase.stopped : OpPhase.done);
      final elapsedMs = _stopOperationClock();
      op.value = op.value.copy(phase: phase, created: r.i('created'), skipped: r.i('skipped'), failed: r.i('failed'), unknown: r.i('unknown'), duplicate: r.i('duplicate'), processed: r.i('processed'), pending: r.i('pending'), remaining: r.i('remaining'), elapsedMs: r.i('elapsedMs') > 0 ? r.i('elapsedMs') : elapsedMs, rate: r.d('rate'), currentRate: r.d('currentRate'), message: r.error ?? '');
      finalRecord = record.copy(status: phase.name, completed: r.i('created'), skipped: r.i('skipped'), failed: r.i('failed'), duplicate: r.i('duplicate'), unknown: r.i('unknown'), pending: r.i('pending'));
      buzz(true);
    } on PlatformException catch (e) {
      final elapsedMs = _stopOperationClock();
      op.value = op.value.copy(phase: OpPhase.error, pending: (count - op.value.processed).clamp(0, count).toInt(), remaining: (count - op.value.processed).clamp(0, count).toInt(), elapsedMs: elapsedMs, message: e.code == 'permission' ? 'perm' : (e.message ?? ''));
      finalRecord = record.copy(status: 'error', completed: op.value.created, skipped: op.value.skipped, failed: op.value.failed, duplicate: op.value.duplicate, unknown: op.value.unknown, pending: op.value.pending);
    } catch (e) {
      final elapsedMs = _stopOperationClock();
      op.value = op.value.copy(phase: OpPhase.error, pending: (count - op.value.processed).clamp(0, count).toInt(), remaining: (count - op.value.processed).clamp(0, count).toInt(), elapsedMs: elapsedMs, message: '$e');
      finalRecord = record.copy(status: 'error', completed: op.value.created, skipped: op.value.skipped, failed: op.value.failed, duplicate: op.value.duplicate, unknown: op.value.unknown, pending: op.value.pending);
    }
    await _putHistory(finalRecord);
    refreshCount();
    return operationResult;
  }

  Future<OpResult?> runDelete({String? phone, int count = 0, required int expected, List<int>? dataIds}) async {
    if (op.value.running) return null;
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final record = OperationRecord(id: id, kind: 'delete', startedAt: DateTime.now().toIso8601String(), from: phone ?? (dataIds == null ? 'xArt' : 'selected'), to: phone == null ? '' : (phoneAt(phone, count - 1) ?? phone), name: '', status: 'running', requested: expected, pending: expected);
    op.value = OpState(kind: OpKind.delete, phase: OpPhase.running, total: expected, pending: expected, remaining: expected);
    _startOperationClock();
    unawaited(_putHistory(record));
    var finalRecord = record;
    OpResult? operationResult;
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      final r = dataIds != null
          ? await Bridge.deletePhoneRows(dataIds)
          : phone == null
              ? await Bridge.deleteCreated()
              : await Bridge.deleteRange(phone, count);
      operationResult = r;
      final phase = r.error != null ? OpPhase.error : (r.stopped ? OpPhase.stopped : OpPhase.done);
      final elapsedMs = _stopOperationClock();
      final deleted = r.i('deleted');
      final failed = r.i('failed');
      final unknown = r.i('unknown');
      final pending = r.i('pending');
      op.value = op.value.copy(phase: phase, deleted: deleted, failed: failed, unknown: unknown, processed: deleted + failed + unknown, total: r.i('requested'), pending: pending, remaining: r.i('remaining'), elapsedMs: r.i('elapsedMs') > 0 ? r.i('elapsedMs') : elapsedMs, rate: r.d('rate'), currentRate: r.d('currentRate'), message: r.error ?? ((r.m['method'] as String?) ?? ''));
      finalRecord = record.copy(status: phase.name, requested: r.i('requested'), completed: deleted, failed: failed, unknown: unknown, pending: pending);
      buzz(true);
    } on PlatformException catch (e) {
      final elapsedMs = _stopOperationClock();
      op.value = op.value.copy(phase: OpPhase.error, elapsedMs: elapsedMs, message: e.code == 'permission' ? 'perm' : (e.message ?? ''));
      finalRecord = record.copy(status: 'error', completed: op.value.deleted, failed: op.value.failed, unknown: op.value.unknown, pending: op.value.pending);
    } catch (e) {
      final elapsedMs = _stopOperationClock();
      op.value = op.value.copy(phase: OpPhase.error, elapsedMs: elapsedMs, message: '$e');
      finalRecord = record.copy(status: 'error', completed: op.value.deleted, failed: op.value.failed, unknown: op.value.unknown, pending: op.value.pending);
    }
    await _putHistory(finalRecord);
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
