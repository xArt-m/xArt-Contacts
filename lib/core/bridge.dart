import 'package:flutter/services.dart';
import 'gen.dart';

class OpResult {
  final Map<String, dynamic> m;
  OpResult(this.m);
  int i(String k) => (m[k] as num?)?.toInt() ?? 0;
  double d(String k) => (m[k] as num?)?.toDouble() ?? 0;
  bool get stopped => m['stopped'] == true;
  String? get error => (m['error'] as String?)?.isEmpty ?? true ? null : m['error'] as String;
}

/// Native contact engine (Kotlin). Progress events arrive through one permanent handler.
class Bridge {
  static const MethodChannel _ch = MethodChannel('com.xart.contacts/native');
  static void Function(String event, Map<String, dynamic> data)? onEvent;

  static void init() {
    _ch.setMethodCallHandler((call) async {
      if (call.arguments is Map) onEvent?.call(call.method, Map<String, dynamic>.from(call.arguments as Map));
      return null;
    });
  }

  static Future<bool> permissions() async => await _ch.invokeMethod<bool>('requestPermissions') ?? false;

  /// Starts one native run with one MethodChannel call. The interactive path is
  /// fixed to 50-contact batches and one Provider writer; logical ranges remain 20.
  static Future<OpResult> create({
    required String phone,
    required String name,
    required int count,
    required String batchId,
    bool allowDuplicates = false,
    int engines = kEngineCount,
    int writers = 0,
    int batchSize = kDefaultBatchSize,
    bool resume = false,
    bool detailedEvents = false,
  }) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('createContacts', {
      'startPhone': phone,
      'baseName': name,
      'count': count,
      'batchId': batchId,
      'allowDuplicates': allowDuplicates,
      'engines': engines,
      'writers': writers,
      'batchSize': batchSize,
      'resume': resume,
      'detailedEvents': detailedEvents,
    });
    return OpResult(r ?? <String, dynamic>{});
  }

  static Future<void> pause() async => _ch.invokeMethod<bool>('pauseCreation');

  static Future<void> resumeRun() async => _ch.invokeMethod<bool>('resumeCreation');

  /// Saved (interrupted) run parameters, or empty when there is nothing to resume.
  static Future<Map<String, dynamic>> runState() async {
    final r = await _ch.invokeMapMethod<String, dynamic>('getRunState');
    return r ?? <String, dynamic>{};
  }

  static Future<void> clearRunState() async => _ch.invokeMethod<bool>('clearRunState');

  /// Runs the mandatory benchmark sizes (create → verify → delete) and returns rows + text report.
  static Future<({List<Map<String, dynamic>> rows, String report})> benchmark({
    required String phone,
    required String name,
    required List<int> sizes,
    bool allowDuplicates = false,
    int writers = 0,
    int batchSize = kDefaultBatchSize,
    List<int> writerCounts = const [],
    List<int> batchSizes = const [],
  }) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('benchmark', {
      'startPhone': phone,
      'baseName': name,
      'sizes': sizes,
      'allowDuplicates': allowDuplicates,
      'writers': writers,
      'batchSize': batchSize,
      'writerCounts': writerCounts,
      'batchSizes': batchSizes,
    });
    final raw = (r?['rows'] as List?) ?? const [];
    final rows = <Map<String, dynamic>>[];
    for (final e in raw) {
      if (e is Map) rows.add(Map<String, dynamic>.from(e));
    }
    return (rows: rows, report: '${r?['report'] ?? ''}');
  }

  /// How many of the numbers start..start+count-1 already exist on the device (+ up to 5 samples).
  static Future<({int duplicates, List<String> samples})> previewCreate(String phone, int count) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('previewCreate', {'startPhone': phone, 'count': count});
    final s = (r?['samples'] as List?)?.map((e) => '$e').toList() ?? <String>[];
    return (duplicates: (r?['duplicates'] as num?)?.toInt() ?? 0, samples: s);
  }

  /// Numbers created by this app that are still on the device.
  static Future<({int total, List<({String number, String name})> items})> listCreated() async {
    final r = await _ch.invokeMapMethod<String, dynamic>('listCreated');
    final raw = (r?['items'] as List?) ?? const [];
    final items = <({String number, String name})>[];
    for (final e in raw) {
      if (e is Map) items.add((number: '${e['n'] ?? ''}', name: '${e['d'] ?? ''}'));
    }
    return (total: (r?['total'] as num?)?.toInt() ?? items.length, items: items);
  }

  static Future<void> openAppSettings() async {
    try {
      await _ch.invokeMethod('openAppSettings');
    } catch (_) {}
  }

  static Future<void> stop() async => _ch.invokeMethod<bool>('stopCreation');

  static Future<int> countCreated() async {
    final r = await _ch.invokeMapMethod<String, dynamic>('countCreated');
    return (r?['count'] as num?)?.toInt() ?? 0;
  }

  static Future<OpResult> deleteCreated() async => OpResult(await _ch.invokeMapMethod<String, dynamic>('deleteCreated') ?? <String, dynamic>{});

  static Future<int> previewRange(String phone, int count) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('previewRange', {'startPhone': phone, 'count': count});
    return (r?['count'] as num?)?.toInt() ?? 0;
  }

  static Future<OpResult> deleteRange(String phone, int count) async =>
      OpResult(await _ch.invokeMapMethod<String, dynamic>('deleteRange', {'startPhone': phone, 'count': count}) ?? <String, dynamic>{});

  static Future<void> openSupport() async {
    try {
      await _ch.invokeMethod('openSupport');
    } catch (_) {}
  }
}
