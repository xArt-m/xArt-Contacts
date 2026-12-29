/// Pure helpers (also unit-tested): validation, naming, phone preview and the
/// deterministic 20-engine work partition used by the parallel create engine.
///
/// Partition contract (mirrored 1:1 by the Kotlin engine in
/// `android/.../EnginePartition.kt` — keep both in sync):
///  * [kEngineCount] logical engines, each owning one contiguous index range.
///  * Ranges are balanced: `base = count ~/ engines`, `rem = count % engines`;
///    the first [rem] engines get `base + 1` contacts, the rest get `base`.
///  * Ranges never overlap, never leave a gap, and together cover `[0, count)`.
///  * Name and phone of contact `i` are derived from the *global* index `i`,
///    so engine `e` always builds exactly its own name/phone range and the
///    name↔phone pairing can never drift between engines.
const int kMaxPerRun = 100000;
const int kMaxRange = 100000;
const int kDefaultCount = 10000;

/// Number of independent logical engines the coordinator splits work across.
const int kEngineCount = 20;

/// Safe default physical writer count. Benchmark runs may explicitly compare
/// other fixed writer counts; normal creation uses one Native writer.
const int kDefaultWriters = 1;

/// Fixed contacts per work unit in the normal creation path. The native engine
/// performs one `applyBatch` transaction per full unit (50 contacts).
const int kDefaultBatchSize = 50;

final RegExp _phoneRe = RegExp(r'^\d{7,15}$');

bool validPhone(String s) => _phoneRe.hasMatch(s.trim());

/// Phone at [index] counted from [start], padded to the original length; null when not computable.
String? phoneAt(String start, int index) {
  final s = start.trim();
  if (!validPhone(s)) return null;
  final v = int.tryParse(s);
  if (v == null) return null;
  return (v + index).toString().padLeft(s.length, '0');
}

/// True when start + count - 1 still has the same number of digits as start.
bool rangeFits(String start, int count) {
  final s = start.trim();
  if (!validPhone(s) || count < 1) return false;
  final v = int.parse(s);
  final max = int.parse('9' * s.length);
  return v + count - 1 <= max;
}

String nameAt(String base, int index) {
  final b = base.trim();
  if (b.isEmpty) return 'xArt Contact ${index + 1}';
  return index == 0 ? b : '$b ${index + 1}';
}

/// One engine's owned index range: `[start, end)` in global contact indices.
class EngineRange {
  final int id; // 1-based engine number (1..kEngineCount)
  final int start; // inclusive global index of the first owned contact
  final int end; // exclusive global index one past the last owned contact
  const EngineRange(this.id, this.start, this.end);

  int get size => end - start;
  bool get isEmpty => size <= 0;

  /// 1-based display numbers, e.g. engine 2 of 10000 → 501..1000.
  int get firstNumber => start + 1;
  int get lastNumber => end;

  @override
  bool operator ==(Object other) =>
      other is EngineRange && other.id == id && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(id, start, end);

  @override
  String toString() => 'EngineRange(id: $id, start: $start, end: $end)';
}

/// Deterministically splits `[0, count)` into [engines] contiguous, balanced,
/// non-overlapping ranges. Pure integer math — runs in microseconds even for
/// 100k contacts, so partitioning never becomes the bottleneck.
///
/// Examples (engines = 20):
///  * count = 10000 → every engine owns exactly 500 contacts.
///  * count = 10001 → engine 1 owns 501, engines 2..20 own 500.
///  * count = 7     → engines 1..7 own 1 contact, engines 8..20 own 0.
List<EngineRange> partitionWork(int count, {int engines = kEngineCount}) {
  if (count < 0) throw ArgumentError.value(count, 'count', 'must be >= 0');
  if (engines < 1) throw ArgumentError.value(engines, 'engines', 'must be >= 1');
  final base = count ~/ engines;
  final rem = count % engines;
  final out = <EngineRange>[];
  var cursor = 0;
  for (var e = 0; e < engines; e++) {
    final size = base + (e < rem ? 1 : 0);
    out.add(EngineRange(e + 1, cursor, cursor + size));
    cursor += size;
  }
  return out;
}

/// True when [ranges] cover `[0, count)` exactly once (no overlap, no gap).
bool partitionIsExact(List<EngineRange> ranges, int count) {
  if (ranges.isEmpty) return count == 0;
  var cursor = 0;
  for (final r in ranges) {
    if (r.start != cursor || r.end < r.start) return false;
    cursor = r.end;
  }
  return cursor == count;
}
