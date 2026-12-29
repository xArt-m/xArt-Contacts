import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xart_contacts/core/state.dart';
import 'package:xart_contacts/ui/splash.dart';
import 'package:xart_contacts/ui/widgets.dart';
import 'package:xart_contacts/ui/capsule.dart';

Widget wrap(Widget child) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: Padding(padding: const EdgeInsets.all(12), child: child)),
      ),
    );

void main() {
  testWidgets('LiveOpPanel shows every live counter with exact native values (no count-up animation)', (t) async {
    const o = OpState(
      kind: OpKind.create,
      phase: OpPhase.done,
      total: 9876,
      processed: 4575, // 4242 created + 111 skipped + 222 failed
      created: 4242,
      skipped: 111,
      failed: 222,
      rate: 88,
      instantRate: 0,
      elapsedMs: 48156,
    );
    await t.pumpWidget(wrap(const LiveOpPanel(op: o, kind: OpKind.create)));
    await t.pump();

    expect(find.text('9876'), findsWidgets); // total (also in processed/total header text differs)
    expect(find.text('4242'), findsOneWidget); // created — exact value, rendered immediately
    expect(find.text('111'), findsOneWidget); // duplicate
    expect(find.text('222'), findsOneWidget); // failed
    expect(find.text('5301'), findsOneWidget); // pending = 9876 - 4575
    expect(find.text('5634'), findsOneWidget); // remaining = 9876 - 4242
    expect(find.textContaining('46%'), findsOneWidget); // progress
    expect(find.textContaining('/s'), findsWidgets); // current + average speeds
  });

  testWidgets('LiveOpPanel renders nothing for the other kind / idle', (t) async {
    const o = OpState(kind: OpKind.delete, phase: OpPhase.running, total: 10, deleted: 3, processed: 3);
    await t.pumpWidget(wrap(const LiveOpPanel(op: o, kind: OpKind.create)));
    expect(find.byKey(const ValueKey('live-none')), findsOneWidget);
    expect(find.text('3'), findsNothing);
  });

  testWidgets('splash is short (<= ~1.2s) and finishes on its own', (t) async {
    var done = 0;
    await t.pumpWidget(MaterialApp(home: SplashOverlay(onDone: () => done++)));
    expect(done, 0);
    await t.pump(SplashOverlay.kDuration + const Duration(milliseconds: 50));
    expect(done, 1);
    // cinematic but short: must NOT be a multi-second show
    expect(SplashOverlay.kDuration, lessThanOrEqualTo(const Duration(milliseconds: 1600)));
  });

  testWidgets('splash can be skipped with a tap', (t) async {
    var done = 0;
    await t.pumpWidget(MaterialApp(home: SplashOverlay(onDone: () => done++)));
    await t.pump(const Duration(milliseconds: 100));
    await t.tapAt(const Offset(400, 300));
    await t.pump(const Duration(milliseconds: 300));
    expect(done, 1);
  });

  testWidgets('paused panel shows Resume button', (t) async {
    const o = OpState(kind: OpKind.create, phase: OpPhase.paused, total: 10, processed: 3, created: 3);
    var toggles = 0;
    await t.pumpWidget(wrap(LiveOpPanel(op: o, kind: OpKind.create, onPauseToggle: () => toggles++)));
    await t.pump();
    expect(find.text('ادامه'), findsOneWidget); // resume (fa default)
    await t.tap(find.text('ادامه'));
    expect(toggles, 1);
  });

  testWidgets('HyperIsland capsule morphs to live counter and opens op panel', (t) async {
    app.op.value = const OpState(kind: OpKind.create, phase: OpPhase.running, total: 100, processed: 3, created: 3, rate: 42, instantRate: 55);
    addTearDown(() => app.op.value = const OpState());
    await t.pumpWidget(wrap(const OpCapsule()));
    await t.pump();
    // collapsed live state shows processed/total
    expect(find.text('3/100'), findsWidgets);
    // trigger a phase change so the panel opens (running -> paused keeps it open)
    app.op.value = const OpState(kind: OpKind.create, phase: OpPhase.paused, total: 100, processed: 3, created: 3, rate: 42, instantRate: 55);
    await t.pump(const Duration(milliseconds: 500));
    await t.pump();
    expect(find.byIcon(Icons.pause_circle_filled_rounded), findsWidgets);
  });
}
