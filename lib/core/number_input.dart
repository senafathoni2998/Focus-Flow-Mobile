import 'l10n.dart';

/// 2,500,000 and 1,500.5 as in English, or 2.500.000 and 1.500,5 as in Indonesian.
final RegExp _byCommas = RegExp(r'^\d{1,3}(?:(?:,\d{3}){2,}(?:\.\d+)?|,\d{3}\.\d+)$');
final RegExp _byPoints = RegExp(r'^\d{1,3}(?:(?:\.\d{3}){2,}(?:,\d+)?|\.\d{3},\d+)$');

/// 1,500 and 1.500: fifteen hundred, or one and a half? 0,125 leaves no doubt.
final RegExp _thousand = RegExp(r'^[1-9]\d{0,2}([.,])\d{3}$');

/// The language of the app says which it is, but only when it speaks for a decimal: people
/// write their thousands in the way of the other as well, and nobody would see the mistake.
bool _isUnclear(String typed) =>
    switch (_thousand.firstMatch(typed)?[1]) { null => false, ',' => !tr.isIndonesian, _ => tr.isIndonesian };

/// Without the nought that stood in the field: 010.000 is 10.000.
String _trimmed(String text) => text.trim().replaceFirst(RegExp(r'^0+(?=\d)'), '');

/// The number in a text field, or null when there is none or it is not clear which.
double? readNumber(String text) {
  final String typed = _trimmed(text);
  if (_byCommas.hasMatch(typed)) return double.parse(typed.replaceAll(',', ''));
  if (_byPoints.hasMatch(typed)) {
    return double.parse(typed.replaceAll('.', '').replaceFirst(',', '.'));
  }
  return _isUnclear(typed) ? null : double.tryParse(typed.replaceAll(',', '.'));
}

/// What to say when [readNumber] could not tell which of two numbers is meant.
String? twoWays(String text) {
  final String typed = _trimmed(text);
  if (!_isUnclear(typed)) return null;
  return tr('{text} can mean {whole} or {part}. Write one of those.', {
    'text': typed,
    'whole': typed.replaceAll(RegExp('[.,]'), ''),
    'part': numberToEdit(double.parse(typed.replaceFirst(',', '.'))),
  });
}

/// [value] as it would be typed: 8 and not 8.0, and never rounded.
String numberToEdit(double value) {
  final String typed = value.toString().replaceFirst(RegExp(r'\.0$'), '');
  return tr.isIndonesian ? typed.replaceFirst('.', ',') : typed;
}
