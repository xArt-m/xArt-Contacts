import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:xart_contacts/core/bridge.dart';
import 'package:xart_contacts/core/state.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Contacts Provider create and delete benchmark with per-item verified progress',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox.shrink())));
      final sizes = <int>[100, 500, 1000, 5000, 10000];
      final reports = <Map<String, Object?>>[];

      await tester.runAsync(() async {
        await app.boot();
        final granted = await Bridge.permissions();
        expect(granted, isTrue, reason: 'The emulator must grant READ_CONTACTS and WRITE_CONTACTS before running the benchmark.');

        final seed = 700000000000 + (DateTime.now().microsecondsSinceEpoch % 900000000);
        for (var i = 0; i < sizes.length; i++) {
          final count = sizes[i];
          final phone = (seed + i * 20000).toString();
          final events = <Map<String, dynamic>>[];
          Bridge.onEvent = (event, data) {
            if (event == 'creationProgress' || event == 'deleteProgress') events.add(data);
          };

          final createStartedAt = DateTime.now().toUtc();
          final create = await Bridge.create(
            phone: phone,
            name: 'Provider benchmark $count',
            count: count,
            batchId: 'provider_bench_${createStartedAt.microsecondsSinceEpoch}_$count',
            batchSize: 100,
          );
          await _waitForEvents(events, count);
          final createEndedAt = DateTime.now().toUtc();
          expect(create.i('created'), count, reason: 'Every requested row must be returned as a successful Contacts Provider insert.');
          expect(create.i('failed'), 0);
          expect(create.i('unknown'), 0);
          expect(create.i('duplicate'), 0);
          expect(create.i('skipped'), 0);
          expect(create.i('pending'), 0);
          expect(create.stopped, isFalse);
          _expectUnitProgress(events, 'processed', count);
          expect(await Bridge.previewRange(phone, count), count, reason: 'Re-query Contacts Provider; every generated number must exist.');
          expect(await Bridge.countCreated(), count, reason: 'The local ownership ledger must match the live provider rows.');

          final createStats = <String, Object?>{
            'count': count,
            'startedAtUtc': createStartedAt.toIso8601String(),
            'endedAtUtc': createEndedAt.toIso8601String(),
            'created': create.i('created'),
            'failed': create.i('failed'),
            'unknown': create.i('unknown'),
            'duplicate': create.i('duplicate'),
            'elapsedMs': create.i('elapsedMs'),
            'realRatePerSecond': create.d('rate'),
            'currentRatePerSecond': create.d('currentRate'),
            'preparationMs': create.i('preparationMs'),
            'providerApplyBatchMs': create.d('providerMs'),
            'historyPersistenceMs': create.d('historyMs'),
            'averageProviderBatchMs': create.d('avgBatchMs'),
            'maxProviderBatchMs': create.d('maxBatchMs'),
            'heapStartBytes': create.i('heapStartBytes'),
            'heapPeakBytes': create.i('heapPeakBytes'),
            'heapPeakDeltaBytes': create.i('heapPeakDeltaBytes'),
            'processCpuMs': create.i('cpuMs'),
            'providerBatches': create.i('batches'),
            'progressEvents': events.length,
          };

          events.clear();
          final deleteStartedAt = DateTime.now().toUtc();
          final deletion = await Bridge.deleteRange(phone, count);
          await _waitForEvents(events, count);
          final deleteEndedAt = DateTime.now().toUtc();
          expect(deletion.i('deleted'), count, reason: 'Every deletion must be confirmed by a fresh Contacts Provider query.');
          expect(deletion.i('failed'), 0);
          expect(deletion.i('unknown'), 0);
          expect(deletion.i('pending'), 0);
          expect(deletion.stopped, isFalse);
          _expectUnitProgress(events, 'processed', count);
          expect(await Bridge.previewRange(phone, count), 0, reason: 'No requested phone row may remain in Contacts Provider.');
          expect(await Bridge.countCreated(), 0, reason: 'No active app-owned contact may remain in the local ledger.');

          final deleteStats = <String, Object?>{
            'count': count,
            'startedAtUtc': deleteStartedAt.toIso8601String(),
            'endedAtUtc': deleteEndedAt.toIso8601String(),
            'deleted': deletion.i('deleted'),
            'failed': deletion.i('failed'),
            'unknown': deletion.i('unknown'),
            'pending': deletion.i('pending'),
            'elapsedMs': deletion.i('elapsedMs'),
            'realRatePerSecond': deletion.d('rate'),
            'currentRatePerSecond': deletion.d('currentRate'),
            'heapStartBytes': deletion.i('heapStartBytes'),
            'heapPeakBytes': deletion.i('heapPeakBytes'),
            'heapPeakDeltaBytes': deletion.i('heapPeakDeltaBytes'),
            'processCpuMs': deletion.i('cpuMs'),
            'progressEvents': events.length,
          };
          reports.add({'create': createStats, 'delete': deleteStats});
          // This line is surfaced as a check-run annotation by CI so the measured values are retrievable.
          print('CONTACT_BENCHMARK ${jsonEncode(reports.last)}');
        }

        // Exercise the app-owned raw-contact deletion path independently of phone-row range deletion.
        final ownedPhone = (seed + 200000).toString();
        final ownedCreate = await Bridge.create(
          phone: ownedPhone,
          name: 'Owned contact deletion test',
          count: 1,
          batchId: 'owned_delete_${DateTime.now().microsecondsSinceEpoch}',
          batchSize: 1,
        );
        expect(ownedCreate.i('created'), 1);
        final ownedDelete = await Bridge.deleteCreated();
        expect(ownedDelete.i('deleted'), 1);
        expect(ownedDelete.i('failed'), 0);
        expect(ownedDelete.i('unknown'), 0);
        expect(ownedDelete.i('pending'), 0);
        expect(await Bridge.previewRange(ownedPhone, 1), 0);

        final deletedHistory = await Bridge.listPhoneHistory(filter: 'deleted', limit: 1);
        expect(deletedHistory.total, greaterThanOrEqualTo(sizes.reduce((a, b) => a + b) + 1));
        Bridge.onEvent = null;
      });
    },
    timeout: const Timeout(Duration(minutes: 100)),
  );
}

Future<void> _waitForEvents(List<Map<String, dynamic>> events, int expected) async {
  final deadline = DateTime.now().add(const Duration(minutes: 5));
  while (events.length < expected && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(events, hasLength(expected), reason: 'Every target needs exactly one native progress event; no batching or coalescing is accepted.');
}

void _expectUnitProgress(List<Map<String, dynamic>> events, String key, int count) {
  expect(events, hasLength(count));
  for (var i = 0; i < count; i++) {
    expect(events[i][key], i + 1, reason: 'Progress must advance by exactly one per verified contact.');
  }
}
