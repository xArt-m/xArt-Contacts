import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:xart_contacts/core/bridge.dart';
import 'package:xart_contacts/core/state.dart';
import 'package:xart_contacts/main.dart' show Shell;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.xart.contacts/native');

  testWidgets(
    '4.1.0 Contacts Provider baseline benchmark with verified create and delete',
    (tester) async {
      await tester.runAsync(() async {
        await app.boot();
      });
      await tester.pumpWidget(const MaterialApp(home: Shell()));
      await tester.pump();
      final appEventHandler = Bridge.onEvent;
      var createProgressEvents = 0;
      var deleteProgressEvents = 0;
      Bridge.onEvent = (event, data) {
        appEventHandler?.call(event, data);
        if (event == 'creationProgress') createProgressEvents++;
        if (event == 'deleteProgress') deleteProgressEvents++;
      };
      await tester.runAsync(() async {
        final granted = await channel.invokeMethod<bool>('requestPermissions');
        expect(granted, isTrue, reason: 'Baseline needs READ_CONTACTS and WRITE_CONTACTS permissions.');
        await channel.invokeMapMethod<String, dynamic>('countCreated'); // Drain Shell's initial count refresh.

        final model = Platform.environment['ANDROID_EMULATOR_MODEL'] ?? 'unknown';
        final apiLevel = Platform.environment['ANDROID_API_LEVEL'] ?? 'unknown';
        final seed = 790000000000 + (DateTime.now().microsecondsSinceEpoch % 900000000);
        final reports = <Map<String, Object?>>[];
        for (final count in <int>[100, 500, 1000, 5000, 10000]) {
          final phone = (seed + reports.length * 20000).toString();
          createProgressEvents = 0;
          final createRss = _RssSampler();
          final wall = Stopwatch()..start();
          await app.runCreate(phone, '4.1.0 baseline $count', count);
          wall.stop();
          createRss.stop();
          final createState = app.op.value;
          final created = createState.created;
          final failed = createState.failed;
          final query = await channel.invokeMapMethod<String, dynamic>('previewRange', {'startPhone': phone, 'count': count});
          final providerVerified = (query?['count'] as num?)?.toInt() ?? -1;
          final rate = wall.elapsedMicroseconds == 0 ? 0.0 : providerVerified * 1000000.0 / wall.elapsedMicroseconds;

          deleteProgressEvents = 0;
          final deleteRss = _RssSampler();
          final deleteWall = Stopwatch()..start();
          await app.runDelete(phone: phone, count: count, expected: providerVerified);
          deleteWall.stop();
          deleteRss.stop();
          final deleteState = app.op.value;
          final deleted = deleteState.deleted;
          final afterDelete = await channel.invokeMapMethod<String, dynamic>('previewRange', {'startPhone': phone, 'count': count});
          final remaining = (afterDelete?['count'] as num?)?.toInt() ?? -1;
          final report = <String, Object?>{
            'baseline': '4.1.0',
            'requested': count,
            'createdResult': created,
            'providerVerifiedCreated': providerVerified,
            'failed': failed,
            'createProgressEventsPerBatch': createProgressEvents,
            'expectedLegacyBatches': (count + 199) ~/ 200,
            'deleteProgressEvents': deleteProgressEvents,
            'createWallElapsedUs': wall.elapsedMicroseconds,
            'createWallElapsedMs': wall.elapsedMilliseconds,
            'verifiedContactsPerSecond': rate,
            'createRssStartBytes': createRss.startBytes,
            'createRssPeakBytes': createRss.peakBytes,
            'createRssPeakDeltaBytes': createRss.peakBytes > createRss.startBytes ? createRss.peakBytes - createRss.startBytes : 0,
            'deletedResult': deleted,
            'deleteWallElapsedUs': deleteWall.elapsedMicroseconds,
            'deleteWallElapsedMs': deleteWall.elapsedMilliseconds,
            'verifiedDeletesPerSecond': deleteWall.elapsedMicroseconds > 0 ? deleted * 1000000.0 / deleteWall.elapsedMicroseconds : 0.0,
            'deleteRssStartBytes': deleteRss.startBytes,
            'deleteRssPeakBytes': deleteRss.peakBytes,
            'deleteRssPeakDeltaBytes': deleteRss.peakBytes > deleteRss.startBytes ? deleteRss.peakBytes - deleteRss.startBytes : 0,
            'remainingAfterDelete': remaining,
            'model': model,
            'apiLevel': apiLevel,
            'nativeContactsPerSecond': createState.rate,
            'providerError': createState.message,
            'deleteNativeContactsPerSecond': deleteState.rate,
            'deleteError': deleteState.message,
          };
          reports.add(report);
          print('CONTACT_BENCHMARK_BASELINE ${jsonEncode(report)}');
          expect(created, count, reason: 'Baseline must report every requested provider insert as successful.');
          expect(providerVerified, count, reason: 'A fresh Contacts Provider query must confirm each baseline phone row.');
          expect(failed, 0);
          expect(createProgressEvents, (count + 199) ~/ 200, reason: 'The 4.1.0 baseline emitted one progress message per 200-contact provider batch.');
          expect(deleted, count, reason: 'Baseline deletion must report all requested rows deleted.');
          expect(remaining, 0, reason: 'A fresh Contacts Provider query must confirm baseline deletion.');
        }
        Bridge.onEvent = appEventHandler;
      });
    },
    timeout: const Timeout(Duration(minutes: 300)),
  );
}

class _RssSampler {
  final int startBytes = ProcessInfo.currentRss;
  int peakBytes = ProcessInfo.currentRss;
  late final Timer _timer;

  _RssSampler() {
    _timer = Timer.periodic(const Duration(milliseconds: 50), (_) => sample());
  }

  void sample() {
    final current = ProcessInfo.currentRss;
    if (current > peakBytes) peakBytes = current;
  }

  void stop() {
    _timer.cancel();
    sample();
  }
}
