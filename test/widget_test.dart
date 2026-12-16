import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xart_contacts/main.dart';

void main() {
  testWidgets('xArt Contacts app renders', (tester) async {
    await tester.pumpWidget(const XArtContactsApp());
    expect(find.byType(MaterialApp), findsOneWidget);
  });
}
