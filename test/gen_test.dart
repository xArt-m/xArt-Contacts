import 'package:flutter_test/flutter_test.dart';
import 'package:xart_contacts/core/gen.dart';

void main() {
  test('validPhone accepts 7-15 digits only', () {
    expect(validPhone('09120000000'), isTrue);
    expect(validPhone('123456'), isFalse);
    expect(validPhone('0912abc0000'), isFalse);
    expect(validPhone('1234567890123456'), isFalse);
  });

  test('phoneAt keeps leading zero', () {
    expect(phoneAt('09120000000', 0), '09120000000');
    expect(phoneAt('09120000000', 11), '09120000011');
    expect(phoneAt('abc', 1), isNull);
  });

  test('rangeFits blocks overflow of digit length', () {
    expect(rangeFits('09120000000', 500), isTrue);
    expect(rangeFits('99999999999', 2), isFalse);
    expect(rangeFits('99999999999', 1), isTrue);
  });

  test('nameAt numbering', () {
    expect(nameAt('Ali', 0), 'Ali');
    expect(nameAt('Ali', 2), 'Ali 3');
    expect(nameAt('', 0), 'xArt Contact 1');
  });

  test('parseImportText plain lines: cleans, validates, dedupes', () {
    final r = parseImportText('09120000001\n09120000002\nbad\n09120000002\n+98 912 000 0003');
    expect(r.entries.map((e) => e.number), ['09120000001', '09120000002', '989120000003']);
    expect(r.invalid, 1);
    expect(r.duplicates, 1);
  });

  test('parseImportText CSV takes name column', () {
    final r = parseImportText('Sara,09120000009');
    expect(r.entries.single.number, '09120000009');
    expect(r.entries.single.name, 'Sara');
  });

  test('parseImportText VCF takes FN + TEL', () {
    final r = parseImportText('BEGIN:VCARD\nFN:Ali Reza\nTEL;TYPE=CELL:+989120000010\nEND:VCARD');
    expect(r.entries.single.number, '989120000010');
    expect(r.entries.single.name, 'Ali Reza');
  });
}
