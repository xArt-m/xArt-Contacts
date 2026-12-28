import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xart_contacts/ui/capsule.dart';
import 'package:xart_contacts/ui/widgets.dart';

void main() {
  testWidgets('tapping the island expands its own glass surface', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Center(child: OpCapsule()))));

    expect(find.text('xArt contacts on device'), findsNothing);
    await tester.tap(find.byType(OpCapsule));
    await tester.pumpAndSettle();

    expect(find.text('xArt contacts on device'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);
  });

  testWidgets('live created count animates between confirmed batch updates', (tester) async {
    const duration = Duration(milliseconds: 300);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: CountUp(0, duration: duration))));
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: CountUp(200, duration: duration))));
    await tester.pump(const Duration(milliseconds: 80));

    final text = tester.widget<Text>(find.byType(Text).first).data!;
    final shown = int.parse(text);
    expect(shown, greaterThan(0));
    expect(shown, lessThan(200));
  });
}
