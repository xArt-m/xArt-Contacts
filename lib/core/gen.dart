/// Pure helpers (also unit-tested): validation, naming and phone preview for generated contacts.
const int kMaxPerRun = 100000;
const int kMaxRange = 100000;
const int kDefaultCount = 10000;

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
  if (b.contains('{n}')) return b.replaceAll('{n}', '${index + 1}');
  return index == 0 ? b : '$b ${index + 1}';
}
