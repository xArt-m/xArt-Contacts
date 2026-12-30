import 'package:flutter_test/flutter_test.dart';
import 'package:xart_contacts/core/gen.dart';
import 'package:xart_contacts/core/state.dart';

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
    expect(nameAt('Person {n}', 9), 'Person 10');
    expect(nameAt('', 0), 'xArt Contact 1');
  });

  test('operation history record survives JSON round-trip', () {
    const original = OperationRecord(id: 'a1', kind: 'create', startedAt: '2026-12-21T10:00:00.000Z', from: '09120000000', to: '09120000002', name: 'Test', status: 'done', requested: 3, completed: 2, skipped: 1, duplicate: 1);
    final copy = OperationRecord.fromJson(original.toJson());
    expect(copy.id, original.id);
    expect(copy.kind, original.kind);
    expect(copy.from, original.from);
    expect(copy.to, original.to);
    expect(copy.completed, 2);
    expect(copy.skipped, 1);
    expect(copy.duplicate, 1);
  });
}
