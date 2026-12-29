import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xart_contacts/core/state.dart';

OpState running(OpKind kind, int total) =>
    OpState(kind: kind, phase: OpPhase.running, total: total, startedAtMs: 1);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('create progress — one event per confirmed contact, never batched/coalesced', () {
    test('counter advances 0 -> 1 -> 2 -> 3 ... exactly, one step per event', () {
      var o = running(OpKind.create, 10000);
      expect(o.created, 0);
      for (var i = 1; i <= 50; i++) {
        o = applyOpProgress(o, 'creationProgress', {
          'created': i,
          'skipped': 0,
          'failed': 0,
          'processed': i,
          'total': 10000,
          'rate': 100.0,
          'instantRate': 95.0,
          'elapsedMs': i * 10,
        });
        expect(o.created, i, reason: 'step $i must land exactly, not jump or stall');
        expect(o.processed, i);
        expect(o.pending, 10000 - i);
      }
    });

    test('duplicates and failures are accounted separately, pending stays exact', () {
      var o = running(OpKind.create, 100);
      o = applyOpProgress(o, 'creationProgress', {'created': 1, 'skipped': 0, 'failed': 0, 'processed': 1});
      o = applyOpProgress(o, 'creationProgress', {'created': 1, 'skipped': 1, 'failed': 0, 'processed': 2});
      o = applyOpProgress(o, 'creationProgress', {'created': 1, 'skipped': 1, 'failed': 1, 'processed': 3});
      o = applyOpProgress(o, 'creationProgress', {'created': 2, 'skipped': 1, 'failed': 1, 'processed': 4});
      expect(o.created, 2);
      expect(o.skipped, 1);
      expect(o.failed, 1);
      expect(o.processed, 4);
      expect(o.pending, 96);
      expect(o.remaining, 98); // total - created
    });

    test('a stale/out-of-order event never moves a counter backwards', () {
      var o = running(OpKind.create, 100);
      o = applyOpProgress(o, 'creationProgress', {'created': 40, 'skipped': 2, 'failed': 1, 'processed': 43});
      o = applyOpProgress(o, 'creationProgress', {'created': 39, 'skipped': 1, 'failed': 0, 'processed': 41});
      expect(o.created, 40);
      expect(o.skipped, 2);
      expect(o.failed, 1);
      expect(o.processed, 43);
    });

    test('events are ignored when no operation is running', () {
      const o = OpState();
      final r = applyOpProgress(o, 'creationProgress', {'created': 5, 'processed': 5});
      expect(r.created, 0);
    });
  });

  group('delete progress — same per-item contract', () {
    test('deleted advances +1 per event until the total', () {
      var o = running(OpKind.delete, 10000);
      for (var i = 1; i <= 25; i++) {
        o = applyOpProgress(o, 'deleteProgress', {'done': i, 'processed': i, 'total': 10000, 'rate': 200.0, 'instantRate': 210.0});
        expect(o.deleted, i);
        expect(o.pending, 10000 - i);
        expect(o.remaining, 10000 - i);
      }
    });

    test('instant (current) rate and average rate are carried separately', () {
      var o = running(OpKind.create, 1000);
      o = applyOpProgress(o, 'creationProgress', {
        'created': 10,
        'processed': 10,
        'rate': 50.0,
        'instantRate': 132.0,
        'elapsedMs': 200,
      });
      expect(o.rate, 50.0);
      expect(o.instantRate, 132.0);
      expect(o.elapsedMs, 200);
    });
  });

  group('paused phase still accepts per-contact events (running includes paused)', () {
    test('events apply while paused, phase stays paused', () {
      var o = const OpState(kind: OpKind.create, phase: OpPhase.paused, total: 10, created: 3, processed: 3);
      expect(o.running, isTrue);
      expect(o.paused, isTrue);
      o = applyOpProgress(o, 'creationProgress', {'created': 4, 'processed': 4});
      expect(o.created, 4);
      expect(o.phase, OpPhase.paused);
    });
  });

  group('togglePause + retryFailed against a mock native channel', () {
    const ch = MethodChannel('com.xart.contacts/native');

    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, (call) async {
        switch (call.method) {
          case 'setPaused':
            return true;
          case 'requestPermissions':
            return true;
          case 'createContactsIdx':
            final args = call.arguments as Map;
            final idx = (args['indexes'] as List).cast<int>();
            final created = (args['baseCreated'] as int? ?? 0) + idx.length - 1;
            final failed = (args['baseFailed'] as int? ?? 0) + 1;
            return {
              'created': created,
              'skipped': args['baseSkipped'] ?? 0,
              'failed': failed,
              'failedIndexes': [idx.last],
              'stopped': false,
              'error': 'boom',
              'elapsedMs': 10,
              'rate': 100.0,
              'instantRate': 0.0,
            };
          default:
            return null;
        }
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, null);
    });

    test('togglePause flips running <-> paused', () async {
      final st = AppState();
      st.op.value = const OpState(kind: OpKind.create, phase: OpPhase.running, total: 10);
      await st.togglePause();
      expect(st.op.value.phase, OpPhase.paused);
      await st.togglePause();
      expect(st.op.value.phase, OpPhase.running);
    });

    test('retryFailed re-runs only failed indexes and keeps the still-failing one', () async {
      final st = AppState();
      st.op.value = const OpState(kind: OpKind.create, phase: OpPhase.done, total: 100, created: 98, failed: 2, failedIndexes: [91, 93]);
      await st.retryFailed();
      // mock: of the 2 retried indexes, 1 created and the last (93) failed again
      expect(st.op.value.created, 1);
      expect(st.op.value.failed, 1);
      expect(st.op.value.failedIndexes, [93]);
    });
  });

  group('recoveredOp (crash recovery)', () {
    test('running/paused saved state becomes stopped+recovered note', () {
      final r = recoveredOp(const OpState(kind: OpKind.create, phase: OpPhase.running, total: 100, processed: 40, created: 40));
      expect(r.phase, OpPhase.stopped);
      expect(r.message, 'recovered_op');
      expect(r.created, 40);
      final p2 = recoveredOp(const OpState(kind: OpKind.delete, phase: OpPhase.paused, total: 50, processed: 50, deleted: 50));
      expect(p2.phase, OpPhase.stopped);
      expect(p2.message, 'recovered_op');
    });
    test('terminal states pass through untouched', () {
      const done = OpState(kind: OpKind.create, phase: OpPhase.done, total: 5, processed: 5, created: 5);
      expect(recoveredOp(done), same(done));
    });
  });
}
