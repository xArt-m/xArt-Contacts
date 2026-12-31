import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:xart_contacts/core/bridge.dart';
import 'package:xart_contacts/core/state.dart';
import 'package:xart_contacts/main.dart' show Shell;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const minimumVerifiedRate = 50.0;

  testWidgets('pause, stop, and restart preserve provider-confirmed progress', (tester) async {
    stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_test_start');
    await tester.runAsync(() async => app.boot());
    stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_app_booted');
    await tester.pumpWidget(const MaterialApp(home: Shell()));
    await tester.pump();
    final previousHandler = Bridge.onEvent;
    var createEvents = 0;
    Bridge.onEvent = (event, data) {
      previousHandler?.call(event, data);
      if (event == 'creationProgress') createEvents++;
    };

    await tester.runAsync(() async {
      expect(await Bridge.permissions(), isTrue);
      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_permissions_granted');
      await Bridge.countCreated(); // Drain the shell's ownership refresh.
      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_initial_count_drained');
      final phone = (650000000000 + DateTime.now().microsecondsSinceEpoch % 300000000).toString();
      const count = 20;
      final firstRunFuture = app.runCreate(phone, 'Lifecycle verification', count, batchSizeOverride: 2);
      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_create_started');
      await _waitForAtLeast(() => createEvents, 1);
      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_first_progress_received');
      await app.togglePause();
      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_paused');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final pausedProcessed = app.op.value.processed;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(app.op.value.paused, isTrue);
      expect(app.op.value.processed, pausedProcessed, reason: 'No additional contact may be reported while the native worker is paused.');

      await app.togglePause();
      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_resumed');
      final eventCountAfterResume = createEvents;
      await _waitForAtLeast(() => createEvents, eventCountAfterResume + 1);
      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_second_progress_received');
      await app.stop();
      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_stop_requested');
      final firstRun = await firstRunFuture.timeout(const Duration(minutes: 5));
      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_stopped_run_completed');
      expect(firstRun, isNotNull);
      expect(firstRun!.stopped, isTrue);
      expect(firstRun.i('pending'), greaterThan(0));
      expect(await Bridge.previewRange(phone, count), firstRun.i('created'));

      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_restart_started');
      final resumedRun = await app.runCreate(phone, 'Lifecycle verification', count, batchSizeOverride: 2)
          .timeout(const Duration(minutes: 5));
      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_restart_completed');
      expect(resumedRun, isNotNull);
      expect(resumedRun!.i('failed'), 0);
      expect(resumedRun.i('unknown'), 0);
      expect(resumedRun.i('pending'), 0);
      expect(resumedRun.i('created') + resumedRun.i('skipped'), count);
      expect(await Bridge.previewRange(phone, count), count);

      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_delete_started');
      final deletion = await app.runDelete(phone: phone, count: count, expected: count)
          .timeout(const Duration(minutes: 5));
      stdout.writeln('CONTACT_BENCHMARK_STAGE lifecycle_delete_completed');
      expect(deletion, isNotNull);
      expect(deletion!.i('deleted'), count);
      expect(deletion.i('failed'), 0);
      expect(deletion.i('unknown'), 0);
      expect(await Bridge.previewRange(phone, count), 0);
      Bridge.onEvent = previousHandler;
    });
  }, timeout: const Timeout(Duration(minutes: 30)));

  testWidgets(
    'Contacts Provider create/delete benchmark, batch tuning, and per-item verified progress',
    (tester) async {
      await tester.runAsync(() async {
        await app.boot();
      });
      stdout.writeln('CONTACT_BENCHMARK_STAGE app_booted');
      await tester.pumpWidget(const MaterialApp(home: Shell()));
      await tester.pump();
      final appEventHandler = Bridge.onEvent;
      await tester.runAsync(() async {
        final granted = await Bridge.permissions();
        expect(granted, isTrue, reason: 'The emulator must grant READ_CONTACTS and WRITE_CONTACTS before running the benchmark.');
        stdout.writeln('CONTACT_BENCHMARK_STAGE permissions_granted');
        await Bridge.countCreated(); // Drain Shell's initial ownership refresh.
        stdout.writeln('CONTACT_BENCHMARK_STAGE initial_provider_refresh_drained');

        final seed = 700000000000 + (DateTime.now().microsecondsSinceEpoch % 400000000);
        final tuning = <Map<String, Object?>>[];
        final ratesByBatch = <int, List<double>>{};
        var bestBatchSize = 0;
        var bestRate = -1.0;
        var candidateIndex = 0;
        const candidates = <int>[50, 100, 200, 400];

        // Repeat the sweep in reverse order to reduce warm-up/order bias. Select only batch sizes
        // that pass provider create + re-query + delete verification in both 500-row trials.
        for (var round = 0; round < 2; round++) {
          final roundCandidates = round == 0 ? candidates : candidates.reversed.toList();
          for (final candidate in roundCandidates) {
            stdout.writeln('CONTACT_BENCHMARK_STAGE tuning_trial_start round=${round + 1} batch=$candidate');
            final report = await _runVerifiedCase(
              appEventHandler: appEventHandler,
              count: 500,
              batchSize: candidate,
              phone: (seed + 500000 + candidateIndex * 10000).toString(),
            );
            candidateIndex++;
            final createStats = report['create'] as Map<String, Object?>;
            final rate = (createStats['verifiedContactsPerSecondWall'] as num).toDouble();
            final sample = <String, Object?>{'batchSizeContacts': candidate, 'round': round + 1, ...report};
            tuning.add(sample);
            if (report['verified'] == true) ratesByBatch.putIfAbsent(candidate, () => <double>[]).add(rate);
            stdout.writeln('CONTACT_BATCH_TUNING ${jsonEncode(sample)}');
          }
        }
        for (final candidate in candidates) {
          final rates = ratesByBatch[candidate];
          if (rates == null || rates.length != 2) continue;
          final meanRate = rates.reduce((a, b) => a + b) / rates.length;
          if (meanRate > bestRate) {
            bestRate = meanRate;
            bestBatchSize = candidate;
          }
        }
        expect(bestBatchSize, greaterThan(0), reason: 'At least one batch-size candidate must pass both 500-row provider verification trials.');
        stdout.writeln('CONTACT_BATCH_TUNING_SELECTED ${jsonEncode({'batchSizeContacts': bestBatchSize, 'meanWallContactsPerSecond': bestRate, 'samples': tuning})}');

        const sizes = <int>[100, 500, 1000, 5000, 10000];
        final fullReports = <Map<String, Object?>>[];
        for (var i = 0; i < sizes.length; i++) {
          final count = sizes[i];
          stdout.writeln('CONTACT_BENCHMARK_STAGE full_trial_start count=$count batch=${app.batchSize}');
          final report = await _runVerifiedCase(
            appEventHandler: appEventHandler,
            count: count,
            batchSize: app.batchSize,
            phone: (seed + i * 20000).toString(),
          );
          fullReports.add(report);
          stdout.writeln('CONTACT_BENCHMARK ${jsonEncode({'testedProductBatchSize': app.batchSize, 'tuningWinner': bestBatchSize, 'result': report})}');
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
        expect(await Bridge.previewRange(ownedPhone, 1), 1);
        final ownedDelete = await Bridge.deleteCreated();
        expect(ownedDelete.i('deleted'), 1);
        expect(ownedDelete.i('failed'), 0);
        expect(ownedDelete.i('unknown'), 0);
        expect(ownedDelete.i('pending'), 0);
        expect(await Bridge.previewRange(ownedPhone, 1), 0);

        final deletedHistory = await Bridge.listPhoneHistory(filter: 'deleted', limit: 1);
        final tunedRowsDeleted = tuning.where((sample) => sample['verified'] == true).fold<int>(0, (sum, sample) {
          final createStats = sample['create'] as Map<String, Object?>;
          return sum + ((createStats['providerQueryVerifiedCreated'] as num?)?.toInt() ?? 0);
        });
        final fullRowsDeleted = fullReports.fold<int>(0, (sum, report) {
          final createStats = report['create'] as Map<String, Object?>;
          return sum + ((createStats['providerQueryVerifiedCreated'] as num?)?.toInt() ?? 0);
        });
        expect(deletedHistory.total, greaterThanOrEqualTo(tunedRowsDeleted + fullRowsDeleted + 1));

        final fullSummary = fullReports.map((report) {
          final createStats = report['create'] as Map<String, Object?>;
          return <String, Object?>{
            'verified': report['verified'],
            'requested': createStats['requested'],
            'providerQueryVerifiedCreated': createStats['providerQueryVerifiedCreated'],
            'verifiedContactsPerSecondWall': createStats['verifiedContactsPerSecondWall'],
            'minimumRequiredVerifiedContactsPerSecond': minimumVerifiedRate,
            'batchSizeContacts': createStats['batchSizeContacts'],
            'model': createStats['environment'],
            'error': createStats['error'],
          };
        }).toList();
        expect(fullReports.length, sizes.length);
        final gateFailures = <String>[];
        if (fullReports.any((report) => report['verified'] != true)) {
          gateFailures.add('One or more create/delete provider queries failed.');
        }
        if (fullSummary.any((report) => ((report['verifiedContactsPerSecondWall'] as num?)?.toDouble() ?? 0) < minimumVerifiedRate)) {
          gateFailures.add('One or more sizes fell below $minimumVerifiedRate provider-verified contacts/second.');
        }
        expect(gateFailures, isEmpty, reason: 'Release performance/correctness gate failed: $gateFailures; measurements: $fullSummary');
        Bridge.onEvent = appEventHandler;
      });
    },
    timeout: const Timeout(Duration(minutes: 300)),
  );
}

