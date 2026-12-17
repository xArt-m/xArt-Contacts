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

  static Future<OpResult> create({required String phone, required String name, required int count, required String batchId}) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('createContacts', {'startPhone': phone, 'baseName': name, 'count': count, 'batchId': batchId});
    return OpResult(r ?? <String, dynamic>{});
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
