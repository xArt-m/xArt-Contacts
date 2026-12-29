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

  test('normal creation uses fixed batch 50 and one default writer', () {
    expect(kDefaultBatchSize, 50);
    expect(kDefaultWriters, 1);
  });

  group('20-engine partition', () {
    test('10000 contacts split into 20 x 500, exact and contiguous', () {
      final ranges = partitionWork(10000);
      expect(ranges.length, 20);
      for (final r in ranges) {
        expect(r.size, 500);
      }
      expect(ranges.first, const EngineRange(1, 0, 500));
      expect(ranges[1], const EngineRange(2, 500, 1000));
      expect(ranges.last, const EngineRange(20, 9500, 10000));
      expect(partitionIsExact(ranges, 10000), isTrue);
    });

    test('remainder goes to the first engines, nothing is lost or repeated', () {
      final ranges = partitionWork(10001);
      expect(ranges.first.size, 501);
      expect(ranges.skip(1).every((r) => r.size == 500), isTrue);
      expect(partitionIsExact(ranges, 10001), isTrue);
      // Sum of sizes must equal the request exactly.
      expect(ranges.fold<int>(0, (a, r) => a + r.size), 10001);
    });

    test('every engine owns a disjoint name/phone range derived from global index', () {
      const start = '09120000000';
      const base = 'xArt';
      final ranges = partitionWork(10000);
      final seenPhones = <String>{};
      for (final r in ranges) {
        // First and last contact of this engine, derived from its global range.
        final firstPhone = phoneAt(start, r.start)!;
        final lastPhone = phoneAt(start, r.end - 1)!;
        expect(firstPhone, phoneAt(start, r.start));
        expect(lastPhone, phoneAt(start, r.end - 1));
        expect(nameAt(base, r.start), r.start == 0 ? base : '$base ${r.start + 1}');
        expect(nameAt(base, r.end - 1), '$base ${r.end}');
        // No phone may appear in two engines.
        for (var i = r.start; i < r.end; i++) {
          expect(seenPhones.add(phoneAt(start, i)!), isTrue, reason: 'duplicate phone at $i');
        }
      }
      expect(seenPhones.length, 10000);
    });

    test('small counts: engines beyond the count own empty ranges', () {
      final ranges = partitionWork(7);
      expect(ranges.length, 20);
      expect(ranges.take(7).every((r) => r.size == 1), isTrue);
      expect(ranges.skip(7).every((r) => r.isEmpty), isTrue);
      expect(partitionIsExact(ranges, 7), isTrue);
    });

    test('count of 1 goes to engine 1 only', () {
      final ranges = partitionWork(1);
      expect(ranges.first, const EngineRange(1, 0, 1));
      expect(ranges.skip(1).every((r) => r.isEmpty), isTrue);
      expect(partitionIsExact(ranges, 1), isTrue);
    });

    test('exact for the mandatory benchmark sizes', () {
      for (final n in [500, 1000, 5000, 10000, 100000]) {
        final ranges = partitionWork(n);
        expect(partitionIsExact(ranges, n), isTrue, reason: 'n=$n');
        expect(ranges.fold<int>(0, (a, r) => a + r.size), n, reason: 'n=$n');
        // Balanced: sizes differ by at most one.
        final sizes = ranges.map((r) => r.size).toList();
        expect(sizes.reduce((a, b) => a > b ? a : b) - sizes.reduce((a, b) => a < b ? a : b), lessThanOrEqualTo(1), reason: 'n=$n');
      }
    });

    test('invalid arguments throw', () {
      expect(() => partitionWork(-1), throwsArgumentError);
      expect(() => partitionWork(10, engines: 0), throwsArgumentError);
    });
  });
}
