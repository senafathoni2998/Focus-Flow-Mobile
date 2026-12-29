import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/core/theme.dart';
import 'package:focusflow_mobile/features/settings/account_section.dart';
import 'package:focusflow_mobile/models/user.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';

/// Name and password in Settings.

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth()
      : super(AuthState(
            status: AuthStatus.authenticated,
            user: User(id: 'u1', email: 'u1', name: 'Ann')));
  final List<Object> did = <Object>[];
  ApiException? fails;

  @override
  Future<void> saveProfile(Map<String, dynamic> body) async {
    if (fails != null) throw fails!;
    did.add(body);
  }

  @override
  Future<void> changePassword(String password, String? newPassword) async {
    if (fails != null) throw fails!;
    did.add('$password > $newPassword');
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late _Auth auth;

  Future<void> show(WidgetTester tester, {double textScale = 1}) async {
    tester.view
      ..physicalSize = const Size(360, 1400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        authControllerProvider.overrideWith((Ref ref) => auth = _Auth()),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? screen) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: screen!,
        ),
        home: const Scaffold(body: SingleChildScrollView(child: AccountSection())),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.widgetWithText(TextField, label);
  String typed(WidgetTester tester, String label) =>
      tester.widget<TextField>(field(label)).controller!.text;
  Future<void> press(WidgetTester tester, String label) async {
    await tester.ensureVisible(find.text(label));
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  Future<void> passwords(WidgetTester tester, String now, [String next = '']) async {
    await tester.enterText(field('Current password'), now);
    await tester.enterText(field('New password'), next);
  }

  testWidgets('the name is saved', (WidgetTester tester) async {
    await show(tester);
    expect(typed(tester, 'Name'), 'Ann');
    await tester.enterText(field('Name'), ' Annie ');
    await press(tester, 'Save name');
    expect(auth.did.single, <String, dynamic>{'name': 'Annie'});
    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('a password is changed, and the fields are emptied', (WidgetTester tester) async {
    await show(tester);
    for (final String label in <String>['Current password', 'New password']) {
      expect(tester.widget<TextField>(field(label)).obscureText, isTrue, reason: label);
    }
    await passwords(tester, 'secret', 'sesame');
    await press(tester, 'Change password');
    expect(auth.did.single, 'secret > sesame');
    expect(find.text('Password changed. Your other devices are signed out.'), findsOneWidget);
    expect(typed(tester, 'Current password'), isEmpty);
    expect(typed(tester, 'New password'), isEmpty);

    await passwords(tester, 'sesame', 'ignored');
    await press(tester, 'Only sign out other devices');
    expect(auth.did.last, 'sesame > null');
    expect(find.text('Your other devices are signed out.'), findsOneWidget);
  });

  testWidgets('what is missing is said before anything is sent', (WidgetTester tester) async {
    await show(tester);
    await press(tester, 'Change password');
    expect(find.text('Enter your current password.'), findsOneWidget);
    await passwords(tester, 'secret', '12345');
    await press(tester, 'Change password');
    expect(find.text('A new password has at least 6 characters.'), findsOneWidget);
    expect(auth.did, isEmpty);
  });

  testWidgets('what went wrong is said', (WidgetTester tester) async {
    await show(tester);
    for (final (int? status, String says) in <(int?, String)>[
      (401, 'Wrong password.'),
      (429, 'Too many tries. Wait a while and try again.'),
      (404, 'The server has to be updated before this can be done.'),
      (405, 'The server has to be updated before this can be done.'),
      (null, 'No connection, so nothing was changed.'),
    ]) {
      auth.fails = ApiException('no',
          statusCode: status,
          hadResponse: status != null,
          neverConnected: status == null);
      await passwords(tester, 'secret', 'sesame');
      await press(tester, 'Change password');
      expect(find.text(says), findsOneWidget, reason: '$status');
      expect(typed(tester, 'Current password'), 'secret');
    }
  });

  // The request went out, so the server may have done it.
  testWidgets('a password whose answer never came may have been changed',
      (WidgetTester tester) async {
    await show(tester);
    auth.fails = ApiException('The server took too long to respond.');
    await passwords(tester, 'secret', 'sesame');
    await press(tester, 'Change password');
    expect(
        find.text('No answer from the server, so your password may or may not have been '
            'changed. If the old one no longer works, sign in again with the new one.'),
        findsOneWidget);
    await press(tester, 'Only sign out other devices');
    expect(
        find.text('No answer from the server, so your other devices may or may not have been '
            'signed out. If you are signed out here too, sign in again with your password.'),
        findsOneWidget);
  });

  testWidgets('says that both buttons stop the calendar link of the web',
      (WidgetTester tester) async {
    await show(tester);
    expect(
        find.text('Both buttons sign out your other browsers and phones, and stop the '
            'calendar link of the web.'),
        findsOneWidget);
  });

  testWidgets('fits with large text', (WidgetTester tester) async {
    await show(tester, textScale: 2);
    expect(tester.takeException(), isNull);
  });
}
