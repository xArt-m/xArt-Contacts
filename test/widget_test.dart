import 'package:flutter_test/flutter_test.dart';
import 'package:xart_contacts/main.dart';

void main() {
  testWidgets('xArt Contacts home screen renders', (tester) async {
    await tester.pumpWidget(const XArtContactsApp());

    expect(find.text('xArt Contacts'), findsOneWidget);
    expect(find.text('Contact Generator'), findsOneWidget);
    expect(find.text('شروع ساخت مخاطبین'), findsOneWidget);
  });
}
