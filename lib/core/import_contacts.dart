import 'gen.dart';

class ImportedContact {
  final String name;
  final String phone;
  const ImportedContact({required this.name, required this.phone});

  Map<String, Object?> toMap() => {'name': name, 'phone': phone};
}

/// Parses plain lists, CSV rows and VCF/vCard records without a third-party service.
List<ImportedContact> parseContactImport(String input) {
  final text = input.replaceFirst('\uFEFF', '').trim();
  if (text.isEmpty) return const [];
  if (RegExp(r'BEGIN:VCARD', caseSensitive: false).hasMatch(text)) return _parseVCard(text);
  return _parseDelimited(text);
}

List<ImportedContact> _parseVCard(String text) {
  final unfolded = text.replaceAll(RegExp(r'\r?\n[ \t]+'), ' ');
  final contacts = <ImportedContact>[];
  String? name;
  final phones = <String>[];
  for (final line in unfolded.split(RegExp(r'\r?\n'))) {
    final trimmed = line.trim();
    final upper = trimmed.toUpperCase();
    if (upper == 'BEGIN:VCARD') {
      name = null;
      phones.clear();
    } else if (upper == 'END:VCARD') {
      for (final phone in phones) {
        final normalized = _digits(phone);
        if (validPhone(normalized)) contacts.add(ImportedContact(name: _unescape(name ?? ''), phone: normalized));
      }
      name = null;
      phones.clear();
    } else if (upper.startsWith('FN:')) {
      name = trimmed.substring(trimmed.indexOf(':') + 1).trim();
    } else if (upper.startsWith('N:') && (name == null || name!.isEmpty)) {
      final fields = trimmed.substring(trimmed.indexOf(':') + 1).split(';').map(_unescape).where((e) => e.isNotEmpty).toList();
      name = fields.reversed.join(' ');
    } else if (upper.startsWith('TEL')) {
      final colon = trimmed.indexOf(':');
      if (colon >= 0) phones.add(trimmed.substring(colon + 1).replaceFirst(RegExp(r'^tel:', caseSensitive: false), ''));
    }
  }
  return contacts;
}

List<ImportedContact> _parseDelimited(String text) {
  final rows = _csvRows(text);
  if (rows.isEmpty) return const [];
  final first = rows.first.map((e) => e.trim().toLowerCase()).toList();
  final phoneHeader = first.indexWhere((e) => const {'phone', 'mobile', 'telephone', 'tel', 'number', 'شماره'}.contains(e));
  final nameHeader = first.indexWhere((e) => const {'name', 'full name', 'contact', 'نام'}.contains(e));
  final hasHeader = phoneHeader >= 0 || nameHeader >= 0;
  final contacts = <ImportedContact>[];

  for (var rowIndex = hasHeader ? 1 : 0; rowIndex < rows.length; rowIndex++) {
    final row = rows[rowIndex].map((e) => e.trim()).toList();
    if (row.every((e) => e.isEmpty)) continue;
    var nameIndex = nameHeader;
    var phoneIndex = phoneHeader;
    if (!hasHeader) {
      final validIndices = <int>[];
      for (var i = 0; i < row.length; i++) {
        if (validPhone(_digits(row[i]))) validIndices.add(i);
      }
      if (validIndices.isEmpty) {
        final candidate = row.join(' ');
        for (final match in RegExp(r'\+?\d[\d\s().-]{5,}\d').allMatches(candidate)) {
          final digits = _digits(match.group(0)!);
          if (validPhone(digits)) contacts.add(ImportedContact(name: '', phone: digits));
        }
        continue;
      }
      phoneIndex = validIndices.first;
      nameIndex = List<int>.generate(row.length, (i) => i).firstWhere((i) => !validIndices.contains(i) && row[i].isNotEmpty, orElse: () => -1);
    }
    final name = nameIndex >= 0 && nameIndex < row.length ? row[nameIndex] : '';
    if (phoneIndex >= 0 && phoneIndex < row.length) {
      final phones = row[phoneIndex].split(RegExp(r'\s*[,;|]\s*'));
      for (final value in phones) {
        final phone = _digits(value);
        if (validPhone(phone)) contacts.add(ImportedContact(name: name, phone: phone));
      }
    } else {
      for (final cell in row) {
        final phone = _digits(cell);
        if (validPhone(phone)) contacts.add(ImportedContact(name: name, phone: phone));
      }
    }
  }
  return contacts;
}

String _digits(String value) => value.replaceAll(RegExp(r'[^0-9]'), '');

String _unescape(String value) => value
    .replaceAll(r'\n', ' ')
    .replaceAll(r'\N', ' ')
    .replaceAll(r'\,', ',')
    .replaceAll(r'\;', ';')
    .replaceAll(r'\\', r'\')
    .trim();

List<List<String>> _csvRows(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final char = text[i];
    if (char == '"') {
      if (quoted && i + 1 < text.length && text[i + 1] == '"') {
        cell.write('"');
        i++;
      } else {
        quoted = !quoted;
      }
    } else if (!quoted && (char == ',' || char == '\t' || char == ';')) {
      row.add(cell.toString());
      cell.clear();
    } else if (!quoted && (char == '\n' || char == '\r')) {
      if (char == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      row.add(cell.toString());
      cell.clear();
      rows.add(row);
      row = <String>[];
    } else {
      cell.write(char);
    }
  }
  row.add(cell.toString());
  if (row.any((e) => e.isNotEmpty)) rows.add(row);
  return rows;
}
