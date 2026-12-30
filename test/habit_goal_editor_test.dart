import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/l10n.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/features/goals/goals_screen.dart';
import 'package:focusflow_mobile/features/habits/habits_screen.dart';
import 'package:focusflow_mobile/models/goal.dart';
import 'package:focusflow_mobile/models/habit.dart';
import 'package:focusflow_mobile/providers/goals_provider.dart';
import 'package:focusflow_mobile/providers/habits_provider.dart';

/// What the two forms with amounts in them send.

class _Habits extends HabitsController {
  _Habits(super.ref, this.saved);
  final List<Map<String, dynamic>> saved;
  @override
  Future<void> load() async {}
  @override
  Future<SubmitOutcome> update(String id, Map<String, dynamic> body) async {
    saved.add(body);
    return SubmitOutcome.sent;
  }

  @override
  Future<SubmitOutcome> archive(String id) => update(id, <String, dynamic>{'archived': true});
  @override
  Future<SubmitOutcome> unarchive(String id) => update(id, <String, dynamic>{'archived': false});
}

class _Goals extends GoalsController {
  _Goals(super.ref, this.saved);
  final List<Map<String, dynamic>> saved;
  @override
  Future<void> load() async {}
  @override
  Future<SubmitOutcome> create(Map<String, dynamic> body) => update('new', body);
  @override
  Future<SubmitOutcome> update(String id, Map<String, dynamic> body) async {
    saved.add(body);
    return SubmitOutcome.sent;
  }

  @override
  Future<SubmitOutcome> setStatus(String id, String status) =>
      update(id, <String, dynamic>{'status': status});
  @override
  Future<SubmitOutcome> delete(String id) async => SubmitOutcome.deferred;
}

