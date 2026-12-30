import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/l10n.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/features/habits/habit_amount.dart';
import 'package:focusflow_mobile/features/habits/habit_detail_screen.dart';
import 'package:focusflow_mobile/features/habits/habits_screen.dart';
import 'package:focusflow_mobile/features/today/today_habits.dart';
import 'package:focusflow_mobile/models/habit.dart';
import 'package:focusflow_mobile/providers/habits_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

/// Typing in how much of a habit was done, where + would have to be pressed 250 times.

class _Habits extends HabitsController {
  _Habits(super.ref, this.rows);
  final List<Habit> rows;
  final List<(String, num, num?, String?)> did = <(String, num, num?, String?)>[];
  @override
  Future<void> load() async => state = AsyncValue<List<Habit>>.data(rows);
  @override
  Future<SubmitOutcome> checkIn(String id, {num delta = 1, num? total, DateTime? day}) async {
    did.add((id, delta, total, day?.toIso8601String().substring(0, 10)));
    return SubmitOutcome.sent;
  }
}

Habit water(double today, {double target = 2000, String? unit = 'ml', Map<String, dynamic>? recent}) =>
    Habit.fromJson(<String, dynamic>{
      'id': 'h1',
      'name': 'Drink water',
      'icon': '💧',
      'goalType': 'amount',
      'targetAmount': target,
      'unit': unit,
      'recent': recent ?? <String, dynamic>{'2026-12-28': today},
      'stats': <String, dynamic>{'day': '2026-12-28', 'todayAmount': today},
    });

