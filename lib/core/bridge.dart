import 'package:flutter/services.dart';

class OpResult {
  final Map<String, dynamic> m;
  OpResult(this.m);
  int i(String k) => (m[k] as num?)?.toInt() ?? 0;
  List<int> listInts(String k) => ((m[k] as List?) ?? const []).map((e) => (e as num?)?.toInt() ?? 0).toList();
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

  static Future<OpResult> create({required String phone, required String name, required int count, required String batchId, bool allowDuplicates = false, bool skipNameRow = false}) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('createContacts', {'startPhone': phone, 'baseName': name, 'count': count, 'batchId': batchId, 'allowDuplicates': allowDuplicates, 'skipNameRow': skipNameRow});
    return OpResult(r ?? <String, dynamic>{});
  }

  /// Creates only the given logical indexes of the range start.. (Retry-Failed).
  /// seq*/base* chain multiple calls into one logical operation (global counters).
  static Future<OpResult> createIndexes(
      {required String phone,
      required String name,
      required List<int> indexes,
      required String batchId,
      bool allowDuplicates = false,
      bool skipNameRow = false,
      int seqTotal = 0,
      int baseCreated = 0,
      int baseSkipped = 0,
      int baseFailed = 0}) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('createContactsIdx', {
      'startPhone': phone,
      'baseName': name,
      'indexes': indexes,
      'batchId': batchId,
      'allowDuplicates': allowDuplicates,
      'skipNameRow': skipNameRow,
      'seqTotal': seqTotal,
      'baseCreated': baseCreated,
      'baseSkipped': baseSkipped,
      'baseFailed': baseFailed,
    });
    return OpResult(r ?? <String, dynamic>{});
  }

  /// Creates contacts from an explicit number/name list (Import / Retry-Failed for lists).
  static Future<OpResult> createFromList(
      {required List<String> numbers,
      required List<String> names,
      required String batchId,
      bool allowDuplicates = false,
      bool skipNameRow = false,
      int seqTotal = 0,
      int baseCreated = 0,
      int baseSkipped = 0,
      int baseFailed = 0}) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('createFromList', {
      'numbers': numbers,
      'names': names,
      'batchId': batchId,
      'allowDuplicates': allowDuplicates,
      'skipNameRow': skipNameRow,
      'seqTotal': seqTotal,
      'baseCreated': baseCreated,
      'baseSkipped': baseSkipped,
      'baseFailed': baseFailed,
    });
    return OpResult(r ?? <String, dynamic>{});
  }

  static Future<void> setPaused(bool paused) async => _ch.invokeMethod<bool>('setPaused', {'paused': paused});

  /// Latest history entry per number (CREATED / DELETED / FAILED / PREVIOUS), newest first.
  static Future<({int total, int createdCount, int deletedCount, int failedCount, List<({String number, String status, int epochMs})> items})> listHistory() async {
    final r = await _ch.invokeMapMethod<String, dynamic>('listHistory');
    final raw = (r?['items'] as List?) ?? const [];
    final items = <({String number, String status, int epochMs})>[];
    for (final e in raw) {
      if (e is Map) items.add((number: '${e['n'] ?? ''}', status: '${e['s'] ?? ''}', epochMs: (e['t'] as num?)?.toInt() ?? 0));
    }
    int ri(String k) => (r?[k] as num?)?.toInt() ?? 0;
    return (total: ri('total'), createdCount: ri('createdCount'), deletedCount: ri('deletedCount'), failedCount: ri('failedCount'), items: items);
  }

  /// Real on-device benchmark: create + verify + delete + verify, full timing report.
  static Future<OpResult> benchmark(String phone, int count, {bool skipNameRow = false}) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('benchmark', {'startPhone': phone, 'count': count, 'skipNameRow': skipNameRow});
    return OpResult(r ?? <String, dynamic>{});
  }

  /// How many of the numbers start..start+count-1 already exist on the device (+ up to 5 samples).
  static Future<({int duplicates, List<String> samples, int historyDuplicates})> previewCreate(String phone, int count) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('previewCreate', {'startPhone': phone, 'count': count});
    final s = (r?['samples'] as List?)?.map((e) => '$e').toList() ?? <String>[];
    return (duplicates: (r?['duplicates'] as num?)?.toInt() ?? 0, samples: s, historyDuplicates: (r?['historyDuplicates'] as num?)?.toInt() ?? 0);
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