void main() {
  late List<Map<String, dynamic>> saved;

  Future<void> open(WidgetTester tester, Widget editor) async {
    saved = <Map<String, dynamic>>[];
    tester.view.physicalSize = const Size(800, 2400); // the whole form at once
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        habitsControllerProvider.overrideWith((Ref ref) => _Habits(ref, saved)),
        goalsControllerProvider.overrideWith((Ref ref) => _Goals(ref, saved)),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => editor)),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  final Widget habit = HabitEditorScreen(
    habit: Habit.fromJson(<String, dynamic>{
      'id': 'h1',
      'name': 'Drink water',
      'goalType': 'amount',
      'targetAmount': 8,
      'unit': 'glasses',
    }),
  );
  final Widget goal = GoalEditorScreen(
    goal: Goal.fromJson(<String, dynamic>{
      'id': 'g1',
      'title': 'Run',
      'progressType': 'numeric',
      'targetValue': 42.195,
      'unit': 'km',
    }),
  );

  const String twoReadings = '1,500 can mean 1500 or 1.5. Write one of those.';
  Finder field(String label) => find.widgetWithText(TextField, label);
  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(FilledButton, 'Save changes'));
    await tester.pumpAndSettle();
  }

  testWidgets('the unit of a habit can be taken away', (WidgetTester tester) async {
    await open(tester, habit);
    await tester.enterText(field('Unit (e.g. glasses)'), '');
    await save(tester);
    expect(saved.single, containsPair('unit', ''));
  });

  for (final (Widget form, String label, String key) in <(Widget, String, String)>[
    (habit, 'Daily target', 'targetAmount'),
    (goal, 'Target', 'targetValue'),
  ]) {
    group(key, () {
      testWidgets('is left as it was', (WidgetTester tester) async {
        await open(tester, form);
        final String shown = tester.widget<TextField>(field(label)).controller!.text;
        expect(shown, key == 'targetValue' ? '42.195' : '8');
        await save(tester);
        expect(saved.single[key], key == 'targetValue' ? 42.195 : 8);
      });

      testWidgets('takes 1,5 for one and a half', (WidgetTester tester) async {
        await open(tester, form);
        await tester.enterText(field(label), '1,5');
        await save(tester);
        expect(saved.single[key], 1.5);
      });

      for (final String unclear in <String>['', 'many', '0', '1,500']) {
        testWidgets('asks again for "$unclear"', (WidgetTester tester) async {
          await open(tester, form);
          await tester.enterText(field(label), unclear);
          await save(tester);
          expect(saved, isEmpty);
          expect(find.text(unclear == '1,500' ? twoReadings : 'Enter a positive target value'),
              findsOneWidget);
        });
      }
    });
  }

  group('how far a goal is', () {
    Widget at(double value) => GoalEditorScreen(
          goal: Goal.fromJson(<String, dynamic>{
            'id': 'g3',
            'title': 'Run',
            'progressType': 'numeric',
            'targetValue': 100,
            'currentValue': value,
            'unit': 'km',
          }),
        );

    testWidgets('is shown, and only sent when it was changed here', (WidgetTester tester) async {
      await open(tester, at(42.195));
      expect(tester.widget<TextField>(field('So far')).controller!.text, '42.195');
      await tester.enterText(field('Goal title'), 'Run more');
      await save(tester);
      // It may have gone up elsewhere in the meantime.
      expect(saved.single, isNot(contains('currentValue')));
      expect(saved.single['title'], 'Run more');
    });

    for (final (String typed, num sent) in <(String, num)>[('44,5', 44.5), ('0', 0)]) {
      testWidgets('can be set to $typed', (WidgetTester tester) async {
        await open(tester, at(42.195));
        await tester.enterText(field('So far'), typed);
        await save(tester);
        expect(saved.single['currentValue'], sent);
      });
    }

    for (final String unclear in <String>['', 'many', '-1', '1,500']) {
      testWidgets('is asked again for "$unclear"', (WidgetTester tester) async {
        await open(tester, at(3));
        await tester.enterText(field('So far'), unclear);
        await save(tester);
        expect(saved, isEmpty);
        expect(find.text(unclear == '1,500' ? twoReadings : 'Enter how far you are: 0 or more'),
            findsOneWidget);
      });
    }

    testWidgets('a new goal starts where one is already', (WidgetTester tester) async {
      await open(tester, const GoalEditorScreen());
      await tester.enterText(field('Goal title'), 'Read');
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('A number (e.g. 10 books)').last);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field('So far')).controller!.text, '0');
      await tester.enterText(field('So far'), '3');
      await tester.enterText(field('Target'), '12');
      await tester.tap(find.widgetWithText(FilledButton, 'Create goal'));
      await tester.pumpAndSettle();
      expect(saved.single, containsPair('currentValue', 3));
      expect(saved.single, containsPair('targetValue', 12));
    });

    group('a percentage goes by the same rule:', () {
      final Widget byHand = GoalEditorScreen(
        goal: Goal.fromJson(<String, dynamic>{
          'id': 'g4', 'title': 'Paint', 'progressType': 'manual', 'manualProgress': 40, //
        }),
      );

      testWidgets('left alone', (WidgetTester tester) async {
        await open(tester, byHand);
        await tester.enterText(field('Goal title'), 'Paint the hall');
        await save(tester);
        expect(saved.single, isNot(contains('manualProgress')));
      });

      testWidgets('moved', (WidgetTester tester) async {
        await open(tester, byHand);
        await tester.tapAt(tester.getCenter(find.byType(Slider)));
        await save(tester);
        expect(saved.single['manualProgress'], 50);
      });
    });
  });

  for (final (Widget form, String label) in <(Widget, String)>[
    (habit, 'Daily target'),
    (goal, 'Target'),
    (goal, 'So far'),
  ]) {
    testWidgets('"$label" has a key for one and a half', (WidgetTester tester) async {
      await open(tester, form);
      expect(tester.widget<TextField>(field(label)).keyboardType,
          const TextInputType.numberWithOptions(decimal: true));
    });
  }

  group('in Indonesian', () {
    setUp(() => L10n.choice = LanguageChoice.id);
    tearDown(() => L10n.choice = LanguageChoice.phone);
    Future<void> simpan(WidgetTester tester) async {
      await tester.tap(find.widgetWithText(FilledButton, 'Simpan perubahan'));
      await tester.pumpAndSettle();
    }

    testWidgets('a distance is written with a comma, and stays what it was', (WidgetTester tester) async {
      await open(tester, goal);
      expect(tester.widget<TextField>(field('Target')).controller!.text, '42,195');
      await simpan(tester);
      expect(saved.single['targetValue'], 42.195);
    });

    testWidgets('10.000 steps are not ten', (WidgetTester tester) async {
      await open(tester, habit);
      await tester.enterText(field('Target harian'), '10.000');
      await simpan(tester);
      expect(saved, isEmpty);
      expect(find.text('10.000 bisa berarti 10000 atau 10. Tulis salah satunya.'), findsOneWidget);
    });

    testWidgets('what was saved up is read as it is written', (WidgetTester tester) async {
      await open(tester, goal);
      await tester.enterText(field('Target'), '10.000.000');
      await tester.enterText(field('Sejauh ini'), '2.500.000');
      await simpan(tester);
      expect((saved.single['targetValue'], saved.single['currentValue']), (10000000, 2500000));
    });
  });

  testWidgets('a habit says how far it counts, before the server refuses it',
      (WidgetTester tester) async {
    await open(tester, habit);
    await tester.enterText(field('Daily target'), '2000');
    await save(tester);
    expect(saved, isEmpty);
    expect(find.text('A habit counts to 1,000 at most'), findsOneWidget);
    await tester.enterText(field('Daily target'), '1000');
    await save(tester);
    expect(saved.single['targetAmount'], 1000);
  });

  // The button of the question about a goal used to say "Delete".
  for (final (Widget form, String said, Map<String, dynamic> away, Map<String, dynamic> back)
      in <(Widget, String, Map<String, dynamic>, Map<String, dynamic>)>[
    (habit, 'Archived "Drink water"', <String, dynamic>{'archived': true},
        <String, dynamic>{'archived': false}),
    (goal, 'Archived "Run"', <String, dynamic>{'status': 'archived'},
        <String, dynamic>{'status': 'active'}),
    (
      GoalEditorScreen(
          goal: Goal.fromJson(<String, dynamic>{'id': 'g2', 'title': 'Swim', 'status': 'achieved'})),
      'Archived "Swim"',
      <String, dynamic>{'status': 'archived'},
      <String, dynamic>{'status': 'achieved'},
    ),
  ]) {
    testWidgets('$said is said at once, and can be undone', (WidgetTester tester) async {
      await open(tester, form);
      await tester.tap(find.byTooltip('Archive'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Open'), findsOneWidget);
      expect(find.text(said), findsOneWidget);
      expect(saved, <Map<String, dynamic>>[away]);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(saved, <Map<String, dynamic>>[away, back]);
    });
  }

  testWidgets('a goal deleted without a signal says so', (WidgetTester tester) async {
    await open(tester, goal);
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Saved offline'), findsOneWidget);
  });

  testWidgets('one kind of habit is ticked, not both', (WidgetTester tester) async {
    await open(tester, habit);
    expect(
        find.descendant(
            of: find.byType(SegmentedButton<String>), matching: find.byIcon(Icons.check)),
        findsOneWidget);
  });

  for (final (String what, Widget form, String field, Map<String, dynamic> away)
      in <(String, Widget, String, Map<String, dynamic>)>[
    ('habit', habit, 'Habit name', <String, dynamic>{'archived': true}),
    ('goal', goal, 'Goal title', <String, dynamic>{'status': 'archived'}),
  ]) {
    testWidgets('archiving a $what asks about what was typed first', (WidgetTester tester) async {
      await open(tester, form);
      await tester.enterText(find.widgetWithText(TextField, field), 'Something else');
      await tester.pump();
      await tester.tap(find.byTooltip('Archive'));
      await tester.pumpAndSettle();
      expect(find.text('Discard your changes?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Something else'), findsOneWidget);
      expect(saved, isEmpty);

      await tester.tap(find.byTooltip('Archive'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Discard'));
      await tester.pumpAndSettle();
      expect(find.text('Open'), findsOneWidget);
      expect(saved, <Map<String, dynamic>>[away]);
    });
  }
}
