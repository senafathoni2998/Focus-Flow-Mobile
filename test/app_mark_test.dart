import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/app.dart';
import 'package:focusflow_mobile/features/auth/login_screen.dart';
import 'package:focusflow_mobile/features/focus/spiral.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';

/// The spiral of the icon, where the app says its name.

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth() : super(const AuthState(status: AuthStatus.unknown));
  void signedOut() => state = const AuthState(status: AuthStatus.unauthenticated);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  testWidgets('the app carries the spiral of its icon while it starts, and where one signs in',
      (WidgetTester tester) async {
    final _Auth auth = _Auth();
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[authControllerProvider.overrideWith((Ref ref) => auth)],
      child: const FocusFlowApp(),
    ));
    await tester.pump();

    void expectMark() {
      final Finder mark = find.byWidgetPredicate(
          (Widget w) => w is CustomPaint && w.painter is SpiralPainter);
      expect(mark, findsOneWidget);
      expect(mark, paints..path(color: Colors.white));
      final Size size = tester.getSize(mark);
      expect(size.width, size.height, reason: 'not as wide as the fields under it');
      expect(size.width, inInclusiveRange(56, 80));
      expect(find.text('✅'), findsNothing);
    }

    expect(find.byType(LoginScreen), findsNothing);
    expectMark();
    auth.signedOut();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(LoginScreen), findsOneWidget);
    expectMark();
  });
}
