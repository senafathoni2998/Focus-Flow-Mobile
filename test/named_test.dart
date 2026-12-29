import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/widgets/common.dart';

/// A title in a message: enough to know which one it is.
void main() {
  test('is whole when it is short', () {
    for (final String title in <String>['Buy milk', 'Call the plumber about it today.']) {
      expect(named(title), title);
    }
  });

  test('is cut after a word when it is long', () {
    expect(named('Send the quarterly figures to the accountant'), 'Send the quarterly figures to…');
    expect(named('Call the plumber about it today, or tomorrow'), 'Call the plumber about it today…');
  });

  test('is cut anyway when it is one long word', () {
    expect(named('https://example.com/a/very/long/address/of/a/page'),
        'https://example.com/a/very/long…');
  });

  test('does not lose most of itself to that', () {
    expect(named('Read https://example.com/averylongaddress'), 'Read https://example.com/averyl…');
  });

  test('is never cut in the middle of a character', () {
    const String family = '👨‍👩‍👧‍👦';
    final String said = named(family * 40);
    expect(said.characters.length, 32);
    expect(said, '${family * 31}…');
  });
}