Future<Map<String, Object?>> _runVerifiedCase({
  required void Function(String, Map<String, dynamic>)? appEventHandler,
  required int count,
  required int batchSize,
  required String phone,
}) async {
  final progress = _ProgressCapture();
  Bridge.onEvent = (event, data) {
    appEventHandler?.call(event, data);
    progress.add(event, data);
  };

  final createStartedAt = DateTime.now().toUtc();
  final createRss = _RssSampler();
  final createWall = Stopwatch()..start();
  stdout.writeln('CONTACT_BENCHMARK_STAGE create_start count=$count batch=$batchSize');
  final createResult = await app.runCreate(
    phone,
    'Provider benchmark $count',
    count,
    batchSizeOverride: batchSize,
  );
  if (createResult == null) throw StateError('Creation did not return a result: ${app.op.value.message}');
  final create = createResult;
  stdout.writeln('CONTACT_BENCHMARK_STAGE create_return count=$count created=${create.i("created")}');
  await _waitForEvents(() => progress.createEventCount, count);
  final expectedLastPhone = (int.parse(phone) + count - 1).toString().padLeft(phone.length, '0');
  expect(app.op.value.lastOutcome, 'created');
  expect(app.op.value.lastItem, expectedLastPhone);
  createWall.stop();
  createRss.stop();
  final createEndedAt = DateTime.now().toUtc();
  _expectUnitProgress(progress.createProcessedByOne, count, 'Creation processed count');
  final providerVerifiedCreated = await Bridge.previewRange(phone, count);
  stdout.writeln('CONTACT_BENCHMARK_STAGE create_provider_check count=$count rows=$providerVerifiedCreated');
  final creationVerified = create.i('created') == count &&
      create.i('failed') == 0 &&
      create.i('unknown') == 0 &&
      create.i('duplicate') == 0 &&
      create.i('skipped') == 0 &&
      create.i('pending') == 0 &&
      !create.stopped &&
      providerVerifiedCreated == count;
  if (creationVerified) _expectSuccessfulCreationProgress(progress, count);
  final wallElapsedUs = createWall.elapsedMicroseconds;
  final wallElapsedMs = createWall.elapsedMilliseconds;
  final wallRate = wallElapsedUs > 0 ? providerVerifiedCreated * 1000000.0 / wallElapsedUs : 0.0;

  final createStats = <String, Object?>{
    'requested': count,
    'batchSizeContacts': batchSize,
    'startedAtUtc': createStartedAt.toIso8601String(),
    'endedAtUtc': createEndedAt.toIso8601String(),
    'createdResultCount': create.i('created'),
    'providerQueryVerifiedCreated': providerVerifiedCreated,
    'failed': create.i('failed'),
    'unknown': create.i('unknown'),
    'duplicate': create.i('duplicate'),
    'elapsedMsNative': create.i('elapsedMs'),
    'elapsedUsWallThroughProgress': wallElapsedUs,
    'elapsedMsWallThroughProgress': wallElapsedMs,
    'verifiedContactsPerSecondWall': wallRate,
    'nativeContactsPerSecond': create.d('rate'),
    'currentRatePerSecond': create.d('currentRate'),
    'inputAndPreparationMs': create.i('preparationMs'),
    'legacyHistoryImportMs': create.d('legacyHistoryImportMs'),
    'localDuplicateHistoryLookupMs': create.d('localDuplicateHistoryLookupMs'),
    'contactsProviderDuplicateScanMs': create.d('contactsProviderDuplicateScanMs'),
    'operationBuildMs': create.d('operationBuildMs'),
    'providerMarkerCheckMs': create.d('providerMarkerCheckMs'),
    'progressEnqueueMs': create.d('progressEnqueueMs'),
    'flutterDeliveryOverheadMs': wallElapsedMs - create.i('elapsedMs'),
    'providerApplyBatchMs': create.d('providerMs'),
    'historyPersistenceMs': create.d('historyMs'),
    'averageProviderBatchMs': create.d('avgBatchMs'),
    'maxProviderBatchMs': create.d('maxBatchMs'),
    'heapStartBytes': create.i('heapStartBytes'),
    'heapPeakBytes': create.i('heapPeakBytes'),
    'heapPeakDeltaBytes': create.i('heapPeakDeltaBytes'),
    'dartProcessRssStartBytes': createRss.startBytes,
    'dartProcessRssPeakBytes': createRss.peakBytes,
    'dartProcessRssPeakDeltaBytes': createRss.peakBytes > createRss.startBytes ? createRss.peakBytes - createRss.startBytes : 0,
    'processCpuMs': create.i('cpuMs'),
    'providerBatches': create.i('batches'),
    'progressEvents': progress.createEventCount,
    'environment': create.m['environment'],
    'error': create.error,
  };

  progress.clearForDelete();
  final deleteStartedAt = DateTime.now().toUtc();
  final deleteRss = _RssSampler();
  final deleteWall = Stopwatch()..start();
  stdout.writeln('CONTACT_BENCHMARK_STAGE delete_start count=$providerVerifiedCreated');
  final deleteResult = await app.runDelete(phone: phone, count: count, expected: providerVerifiedCreated);
  if (deleteResult == null) throw StateError('Deletion did not return a result: ${app.op.value.message}');
  final deletion = deleteResult;
  stdout.writeln('CONTACT_BENCHMARK_STAGE delete_return count=${deletion.i("deleted")}');
  await _waitForEvents(() => progress.deleteEventCount, providerVerifiedCreated);
  if (providerVerifiedCreated > 0) {
    expect(app.op.value.lastOutcome, 'deleted');
    expect(app.op.value.lastItem, isNotEmpty);
  }
  deleteWall.stop();
  deleteRss.stop();
  final deleteEndedAt = DateTime.now().toUtc();
  final providerRowsAfterDelete = await Bridge.previewRange(phone, count);
  final deleteVerified = deletion.i('deleted') == providerVerifiedCreated &&
      deletion.i('failed') == 0 &&
      deletion.i('unknown') == 0 &&
      deletion.i('pending') == 0 &&
      !deletion.stopped &&
      providerRowsAfterDelete == 0;
  _expectUnitProgress(progress.deleteProcessedByOne, providerVerifiedCreated, 'Deletion processed count');
  _expectUnitProgress(progress.deleteDoneByOne, providerVerifiedCreated, 'Deletion verified-success count');
  _expectUnitProgress(progress.deleteIdentityPresent, providerVerifiedCreated, 'Deletion contact identity');
  _expectUnitProgress(progress.deleteOutcomeIsDeleted, providerVerifiedCreated, 'Deletion result outcome');
  expect(await Bridge.countCreated(), 0, reason: 'The local ownership ledger must contain no active rows after deletion.');

  final deleteWallUs = deleteWall.elapsedMicroseconds;
  final deleteWallMs = deleteWall.elapsedMilliseconds;
  final deleteStats = <String, Object?>{
    'requested': providerVerifiedCreated,
    'deletedResultCount': deletion.i('deleted'),
    'providerQueryVerifiedRemaining': providerRowsAfterDelete,
    'failed': deletion.i('failed'),
    'unknown': deletion.i('unknown'),
    'pending': deletion.i('pending'),
    'elapsedMsNative': deletion.i('elapsedMs'),
    'elapsedUsWallThroughProgress': deleteWallUs,
    'elapsedMsWallThroughProgress': deleteWallMs,
    'verifiedDeletesPerSecondWall': deleteWallUs > 0 ? deletion.i('deleted') * 1000000.0 / deleteWallUs : 0.0,
    'nativeDeletesPerSecond': deletion.d('rate'),
    'heapStartBytes': deletion.i('heapStartBytes'),
    'heapPeakBytes': deletion.i('heapPeakBytes'),
    'heapPeakDeltaBytes': deletion.i('heapPeakDeltaBytes'),
    'dartProcessRssStartBytes': deleteRss.startBytes,
    'dartProcessRssPeakBytes': deleteRss.peakBytes,
    'dartProcessRssPeakDeltaBytes': deleteRss.peakBytes > deleteRss.startBytes ? deleteRss.peakBytes - deleteRss.startBytes : 0,
    'processCpuMs': deletion.i('cpuMs'),
    'progressEvents': progress.deleteEventCount,
    'startedAtUtc': deleteStartedAt.toIso8601String(),
    'endedAtUtc': deleteEndedAt.toIso8601String(),
    'error': deletion.error,
  };

  return <String, Object?>{
    'verified': creationVerified && deleteVerified,
    'create': createStats,
    'delete': deleteStats,
  };
}

