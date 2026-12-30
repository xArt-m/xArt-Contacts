import 'package:flutter/services.dart';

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

  static Future<OpResult> create({required String phone, required String name, required int count, required String batchId, bool allowDuplicates = false, int batchSize = 200, List<Map<String, Object?>> historicalRanges = const []}) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('createContacts', {'startPhone': phone, 'baseName': name, 'count': count, 'batchId': batchId, 'allowDuplicates': allowDuplicates, 'historicalRanges': historicalRanges, 'batchSize': batchSize});
    return OpResult(r ?? <String, dynamic>{});
  }

  static Future<OpResult> createList({required List<Map<String, Object?>> contacts, required String batchId, bool allowDuplicates = false, int batchSize = 200, List<Map<String, Object?>> historicalRanges = const []}) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('createContactList', {'contacts': contacts, 'batchId': batchId, 'allowDuplicates': allowDuplicates, 'historicalRanges': historicalRanges, 'batchSize': batchSize});
    return OpResult(r ?? <String, dynamic>{});
  }

  static Future<({int duplicates, int previouslyCreated, int alreadyOnDevice, int previouslyDeleted, List<String> samples})> previewCreateList(List<Map<String, Object?>> contacts, {List<Map<String, Object?>> historicalRanges = const []}) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('previewCreateList', {'contacts': contacts, 'historicalRanges': historicalRanges});
    final samples = (r?['samples'] as List?)?.map((e) => '$e').toList() ?? <String>[];
    return (duplicates: (r?['duplicates'] as num?)?.toInt() ?? 0, previouslyCreated: (r?['previouslyCreated'] as num?)?.toInt() ?? 0, alreadyOnDevice: (r?['alreadyOnDevice'] as num?)?.toInt() ?? 0, previouslyDeleted: (r?['previouslyCreatedAndDeleted'] as num?)?.toInt() ?? 0, samples: samples);
  }

  static Future<({String name, String content})?> pickContactFile() async {
    final r = await _ch.invokeMapMethod<String, dynamic>('pickContactFile');
    if (r == null) return null;
    return (name: '${r['name'] ?? ''}', content: '${r['content'] ?? ''}');
  }

  /// How many of the numbers start..start+count-1 already exist on the device (+ up to 5 samples).
  static Future<({int duplicates, int previouslyCreated, int alreadyOnDevice, int previouslyDeleted, List<String> samples})> previewCreate(String phone, int count, {List<Map<String, Object?>> historicalRanges = const []}) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('previewCreate', {'startPhone': phone, 'count': count, 'historicalRanges': historicalRanges});
    final s = (r?['samples'] as List?)?.map((e) => '$e').toList() ?? <String>[];
    return (duplicates: (r?['duplicates'] as num?)?.toInt() ?? 0, previouslyCreated: (r?['previouslyCreated'] as num?)?.toInt() ?? 0, alreadyOnDevice: (r?['alreadyOnDevice'] as num?)?.toInt() ?? 0, previouslyDeleted: (r?['previouslyCreatedAndDeleted'] as num?)?.toInt() ?? 0, samples: s);
  }

  /// Numbers created by this app that are still on the device.
  static Future<({int total, List<({int dataId, int rawId, String number, String name})> items})> listCreated({int offset = 0, int limit = 1000}) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('listCreated', {'offset': offset, 'limit': limit});
    final raw = (r?['items'] as List?) ?? const [];
    final items = <({int dataId, int rawId, String number, String name})>[];
    for (final e in raw) {
      if (e is Map) items.add((dataId: (e['id'] as num?)?.toInt() ?? 0, rawId: (e['rawId'] as num?)?.toInt() ?? 0, number: '${e['n'] ?? ''}', name: '${e['d'] ?? ''}'));
    }
    return (total: (r?['total'] as num?)?.toInt() ?? items.length, items: items);
  }

  static Future<void> openAppSettings() async {
    try {
      await _ch.invokeMethod('openAppSettings');
    } catch (_) {}
  }

  static Future<void> stop() async => _ch.invokeMethod<bool>('stopCreation');
  static Future<void> pause() async => _ch.invokeMethod<bool>('pauseCreation');
  static Future<void> resume() async => _ch.invokeMethod<bool>('resumeCreation');

  static Future<int> countCreated() async {
    final r = await _ch.invokeMapMethod<String, dynamic>('countCreated');
    return (r?['count'] as num?)?.toInt() ?? 0;
  }

  static Future<OpResult> deleteCreated() async => OpResult(await _ch.invokeMapMethod<String, dynamic>('deleteCreated') ?? <String, dynamic>{});

  static Future<({int total, List<({String phone, String status, int createdAt, int? deletedAt})> items})> listPhoneHistory({int offset = 0, int limit = 500, String filter = 'all'}) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('listPhoneHistory', {'offset': offset, 'limit': limit, 'filter': filter});
    final raw = (r?['items'] as List?) ?? const [];
    final items = <({String phone, String status, int createdAt, int? deletedAt})>[];
    for (final item in raw) {
      if (item is Map) {
        items.add((
          phone: '${item['phone'] ?? ''}', status: '${item['status'] ?? ''}',
          createdAt: (item['createdAt'] as num?)?.toInt() ?? 0,
          deletedAt: (item['deletedAt'] as num?)?.toInt(),
        ));
      }
    }
    return (total: (r?['total'] as num?)?.toInt() ?? items.length, items: items);
  }

  static Future<OpResult> deletePhoneRows(List<int> dataIds) async => OpResult(
        await _ch.invokeMapMethod<String, dynamic>('deleteSelectedPhoneRows', {'dataIds': dataIds}) ?? <String, dynamic>{},
      );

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