void main() {
  late _Habits habits;
  late DateTime now;
  setUp(() => now = DateTime(2026, 12, 28, 9)); // a Monday
  tearDown(() => L10n.choice = LanguageChoice.phone);

  Future<void> show(WidgetTester tester, Habit row,
      {Widget? home, Size size = const Size(360, 640), double textScale = 1}) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        habitsControllerProvider.overrideWith((Ref ref) => habits = _Habits(ref, <Habit>[row])),
        clockProvider.overrideWithValue(() => now),
        habitPendingStateProvider.overrideWithValue(const {}),
      ],
      child: MaterialApp(
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: home ?? const HabitsScreen(),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.pumpAndSettle();
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String what) async {
    await tester.enterText(find.byType(TextField), what);
    await tester.pumpAndSettle();
  }

  Finder button(String says) =>
      find.ancestor(of: find.text(says), matching: find.bySubtype<ButtonStyleButton>());
  bool isOn(WidgetTester tester, String says) =>
      tester.widget<ButtonStyleButton>(button(says)).onPressed != null;

  testWidgets('the number on the card asks how much, and adds it', (WidgetTester tester) async {
    await show(tester, water(1250));
    await tap(tester, find.text('1,250 / 2,000 ml today'));
    expect(find.byType(HabitDetailScreen), findsNothing, reason: 'the card itself opens that');
    expect(find.text('1,250 of 2,000 ml so far'), findsOneWidget);
    expect(find.text('Monday, December 28'), findsNothing, reason: 'that is today');
    final TextField field = tester.widget(find.byType(TextField));
    expect((field.autofocus, field.decoration!.labelText), (true, 'Amount (ml)'));
    expect(field.keyboardType, const TextInputType.numberWithOptions(decimal: true));

    await type(tester, '250');
    await tap(tester, button('Add, makes 1,500 ml'));
    expect(habits.did, <Object>[('h1', 250, null, '2026-12-28')]);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('or makes it that, for who reads the total from elsewhere', (WidgetTester tester) async {
    await show(tester, water(3000, target: 10000, unit: 'steps'));
    await tap(tester, find.text('3,000 / 10,000 steps today'));
    await type(tester, '7500');
    await tap(tester, button('Make it 7,500 steps'));
    expect(habits.did, <Object>[('h1', 4500, 7500, '2026-12-28')]);
  });

  testWidgets('a day can be taken back to nothing', (WidgetTester tester) async {
    await show(tester, water(1250));
    await tap(tester, find.text('1,250 / 2,000 ml today'));
    await type(tester, '0');
    expect(isOn(tester, 'Add'), isFalse);
    await tap(tester, button('Make it 0 ml'));
    expect(habits.did, <Object>[('h1', -1250, 0, '2026-12-28')]);
  });

  testWidgets('while there is nothing yet, one button does', (WidgetTester tester) async {
    await show(tester, water(0));
    await tap(tester, find.text('0 / 2,000 ml today'));
    expect(button('Make it this much'), findsNothing);
    await type(tester, '0.25');
    expect(button('Add, makes 0.25 ml'), findsOneWidget);
    // The key on the keyboard has only one thing to mean.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(habits.did, <Object>[('h1', 0.25, null, '2026-12-28')]);
  });

  testWidgets('the key on the keyboard does not choose between the two', (WidgetTester tester) async {
    await show(tester, water(1250));
    await tap(tester, find.text('1,250 / 2,000 ml today'));
    await type(tester, '250');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(habits.did, isEmpty);
    expect(button('Add, makes 1,500 ml'), findsOneWidget);
  });

  for (final String unclear in <String>['', '-5', 'many', '1,500', '2000000000000']) {
    testWidgets('"$unclear" is not counted', (WidgetTester tester) async {
      await show(tester, water(1250));
      await tap(tester, find.text('1,250 / 2,000 ml today'));
      await type(tester, unclear);
      expect((isOn(tester, 'Add'), isOn(tester, 'Make it this much')), (false, false));
      expect(find.text('1,500 can mean 1500 or 1.5. Write one of those.'),
          unclear == '1,500' ? findsOneWidget : findsNothing);
    });
  }

  testWidgets('on Today too, without opening the habit', (WidgetTester tester) async {
    await show(tester, water(1250),
        home: Scaffold(body: ListView(children: <Widget>[TodayHabits(today: now)])));
    await tap(tester, find.text('1,250/2,000 ml'));
    await type(tester, '250');
    await tap(tester, button('Add, makes 1,500 ml'));
    expect(habits.did, <Object>[('h1', 250, null, '2026-12-28')]);
    expect(find.byType(HabitDetailScreen), findsNothing);
  });

  testWidgets('and for a day that is over, where it says which', (WidgetTester tester) async {
    await show(tester, water(0, recent: <String, dynamic>{'2026-12-26': 500}),
        home: const HabitDetailScreen(habitId: 'h1'), size: const Size(360, 1200));
    await tap(tester, find.byKey(const ValueKey<String>('2026-12-26')));
    await tap(tester, find.text('500 / 2,000 ml'));
    expect(find.descendant(of: find.byType(BottomSheet), matching: find.text('Saturday, December 26')),
        findsOneWidget);
    await type(tester, '1800');
    await tap(tester, button('Make it 1,800 ml'));
    expect(habits.did, <Object>[('h1', 1300, 1800, '2026-12-26')]);
  });

  // The keyboard leaves the page behind the sheet so little room that a list lets go of
  // the very row that was touched.
  for (final Widget page in <Widget>[
    const HabitDetailScreen(habitId: 'h1'),
    const HabitsScreen(),
    Scaffold(
        body: ListView(children: <Widget>[
      const SizedBox(height: 480),
      TodayHabits(today: DateTime(2026, 12, 28)),
    ])),
  ]) {
    testWidgets('what was typed is counted under a tall keyboard, on ${page.runtimeType}',
        (WidgetTester tester) async {
      await show(tester, water(1250), home: page);
      await tester.scrollUntilVisible(find.byType(HabitAmount), 200,
          scrollable: find.byType(Scrollable).first);
      await tap(tester, find.byType(HabitAmount));
      tester.view.viewInsets = const FakeViewPadding(bottom: 600);
      await tester.pumpAndSettle();
      expect(find.byType(HabitAmount), findsNothing);
      tester.view.viewInsets = const FakeViewPadding(bottom: 340);
      await type(tester, '250');
      await tap(tester, button('Add, makes 1,500 ml'));
      expect(habits.did, <Object>[('h1', 250, null, '2026-12-28')]);
    });
  }

  testWidgets('in Indonesian, with its own way of writing numbers', (WidgetTester tester) async {
    L10n.choice = LanguageChoice.id;
    await show(tester, water(1.5, target: 42.195, unit: null));
    await tap(tester, find.textContaining('1,5 / 42,2'));
    expect(find.text('1,5 dari 42,2 sejauh ini'), findsOneWidget);
    await type(tester, '10.000');
    expect(find.text('10.000 bisa berarti 10000 atau 10. Tulis salah satunya.'), findsOneWidget);
    await type(tester, '0,125');
    expect(button('Jadikan 0,125'), findsOneWidget); // in full
    await tap(tester, button('Tambah, jadi 1,625'));
    expect(habits.did, <Object>[('h1', 0.125, null, '2026-12-28')]);
  });

  testWidgets('it counts for the day on which it was opened', (WidgetTester tester) async {
    now = DateTime(2026, 12, 28, 23, 59);
    await show(tester, water(1250));
    await tap(tester, find.text('1,250 / 2,000 ml today'));
    await type(tester, '250');
    now = DateTime(2026, 12, 29, 0, 1);
    await tap(tester, button('Add, makes 1,500 ml'));
    expect(habits.did, <Object>[('h1', 250, null, '2026-12-28')]);
  });

  for (final double scale in <double>[1, 1.3, 2]) {
    testWidgets('it fits a small phone with its keyboard, at $scale', (WidgetTester tester) async {
      await show(tester, water(1250, target: 1e12, unit: 'millilitres of tea'),
          size: const Size(320, 640), textScale: scale);
      await tap(tester, find.textContaining('1,250 / '));
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await type(tester, '250.125');
      expect(tester.takeException(), isNull);
      await tap(tester, button('Make it 250.125 millilitres of tea'));
      expect(habits.did.single.$3, 250.125);
    });
  }
}
