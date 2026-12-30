import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/l10n.dart';
import 'package:focusflow_mobile/core/number_input.dart';

/// Numbers as people type them, in both languages of the app.

void main() {
  tearDown(() => L10n.choice = LanguageChoice.phone);

  for (final (LanguageChoice language, Map<String, double?> read) in <(LanguageChoice, Map<String, double?>)>[
    (LanguageChoice.en, <String, double?>{
      '8': 8, ' 8 ': 8, '1.5': 1.5, '1,5': 1.5, '42.195': 42.195, '1.500': 1.5, '0,125': 0.125, //
      '2,500,000': 2500000, '2.500.000': 2500000, '1,500.5': 1500.5, '1.500,5': 1500.5, //
      '1,500': null, '': null, 'many': null, '1.2.3': null, '1,2,3': null, '-': null, '2,500,00': null, //
    }),
    (LanguageChoice.id, <String, double?>{
      '8': 8, '1.5': 1.5, '1,5': 1.5, '42,195': 42.195, '1,500': 1.5, '0.125': 0.125, //
      '2.500.000': 2500000, '2,500,000': 2500000, '1.500,5': 1500.5, '1,500.5': 1500.5, //
      '1.500': null, '10.000': null, '42.195': null, '': null, '1.2.3': null, //
    }),
  ]) {
    test('what is read, in ${language.name}', () {
      L10n.choice = language;
      expect(<String, double?>{for (final String typed in read.keys) typed: readNumber(typed)}, read);
    });
  }

  test('what can be read in two ways is asked again, with both of them', () {
    L10n.choice = LanguageChoice.en;
    expect(twoWays('1,500'), '1,500 can mean 1500 or 1.5. Write one of those.');
    for (final String clear in <String>['1.500', '2,500,000', '8', '', 'many']) {
      expect(twoWays(clear), isNull, reason: clear);
    }
    L10n.choice = LanguageChoice.id;
    expect(twoWays('10.000'), '10.000 bisa berarti 10000 atau 10. Tulis salah satunya.');
    expect(twoWays('42.195'), '42.195 bisa berarti 42195 atau 42,195. Tulis salah satunya.');
    expect(twoWays('42,195'), isNull);
  });

  test('the nought that a field begins with changes nothing', () {
    L10n.choice = LanguageChoice.id;
    expect(<double?>[readNumber('05'), readNumber('02.500.000'), readNumber('01,5'), readNumber('00')],
        <double?>[5, 2500000, 1.5, 0]);
    expect(readNumber('010.000'), isNull);
    expect(twoWays('010.000'), '10.000 bisa berarti 10000 atau 10. Tulis salah satunya.');
  });

  test('a number is written so that it is read as the same', () {
    for (final LanguageChoice language in <LanguageChoice>[LanguageChoice.en, LanguageChoice.id]) {
      L10n.choice = language;
      for (final double n in <double>[0, 8, 1.5, 42.195, 1500, 10000, 2500000, 0.125, 1500.125]) {
        expect(readNumber(numberToEdit(n)), n, reason: '${language.name} $n');
      }
    }
    expect(numberToEdit(42.195), '42,195'); // in Indonesian, as on its card
  });

  test('large ones are shown in groups of three, and no more than two decimals', () {
    String said(double n) => tr.number(n);
    L10n.choice = LanguageChoice.en;
    expect(<double>[8, 42.195, 1500, 2500000, 0.25].map(said), <String>['8', '42.2', '1,500', '2,500,000', '0.25']);
    L10n.choice = LanguageChoice.id;
    expect(<double>[8, 42.195, 1500, 2500000, 0.25].map(said), <String>['8', '42,2', '1.500', '2.500.000', '0,25']);
    // In full where somebody has to agree to it.
    expect(<double>[42.195, 7500, 0.125].map((double n) => tr.number(n, exact: true)),
        <String>['42,195', '7.500', '0,125']);
  });
}
