import 'package:flutter_test/flutter_test.dart';
import 'package:xart_contacts/main.dart';

void main() {
  testWidgets('shows xArt Contacts home screen', (tester) async {
    await tester.pumpWidget(const XArtContactsApp());
    expect(find.text('xArt Contacts'), findsOneWidget);
    expect(find.text('ساخت گروهی مخاطبین'), findsOneWidget);
    expect(find.text('ساخت مخاطبین'), findsOneWidget);
  });
}
