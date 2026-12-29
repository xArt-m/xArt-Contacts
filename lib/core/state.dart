import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'bridge.dart';
import 'gen.dart';
import 'i18n.dart';
import 'theme.dart';

enum OpKind { none, create, delete }
enum OpPhase { idle, running, done, stopped, error }

/// One logical engine's live snapshot (mirrors the Kotlin `EngineState`).
class EngineUi {
  final int id, start, end, created, skipped, failed, unknown, processed;
  final String status;
  final String error;
  final double rate;
  const EngineUi({
    required this.id,
    required this.start,
    required this.end,
    required this.created,
    required this.skipped,
    required this.failed,
    required this.unknown,
    required this.processed,
    required this.status,
    this.error = '',
    required this.rate,
  });

  int get size => end - start;
  int get remaining => (size - processed).clamp(0, size);
  double get frac => size <= 0 ? 1.0 : (processed / size).clamp(0.0, 1.0);

  factory EngineUi.fromMap(Map<String, dynamic> m) => EngineUi(
        id: (m['id'] as num?)?.toInt() ?? 0,
        start: (m['start'] as num?)?.toInt() ?? 0,
        end: (m['end'] as num?)?.toInt() ?? 0,
        created: (m['created'] as num?)?.toInt() ?? 0,
        skipped: (m['skipped'] as num?)?.toInt() ?? 0,
        failed: (m['failed'] as num?)?.toInt() ?? 0,
        unknown: (m['unknown'] as num?)?.toInt() ?? 0,
        processed: (m['processed'] as num?)?.toInt() ?? 0,
        status: '${m['status'] ?? 'IDLE'}',
        error: '${m['error'] ?? ''}',
        rate: (m['rate'] as num?)?.toDouble() ?? 0,
      );
}

List<EngineUi> parseEngines(dynamic raw) {
  final out = <EngineUi>[];
  if (raw is List) {
    for (final e in raw) {
      if (e is Map) out.add(EngineUi.fromMap(Map<String, dynamic>.from(e)));
    }
  }
  out.sort((a, b) => a.id.compareTo(b.id));
  return out;
}

/// Snapshot of the running / last operation. The capsule and pages listen to [AppState.op].
class OpState {
  final OpKind kind;
  final OpPhase phase;
  final int total, processed, created, skipped, failed, unknown, deleted, verified, writers, batchSize;
  final int completedBatches, totalBatches;
  final double rate, partitionMs, prepMs, gateMs, totalMs, elapsedMs;
  final bool paused;
  final List<EngineUi> engines;
  final String message;
  const OpState({
    this.kind = OpKind.none,
    this.phase = OpPhase.idle,
    this.total = 0,
    this.processed = 0,
    this.created = 0,
    this.skipped = 0,
    this.failed = 0,
    this.unknown = 0,
    this.deleted = 0,
    this.verified = -1,
    this.writers = 0,
    this.batchSize = 0,
    this.completedBatches = 0,
    this.totalBatches = 0,
    this.rate = 0,
    this.partitionMs = 0,
    this.prepMs = 0,
    this.gateMs = 0,
    this.totalMs = 0,
    this.elapsedMs = 0,
    this.paused = false,
    this.engines = const [],
    this.message = '',
  });
  bool get running => phase == OpPhase.running;
  int get remaining => (total - processed).clamp(0, total < 0 ? 0 : total);
  double get avgRate => totalMs > 0 ? created * 1000.0 / totalMs : rate;
  double get etaSec {
    if (!running || rate <= 0 || remaining <= 0) return 0;
    return remaining / rate;
  }

