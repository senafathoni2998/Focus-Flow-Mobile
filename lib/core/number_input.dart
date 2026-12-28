/// The number in a text field, or null when it is not clear which.
///
/// Much of the world writes 1,5 for one and a half. Before three digits the comma may
/// just as well be one of thousands.
double? readNumber(String text) {
  final String typed = text.trim();
  if (RegExp(r',\d{3}$').hasMatch(typed)) return null;
  return double.tryParse(typed.replaceAll(',', '.'));
}

/// [value] as it would be typed: 8 and not 8.0, and never rounded.
String numberToEdit(double value) => value.toString().replaceFirst(RegExp(r'\.0$'), '');
