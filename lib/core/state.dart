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
  final double rate;
  final String message;
  const OpState({this.kind = OpKind.none, this.phase = OpPhase.idle, this.total = 0, this.processed = 0, this.created = 0, this.skipped = 0, this.failed = 0, this.deleted = 0, this.rate = 0, this.message = ''});
  bool get running => phase == OpPhase.running;
  OpState copy({OpKind? kind, OpPhase? phase, int? total, int? processed, int? created, int? skipped, int? failed, int? deleted, double? rate, String? message}) => OpState(
        kind: kind ?? this.kind, phase: phase ?? this.phase, total: total ?? this.total, processed: processed ?? this.processed, created: created ?? this.created,
        skipped: skipped ?? this.skipped, failed: failed ?? this.failed, deleted: deleted ?? this.deleted, rate: rate ?? this.rate, message: message ?? this.message);
}

class AppState extends ChangeNotifier {
  final ValueNotifier<String> langN = ValueNotifier<String>('fa');
  final ValueNotifier<OpState> op = ValueNotifier<OpState>(const OpState());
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
    final o = op.value;
    if (!o.running) return;
    if (e == 'creationProgress') {
      op.value = o.copy(created: (d['created'] as num?)?.toInt(), skipped: (d['skipped'] as num?)?.toInt(), failed: (d['failed'] as num?)?.toInt(), processed: (d['processed'] as num?)?.toInt(), rate: (d['rate'] as num?)?.toDouble());
    } else if (e == 'deleteProgress') {
      op.value = o.copy(deleted: (d['done'] as num?)?.toInt(), processed: (d['done'] as num?)?.toInt(), total: (d['total'] as num?)?.toInt(), rate: (d['rate'] as num?)?.toDouble());
    }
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
    op.value = OpState(kind: OpKind.create, phase: OpPhase.running, total: count);
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      final r = await Bridge.create(phone: phone, name: name, count: count, batchId: 'xart_${DateTime.now().microsecondsSinceEpoch}', allowDuplicates: allowDuplicates);
      op.value = op.value.copy(
        phase: r.error != null ? OpPhase.error : (r.stopped ? OpPhase.stopped : OpPhase.done),
        created: r.i('created'), skipped: r.i('skipped'), failed: r.i('failed'), processed: r.i('processed'), rate: r.d('rate'), message: r.error ?? '',
      );
      buzz(true);
    } on PlatformException catch (e) {
      op.value = op.value.copy(phase: OpPhase.error, message: e.code == 'permission' ? 'perm' : (e.message ?? ''));
    } catch (e) {
      op.value = op.value.copy(phase: OpPhase.error, message: '$e');
    }
    refreshCount();
  }

  Future<void> runDelete({String? phone, int count = 0, required int expected}) async {
    if (op.value.running) return;
    op.value = OpState(kind: OpKind.delete, phase: OpPhase.running, total: expected);
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      final r = phone == null ? await Bridge.deleteCreated() : await Bridge.deleteRange(phone, count);
      op.value = op.value.copy(
        phase: r.error != null ? OpPhase.error : (r.stopped ? OpPhase.stopped : OpPhase.done),
        deleted: r.i('deleted'), failed: r.i('remaining'), processed: r.i('requested'), total: r.i('requested'), rate: r.d('rate'), message: r.error ?? ((r.m['method'] as String?) ?? ''),
      );
      buzz(true);
    } on PlatformException catch (e) {
      op.value = op.value.copy(phase: OpPhase.error, message: e.code == 'permission' ? 'perm' : (e.message ?? ''));
    } catch (e) {
      op.value = op.value.copy(phase: OpPhase.error, message: '$e');
    }
    refreshCount();
  }

  Future<void> stop() async {
    if (!op.value.running) return;
    await Bridge.stop();
  }

  void clearOp() => op.value = const OpState();
}

final AppState app = AppState();
