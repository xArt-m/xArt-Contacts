import 'package:flutter_test/flutter_test.dart';
import 'package:xart_contacts/core/import_contacts.dart';

void main() {
  test('parses plain phone lines and optional names', () {
    final rows = parseContactImport('09120000001\nAlice, +989120000002');
    expect(rows.map((e) => e.phone), ['09120000001', '989120000002']);
    expect(rows.last.name, 'Alice');
  });

  test('parses CSV headers and quoted names', () {
    final rows = parseContactImport('name,phone\n"Doe, Jane",+14155552671');
    expect(rows, hasLength(1));
    expect(rows.single.name, 'Doe, Jane');
    expect(rows.single.phone, '14155552671');
  });

  test('parses multiple vCard contacts', () {
    final rows = parseContactImport('''BEGIN:VCARD
VERSION:3.0
FN:Jane Doe
TEL;TYPE=CELL:+14155552671
END:VCARD
BEGIN:VCARD
VERSION:3.0
FN:John Doe
TEL;TYPE=CELL:09120000003
END:VCARD''');
    expect(rows.map((e) => e.name), ['Jane Doe', 'John Doe']);
    expect(rows.map((e) => e.phone), ['14155552671', '09120000003']);
  });
}