Future<void> _waitForAtLeast(int Function() eventCount, int minimum) async {
  final deadline = DateTime.now().add(const Duration(minutes: 5));
  while (eventCount() < minimum && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(eventCount(), greaterThanOrEqualTo(minimum), reason: 'Timed out waiting for native progress events.');
}

Future<void> _waitForEvents(int Function() eventCount, int expected) async {
  final deadline = DateTime.now().add(const Duration(hours: 3));
  while (eventCount() < expected && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(eventCount(), expected, reason: 'Every target needs exactly one native progress event; no counter coalescing is accepted.');
}

void _expectUnitProgress(bool passed, int count, String label) {
  expect(passed, isTrue, reason: '$label must advance exactly one unit per event for all $count targets.');
}

void _expectSuccessfulCreationProgress(_ProgressCapture progress, int count) {
  expect(progress.createEventCount, count);
  expect(progress.createProcessedByOne, isTrue, reason: 'Every create result must advance processed by one.');
  expect(progress.createSuccessByOne, isTrue, reason: 'Every Provider-confirmed insert must advance created by one with no failures, unknowns, or skips.');
  expect(progress.createIdentityByOne, isTrue, reason: 'Each progress event must identify exactly one requested contact.');
}

class _ProgressCapture {
  int createEventCount = 0;
  int deleteEventCount = 0;
  int _nextCreateCreated = 1;
  int _nextCreateIndex = 0;
  int _nextDeleteDone = 1;
  bool createProcessedByOne = true;
  bool createSuccessByOne = true;
  bool createIdentityByOne = true;
  bool deleteProcessedByOne = true;
  bool deleteDoneByOne = true;
  bool deleteIdentityPresent = true;
  bool deleteOutcomeIsDeleted = true;

  void add(String event, Map<String, dynamic> data) {
    int value(String key) => (data[key] as num?)?.toInt() ?? 0;
    if (event == 'creationProgress') {
      createEventCount++;
      if (value('processed') != createEventCount) createProcessedByOne = false;
      if (value('itemIndex') != _nextCreateIndex || '${data['phone'] ?? ''}'.isEmpty) createIdentityByOne = false;
      _nextCreateIndex++;
      if (data['outcome'] != 'created' || value('created') != _nextCreateCreated || value('failed') != 0 || value('unknown') != 0 || value('skipped') != 0) {
        createSuccessByOne = false;
      }
      _nextCreateCreated++;
    } else if (event == 'deleteProgress') {
      deleteEventCount++;
      if (value('processed') != deleteEventCount) deleteProcessedByOne = false;
      if (value('done') != _nextDeleteDone) deleteDoneByOne = false;
      if (data['outcome'] != 'deleted') deleteOutcomeIsDeleted = false;
      if (value('dataId') == 0 || '${data['phone'] ?? ''}'.isEmpty) deleteIdentityPresent = false;
      _nextDeleteDone++;
    }
  }

  void clearForDelete() {
    deleteEventCount = 0;
    _nextDeleteDone = 1;
    deleteProcessedByOne = true;
    deleteDoneByOne = true;
    deleteIdentityPresent = true;
    deleteOutcomeIsDeleted = true;
  }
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
