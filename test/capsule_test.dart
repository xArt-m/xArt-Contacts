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

  testWidgets('device totals are rendered as exact values, not interpolated counters', (tester) async {
    const style = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ExactCount('201', style: style))));
    expect(find.text('201'), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ExactCount('202', style: style))));
    expect(find.text('202'), findsOneWidget);
    expect(find.text('201'), findsNothing);
  });
}
