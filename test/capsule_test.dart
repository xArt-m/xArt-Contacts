import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xart_contacts/ui/capsule.dart';

void main() {
  testWidgets('tapping the island expands its own glass surface', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Center(child: OpCapsule()))));

    expect(find.text('xArt contacts on device'), findsNothing);
    await tester.tap(find.byType(OpCapsule));
    await tester.pumpAndSettle();

    expect(find.text('xArt contacts on device'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);
  });
}
