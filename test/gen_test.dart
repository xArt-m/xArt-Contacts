import 'package:flutter_test/flutter_test.dart';
import 'package:xart_contacts/core/gen.dart';

void main() {
  test('default and maximum generation size are 10,000 contacts', () {
    expect(kDefaultCount, 10000);
    expect(kMaxPerRun, 10000);
    expect(rangeFits('09120000000', kMaxPerRun), isTrue);
  });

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
    expect(nameAt('Person {n}', 9), 'Person 10');
    expect(nameAt('', 0), 'xArt Contact 1');
  });
}
