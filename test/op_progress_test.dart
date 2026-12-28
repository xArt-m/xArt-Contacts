import 'package:flutter_test/flutter_test.dart';
import 'package:xart_contacts/core/state.dart';

OpState running(OpKind kind, int total) =>
    OpState(kind: kind, phase: OpPhase.running, total: total, startedAtMs: 1);

void main() {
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
}
