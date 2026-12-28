import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/core/theme.dart';
import 'package:focusflow_mobile/features/settings/focus_settings_section.dart';
import 'package:focusflow_mobile/models/dashboard.dart';
import 'package:focusflow_mobile/models/user.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/dashboard_provider.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
import 'package:focusflow_mobile/widgets/focus_today.dart';

/// The four numbers in Settings, and how far today is.

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth() : super(const AuthState(status: AuthStatus.authenticated));
  final List<Map<String, dynamic>> saved = <Map<String, dynamic>>[];
  ApiException? fails;

  @override
  Future<void> saveFocusSettings(Map<String, dynamic> body) async {
    if (fails != null) throw fails!;
    saved.add(body);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Dashboard extends StateNotifier<AsyncValue<DashboardSummary>> implements DashboardController {
  _Dashboard(int minutes)
      : super(AsyncValue<DashboardSummary>.data(DashboardSummary.fromJson(<String, dynamic>{
          'day': '2026-12-28',
          'focusMinutesToday': minutes,
        })));

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late _Auth auth;
  late ProviderContainer app;

  Future<void> show(WidgetTester tester, Widget child,
      {int focused = 0, int? goal, double textScale = 1}) async {
    tester.view
      ..physicalSize = const Size(360, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        authControllerProvider.overrideWith((Ref ref) => auth = _Auth()),
        dashboardControllerProvider.overrideWith((Ref ref) => _Dashboard(focused)),
        focusSettingsProvider.overrideWith((Ref ref) => FocusSettings(goalMin: goal)),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 28, 9)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? screen) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: screen!,
        ),
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ));
    await tester.pumpAndSettle();
    app = ProviderScope.containerOf(tester.element(find.byType(SingleChildScrollView)));
    app.read(authControllerProvider); // made when first asked for
  }

  Finder field(String label) => find.widgetWithText(TextField, label);
  String typed(WidgetTester tester, String label) =>
      tester.widget<TextField>(field(label)).controller!.text;
  Future<void> save(WidgetTester tester) async {
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
  }

  group('the form', () {
    Future<void> form(WidgetTester tester) async {
      await show(tester, const FocusSettingsSection(), goal: null);
      auth.saved.clear();
    }

    testWidgets('shows what is set, and sends all four', (WidgetTester tester) async {
      await form(tester);
      expect(typed(tester, 'Focus (minutes)'), '25');
      expect(typed(tester, 'Focus in a day (minutes)'), '');
      await tester.enterText(field('Focus (minutes)'), '50');
      await tester.enterText(field('Focus in a day (minutes)'), '120');
      await save(tester);
      expect(auth.saved.single, <String, dynamic>{
        'focusMin': 50,
        'shortBreakMin': 5,
        'longBreakMin': 15,
        'focusGoalMin': 120,
      });
      expect(find.text('Saved'), findsOneWidget);

      await tester.enterText(field('Focus in a day (minutes)'), '');
      await save(tester);
      expect(auth.saved.last['focusGoalMin'], isNull);
    });

    testWidgets('says which number cannot be, as the web does', (WidgetTester tester) async {
      await form(tester);
      for (final (String label, int most) in <(String, int)>[
        ('Focus (minutes)', 240),
        ('Short break (minutes)', 120),
        ('Long break (minutes)', 120),
        ('Focus in a day (minutes)', 1440),
      ]) {
        final String before = typed(tester, label);
        for (final String wrong in <String>['0', '${most + 1}', '2.5']) {
          await tester.enterText(field(label), wrong);
          await save(tester);
          expect(find.text('1 to $most minutes'), findsOneWidget, reason: '$label $wrong');
        }
        await tester.enterText(field(label), '$most');
        await tester.pumpAndSettle(); // the message fades away
        expect(find.text('1 to $most minutes'), findsNothing);
        await tester.enterText(field(label), before);
      }
      expect(auth.saved, isEmpty);
      await tester.enterText(field('Focus (minutes)'), '');
      await save(tester);
      expect(auth.saved, isEmpty);
    });

    testWidgets('keeps what was typed when there is no connection', (WidgetTester tester) async {
      await form(tester);
      auth.fails = ApiException('Could not reach the server.');
      await tester.enterText(field('Focus (minutes)'), '45');
      await save(tester);
      expect(find.text('No connection, so nothing was saved. Try again when you are online.'),
          findsOneWidget);
      expect(typed(tester, 'Focus (minutes)'), '45');
    });

    testWidgets('says that an older server has to be updated', (WidgetTester tester) async {
      await form(tester);
      auth.fails = ApiException('Request failed (405).', statusCode: 405, hadResponse: true);
      await save(tester);
      expect(find.text('The server has to be updated before this can be saved.'), findsOneWidget);
    });

    testWidgets('follows the account, but not over what is being typed',
        (WidgetTester tester) async {
      await form(tester);
      await tester.enterText(field('Focus (minutes)'), '45');
      app.read(focusSettingsProvider.notifier).state =
          const FocusSettings(focusMin: 30, shortBreakMin: 8);
      await tester.pump();
      expect(typed(tester, 'Focus (minutes)'), '45');
      expect(typed(tester, 'Short break (minutes)'), '8');
    });

    testWidgets('fits with large text', (WidgetTester tester) async {
      await show(tester, const FocusSettingsSection(), textScale: 2);
      expect(tester.takeException(), isNull);
    });
  });

  group('today', () {
    for (final (int done, int? goal, String? says, double? bar) in <(int, int?, String?, double?)>[
      (50, 120, '50m of 2h focus today, 1h 10m to go', 50 / 120),
      (0, 120, '0m of 2h focus today, 2h to go', 0),
      (125, 120, '2h 5m of focus today. That is your goal.', 1),
      (120, 120, '2h of focus today. That is your goal.', 1),
      (50, null, '50m of focus today', null),
      (0, null, null, null),
    ]) {
      testWidgets('$done of $goal', (WidgetTester tester) async {
        await show(tester, const FocusToday(), focused: done, goal: goal, textScale: 2);
        if (says == null) {
          expect(find.byType(Text), findsNothing);
        } else {
          expect(find.text(says), findsOneWidget);
        }
        if (bar == null) {
          expect(find.byType(LinearProgressIndicator), findsNothing);
        } else {
          expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, bar);
        }
        expect(tester.takeException(), isNull);
      });
    }
  });
}
