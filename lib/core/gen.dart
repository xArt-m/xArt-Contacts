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
  return index == 0 ? b : '$b ${index + 1}';
}


/// One imported contact: cleaned digit-only [number] (leading zeros kept) + optional [name].
class ImportEntry {
  final String number;
  final String name;
  const ImportEntry(this.number, this.name);
}

/// Parses pasted TXT / CSV / VCF text into import entries.
/// Rules (deliberately simple + predictable):
///  - VCF: `FN:`/`N:` set the pending name, `TEL...:<value>` is the number.
///  - CSV/plain: each non-empty line is examined; if it contains commas, the first
///    field that looks like a phone number (>=7 digits, mostly digits) wins and the
///    first other alphabetic field becomes the name.
///  - Numbers are cleaned to digits only and must be 7..15 digits; duplicates inside
///    the pasted text are dropped (first occurrence kept) and counted separately.
({List<ImportEntry> entries, int invalid, int duplicates}) parseImportText(String text) {
  final entries = <ImportEntry>[];
  var invalid = 0;
  var duplicates = 0;
  final seen = <String>{};
  String pendingName = '';
  final telRe = RegExp(r'^[^:]{0,40}TEL[^:]*:(.*)$', caseSensitive: false);
  final digitsOf = (String s) => s.replaceAll(RegExp(r'\D'), '');

  for (final rawLine in text.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    final upper = line.toUpperCase();
    if (upper.startsWith('BEGIN:') || upper.startsWith('END:') || upper.startsWith('VERSION') || upper.startsWith('PHOTO')) continue;
    if (upper.startsWith('FN:')) {
      pendingName = line.substring(3).trim();
      continue;
    }
    if (upper.startsWith('N:')) {
      pendingName = line.substring(2).replaceAll(';', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
      continue;
    }
    String candidate = line;
    final m = telRe.firstMatch(line);
    if (m != null) candidate = m.group(1) ?? line;

    String? csvName;
    String numberField = candidate;
    if (candidate.contains(',')) {
      final fields = candidate.split(',');
      String? picked;
      for (final f in fields) {
        final d = digitsOf(f);
        final digitRatio = f.isEmpty ? 0.0 : d.length / f.length;
        if (d.length >= 7 && digitRatio >= 0.6) {
          picked = f;
          break;
        }
      }
      if (picked != null) {
        numberField = picked;
        for (final f in fields) {
          if (f == picked) continue;
          final t = f.trim();
          if (t.isNotEmpty && RegExp(r'[A-Za-z\u0600-\u06FF]').hasMatch(t) && digitsOf(t).length < 7) {
            csvName = t;
            break;
          }
        }
      }
    }

    final digits = digitsOf(numberField);
    if (digits.length < 7 || digits.length > 15) {
      invalid++;
      continue;
    }
    if (!seen.add(digits)) {
      duplicates++;
      continue;
    }
    final name = pendingName.isNotEmpty ? pendingName : (csvName ?? '');
    entries.add(ImportEntry(digits, name));
    pendingName = '';
  }
  return (entries: entries, invalid: invalid, duplicates: duplicates);
}