  OpState copy({
    OpKind? kind,
    OpPhase? phase,
    int? total,
    int? processed,
    int? created,
    int? skipped,
    int? failed,
    int? unknown,
    int? deleted,
    int? verified,
    int? writers,
    int? batchSize,
    int? completedBatches,
    int? totalBatches,
    double? rate,
    double? partitionMs,
    double? prepMs,
    double? gateMs,
    double? totalMs,
    double? elapsedMs,
    bool? paused,
    List<EngineUi>? engines,
    String? message,
  }) =>
      OpState(
        kind: kind ?? this.kind,
        phase: phase ?? this.phase,
        total: total ?? this.total,
        processed: processed ?? this.processed,
        created: created ?? this.created,
        skipped: skipped ?? this.skipped,
        failed: failed ?? this.failed,
        unknown: unknown ?? this.unknown,
        deleted: deleted ?? this.deleted,
        verified: verified ?? this.verified,
        writers: writers ?? this.writers,
        batchSize: batchSize ?? this.batchSize,
        completedBatches: completedBatches ?? this.completedBatches,
        totalBatches: totalBatches ?? this.totalBatches,
        rate: rate ?? this.rate,
        partitionMs: partitionMs ?? this.partitionMs,
        prepMs: prepMs ?? this.prepMs,
        gateMs: gateMs ?? this.gateMs,
        totalMs: totalMs ?? this.totalMs,
        elapsedMs: elapsedMs ?? this.elapsedMs,
        paused: paused ?? this.paused,
        engines: engines ?? this.engines,
        message: message ?? this.message,
      );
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
      op.value = o.copy(
        created: (d['created'] as num?)?.toInt(),
        skipped: (d['skipped'] as num?)?.toInt(),
        failed: (d['failed'] as num?)?.toInt(),
        unknown: (d['unknown'] as num?)?.toInt(),
        processed: (d['processed'] as num?)?.toInt(),
        rate: (d['rate'] as num?)?.toDouble(),
        elapsedMs: (d['elapsedMs'] as num?)?.toDouble(),
        paused: d['paused'] == true,
        writers: (d['writers'] as num?)?.toInt(),
        batchSize: (d['batchSize'] as num?)?.toInt(),
        completedBatches: (d['completedBatches'] as num?)?.toInt(),
        totalBatches: (d['totalBatches'] as num?)?.toInt(),
        engines: parseEngines(d['engines']),
      );
    } else if (e == 'contactResult') {
      // Optional detailed mode: every event carries the exact global counters
      // after one Provider-confirmed contact resolution.
      final engineId = (d['engineId'] as num?)?.toInt();
      final rawEngine = d['engine'];
      final engines = o.engines.toList();
      if (engineId != null && rawEngine is Map) {
        final updated = EngineUi.fromMap(Map<String, dynamic>.from(rawEngine));
        final index = engines.indexWhere((x) => x.id == engineId);
        if (index >= 0) {
          engines[index] = updated;
        } else {
          engines.add(updated);
        }
        engines.sort((a, b) => a.id.compareTo(b.id));
      }
      op.value = o.copy(
        created: (d['created'] as num?)?.toInt(),
        skipped: (d['skipped'] as num?)?.toInt(),
        failed: (d['failed'] as num?)?.toInt(),
        unknown: (d['unknown'] as num?)?.toInt(),
        processed: (d['processed'] as num?)?.toInt(),
        engines: engines,
      );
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
  Future<void> runCreate(
    String phone,
    String name,
    int count, {
    bool allowDuplicates = false,
    int engines = kEngineCount,
    int writers = 0,
    bool resume = false,
  }) async {
    if (op.value.running) return;
    op.value = OpState(
      kind: OpKind.create,
      phase: OpPhase.running,
      total: count,
      batchSize: kDefaultBatchSize,
      totalBatches: (count + kDefaultBatchSize - 1) ~/ kDefaultBatchSize,
    );
    try {
      if (!await Bridge.permissions()) throw PlatformException(code: 'permission', message: 'perm');
      final r = await Bridge.create(
        phone: phone,
        name: name,
        count: count,
        batchId: 'xart_${DateTime.now().microsecondsSinceEpoch}',
        allowDuplicates: allowDuplicates,
        engines: engines,
        writers: writers,
        batchSize: kDefaultBatchSize,
        resume: resume,
      );
      // Never turn a partial Provider failure into a false success. Stopped is
      // kept distinct, while failed/unknown contacts remain visible as errors.
      final hardError = r.error != null || r.i('failed') > 0 || r.i('unknown') > 0;
      op.value = op.value.copy(
        phase: r.stopped ? OpPhase.stopped : (hardError ? OpPhase.error : OpPhase.done),
        created: r.i('created'),
        skipped: r.i('skipped'),
        failed: r.i('failed'),
        unknown: r.i('unknown'),
        processed: r.i('processed'),
        verified: r.i('verified'),
        writers: r.i('writers'),
        batchSize: r.i('batchSize'),
        completedBatches: r.i('completedBatches'),
        totalBatches: r.i('totalBatches'),
        rate: r.d('rate'),
        partitionMs: r.d('partitionMs'),
        prepMs: r.d('prepMs'),
        gateMs: r.d('gateMs'),
        totalMs: r.d('totalMs'),
        elapsedMs: r.d('elapsedMs'),
        engines: parseEngines(r.m['engines']),
        message: r.error ?? '',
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
        deleted: r.i('deleted'),
        failed: r.i('remaining'),
        processed: r.i('requested'),
        total: r.i('requested'),
        rate: r.d('rate'),
        message: r.error ?? ((r.m['method'] as String?) ?? ''),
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

  Future<void> pause() async {
    if (!op.value.running) return;
    await Bridge.pause();
  }

  Future<void> resumeRun() async {
    if (!op.value.running) return;
    await Bridge.resumeRun();
  }

  void clearOp() => op.value = const OpState();
}

final AppState app = AppState();
