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
  final int total, processed, created, skipped, failed, deleted;
  final double rate;
  final String message;
  const OpState({this.kind = OpKind.none, this.phase = OpPhase.idle, this.total = 0, this.processed = 0, this.created = 0, this.skipped = 0, this.failed = 0, this.deleted = 0, this.rate = 0, this.message = ''});
  bool get running => phase == OpPhase.running;
  OpState copy({OpKind? kind, OpPhase? phase, int? total, int? processed, int? created, int? skipped, int? failed, int? deleted, double? rate, String? message}) => OpState(
        kind: kind ?? this.kind, phase: phase ?? this.phase, total: total ?? this.total, processed: processed ?? this.processed, created: created ?? this.created,
        skipped: skipped ?? this.skipped, failed: failed ?? this.failed, deleted: deleted ?? this.deleted, rate: rate ?? this.rate, message: message ?? this.message);
}

class OperationRecord {
  final String id, kind, startedAt, from, to, name, status;
  final int requested, completed, skipped, failed;
  const OperationRecord({required this.id, required this.kind, required this.startedAt, required this.from, required this.to, required this.name, required this.status, required this.requested, this.completed = 0, this.skipped = 0, this.failed = 0});

  OperationRecord copy({String? status, int? requested, int? completed, int? skipped, int? failed}) => OperationRecord(
        id: id, kind: kind, startedAt: startedAt, from: from, to: to, name: name, status: status ?? this.status,
        requested: requested ?? this.requested, completed: completed ?? this.completed, skipped: skipped ?? this.skipped, failed: failed ?? this.failed);

  Map<String, Object?> toJson() => {'id': id, 'kind': kind, 'startedAt': startedAt, 'from': from, 'to': to, 'name': name, 'status': status, 'requested': requested, 'completed': completed, 'skipped': skipped, 'failed': failed};
  factory OperationRecord.fromJson(Map<String, dynamic> j) => OperationRecord(
        id: '${j['id'] ?? ''}', kind: '${j['kind'] ?? 'create'}', startedAt: '${j['startedAt'] ?? ''}', from: '${j['from'] ?? ''}', to: '${j['to'] ?? ''}',
        name: '${j['name'] ?? ''}', status: '${j['status'] ?? 'done'}', requested: (j['requested'] as num?)?.toInt() ?? 0,
        completed: (j['completed'] as num?)?.toInt() ?? 0, skipped: (j['skipped'] as num?)?.toInt() ?? 0, failed: (j['failed'] as num?)?.toInt() ?? 0);
}

class AppState extends ChangeNotifier {
  final ValueNotifier<String> langN = ValueNotifier<String>('en');
  final ValueNotifier<OpState> op = ValueNotifier<OpState>(const OpState());
  final ValueNotifier<int> deviceCount = ValueNotifier<int>(-1); // -1 = unknown yet
  final ValueNotifier<List<OperationRecord>> history = ValueNotifier<List<OperationRecord>>(<OperationRecord>[]);
  Future<void> _historyWrite = Future<void>.value();
  String lang = 'en';
  double glass = 0.9;
  int themeIdx = 0;
  bool lite = false;
  bool haptics = true;
  bool confirmCreate = true;
  String lastPhone = '', lastName = '', lastCount = '10000';
  bool booted = false;

  Future<void> boot() async {
    final p = await SharedPreferences.getInstance();
    lang = p.getString('lang') ?? 'en';
    glass = p.getDouble('transp') ?? 0.9;
    themeIdx = p.getInt('theme') ?? 0;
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
      op.value = o.copy(created: (d['created'] as num?)?.toInt(), skipped: (d['skipped'] as num?)?.toInt(), failed: (d['failed'] as num?)?.toInt(), processed: (d['processed'] as num?)?.toInt(), rate: (d['rate'] as num?)?.toDouble());
    } else if (e == 'deleteProgress') {
      op.value = o.copy(deleted: (d['done'] as num?)?.toInt(), processed: (d['done'] as num?)?.toInt(), total: (d['total'] as num?)?.toInt(), rate: (d['rate'] as num?)?.toDouble());
    }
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
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final record = OperationRecord(id: id, kind: 'create', startedAt: DateTime.now().toIso8601String(), from: phone, to: phoneAt(phone, count - 1) ?? phone, name: name, status: 'running', requested: count);
    op.value = OpState(kind: OpKind.create, phase: OpPhase.running, total: count);
    unawaited(_putHistory(record));
    var finalRecord = record;
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      final r = await Bridge.create(phone: phone, name: name, count: count, batchId: 'xart_$id', allowDuplicates: allowDuplicates);
      final phase = r.error != null ? OpPhase.error : (r.stopped ? OpPhase.stopped : OpPhase.done);
      op.value = op.value.copy(phase: phase, created: r.i('created'), skipped: r.i('skipped'), failed: r.i('failed'), processed: r.i('processed'), rate: r.d('rate'), message: r.error ?? '');
      finalRecord = record.copy(status: phase.name, completed: r.i('created'), skipped: r.i('skipped'), failed: r.i('failed'));
      buzz(true);
    } on PlatformException catch (e) {
      op.value = op.value.copy(phase: OpPhase.error, message: e.code == 'permission' ? 'perm' : (e.message ?? ''));
      finalRecord = record.copy(status: 'error', failed: count);
    } catch (e) {
      op.value = op.value.copy(phase: OpPhase.error, message: '$e');
      finalRecord = record.copy(status: 'error', failed: count);
    }
    await _putHistory(finalRecord);
    refreshCount();
  }

  Future<void> runDelete({String? phone, int count = 0, required int expected}) async {
    if (op.value.running) return;
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final record = OperationRecord(id: id, kind: 'delete', startedAt: DateTime.now().toIso8601String(), from: phone ?? 'xArt', to: phone == null ? '' : (phoneAt(phone, count - 1) ?? phone), name: '', status: 'running', requested: expected);
    op.value = OpState(kind: OpKind.delete, phase: OpPhase.running, total: expected);
    unawaited(_putHistory(record));
    var finalRecord = record;
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      final r = phone == null ? await Bridge.deleteCreated() : await Bridge.deleteRange(phone, count);
      final phase = r.error != null ? OpPhase.error : (r.stopped ? OpPhase.stopped : OpPhase.done);
      op.value = op.value.copy(phase: phase, deleted: r.i('deleted'), failed: r.i('remaining'), processed: r.i('requested'), total: r.i('requested'), rate: r.d('rate'), message: r.error ?? ((r.m['method'] as String?) ?? ''));
      finalRecord = record.copy(status: phase.name, requested: r.i('requested'), completed: r.i('deleted'), failed: r.i('remaining'));
      buzz(true);
    } on PlatformException catch (e) {
      op.value = op.value.copy(phase: OpPhase.error, message: e.code == 'permission' ? 'perm' : (e.message ?? ''));
      finalRecord = record.copy(status: 'error', failed: expected);
    } catch (e) {
      op.value = op.value.copy(phase: OpPhase.error, message: '$e');
      finalRecord = record.copy(status: 'error', failed: expected);
    }
    await _putHistory(finalRecord);
    refreshCount();
  }

  Future<void> stop() async {
    if (!op.value.running) return;
    await Bridge.stop();
  }

  void clearOp() => op.value = const OpState();
}

final AppState app = AppState();
