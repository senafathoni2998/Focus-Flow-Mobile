import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/core/theme.dart';
import 'package:focusflow_mobile/features/goals/goals_screen.dart';
import 'package:focusflow_mobile/features/habits/habits_screen.dart';
import 'package:focusflow_mobile/features/tasks/quick_add_sheet.dart';
import 'package:focusflow_mobile/features/tasks/task_editor_screen.dart';
import 'package:focusflow_mobile/models/goal.dart';
import 'package:focusflow_mobile/models/habit.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/goals_provider.dart';
import 'package:focusflow_mobile/providers/habits_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';
import 'package:focusflow_mobile/widgets/common.dart';

/// Leaving a form with something in it that was not saved. It used to be gone without a
/// word.

/// What saving waits for, when set.
Completer<void>? _answer;

Future<SubmitOutcome> _sent() async {
  await _answer?.future;
  return SubmitOutcome.sent;
}

class _Tasks extends TasksController {
  _Tasks(super.ref);
  @override
  Future<void> load() async => state = const AsyncValue<List<Task>>.data(<Task>[]);
  @override
  Future<SubmitOutcome> create(Map<String, dynamic> body) => _sent();
  @override
  Future<SubmitOutcome> update(String id, Map<String, dynamic> body, {DateTime? basedOn}) =>
      _sent();
  @override
  TaskChange remove(String id) => TaskChange(
      Future<Changed>.value((outcome: SubmitOutcome.sent, recurred: false, canUndo: true)),
      () async {});
}

class _Habits extends HabitsController {
  _Habits(super.ref);
  @override
  Future<void> load() async => state = const AsyncValue<List<Habit>>.data(<Habit>[]);
  @override
  Future<SubmitOutcome> create(Map<String, dynamic> body) => _sent();
  @override
  Future<SubmitOutcome> update(String id, Map<String, dynamic> body) => _sent();
}

class _Goals extends GoalsController {
  _Goals(super.ref);
  @override
  Future<void> load() async => state = const AsyncValue<List<Goal>>.data(<Goal>[]);
  @override
  Future<SubmitOutcome> create(Map<String, dynamic> body) => _sent();
  @override
  Future<SubmitOutcome> update(String id, Map<String, dynamic> body) => _sent();
}

class _Lists extends ListsController {
  _Lists(super.ref);
  @override
  Future<void> load() async => state = AsyncValue<List<TaskList>>.data(<TaskList>[
        TaskList.fromJson(<String, dynamic>{'id': 'l1', 'name': 'Home'}),
      ]);
}

class _Tags extends TagsController {
  _Tags(super.ref);
  @override
  Future<void> load() async {}
}

class _Queue implements QueueFlusher {
  @override
  String? account = 'u1';
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

final Task _task = Task.fromJson(<String, dynamic>{
  'id': 't1',
  'title': 'Water plants',
  'description': 'All of them',
  'priority': 'medium',
  'dueDate': '2026-12-28',
  'startDate': '2026-12-20',
  'tags': <Map<String, dynamic>>[
    <String, dynamic>{'id': 'g', 'name': 'garden'},
  ],
  'reminders': <Map<String, dynamic>>[
    <String, dynamic>{'id': 'r', 'triggerAt': '2026-12-28T08:00:00.000Z'},
  ],
});

final Habit _habit = Habit.fromJson(<String, dynamic>{
  'id': 'h1',
  'name': 'Read',
  'goalType': 'amount',
  'targetAmount': 8,
  'unit': 'pages',
  'weekdays': <int>[1],
});

final Goal _goal = Goal.fromJson(<String, dynamic>{
  'id': 'g1',
  'title': 'Run',
  'progressType': 'numeric',
  'targetValue': 100,
  'unit': 'km',
  'targetDate': '2027-03-01',
});

final Goal _byHand = Goal.fromJson(<String, dynamic>{
  'id': 'g2',
  'title': 'Paint',
  'progressType': 'manual',
  'manualProgress': 40,
});

void main() {
  const String question = 'Discard your changes?';

  setUp(() => _answer = null);

  Future<void> open(WidgetTester tester, Widget form) async {
    tester.view
      ..physicalSize = const Size(700, 2600) // the whole form at once
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 28, 9)),
        queueFlusherProvider.overrideWithValue(_Queue()),
        tasksControllerProvider.overrideWith((Ref ref) => _Tasks(ref)),
        habitsControllerProvider.overrideWith((Ref ref) => _Habits(ref)),
        goalsControllerProvider.overrideWith((Ref ref) => _Goals(ref)),
        listsControllerProvider.overrideWith((Ref ref) => _Lists(ref)),
        tagsControllerProvider.overrideWith((Ref ref) => _Tags(ref)),
        allGoalsProvider.overrideWithValue(<Goal>[_goal]),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context)
                  .push(MaterialPageRoute<void>(builder: (_) => form)),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.widgetWithText(TextField, label);
  Finder hint(String text) => find.byWidgetPredicate(
      (Widget w) => w is TextField && w.decoration?.hintText == text);
  bool closed() => find.text('Open').evaluate().isNotEmpty;

  final Map<String, Widget Function()> forms = <String, Widget Function()>{
    'a new task': TaskEditorScreen.new,
    'a task': () => TaskEditorScreen(task: _task),
    'a new habit': HabitEditorScreen.new,
    'a habit': () => HabitEditorScreen(habit: _habit),
    'a new goal': GoalEditorScreen.new,
    'a goal': () => GoalEditorScreen(goal: _goal),
  };
  String label(String form) =>
      form.endsWith('habit') ? 'Habit name' : (form.endsWith('goal') ? 'Goal title' : 'Title');

  for (final MapEntry<String, Widget Function()> form in forms.entries) {
    group(form.key, () {
      testWidgets('shows the whole of a long title', (WidgetTester tester) async {
        await open(tester, form.value());
        expect(find.ancestor(of: field(label(form.key)), matching: find.byType(LineField)),
            findsOneWidget);
      });

      testWidgets('is left at once when nothing was changed', (WidgetTester tester) async {
        await open(tester, form.value());
        await back(tester);
        expect(closed(), isTrue);
      });

      testWidgets('is asked about when something was typed', (WidgetTester tester) async {
        await open(tester, form.value());
        await tester.enterText(field(label(form.key)), 'Something else');
        await tester.pump();
        await back(tester);
        expect(find.text(question), findsOneWidget);

        await tap(tester, find.text('Cancel'));
        expect(find.text('Something else'), findsOneWidget);

        await tap(tester, find.byType(BackButton)); // the arrow asks as well
        expect(find.text(question), findsOneWidget);
        await tap(tester, find.widgetWithText(FilledButton, 'Discard'));
        expect(closed(), isTrue);
      });

      testWidgets('is not asked about when that was taken back', (WidgetTester tester) async {
        await open(tester, form.value());
        final String was =
            tester.widget<TextField>(field(label(form.key))).controller!.text;
        await tester.enterText(field(label(form.key)), 'Something else');
        await tester.pump();
        await tester.enterText(field(label(form.key)), was);
        await tester.pump();
        await back(tester);
        expect(closed(), isTrue);
      });

      testWidgets('can be left while it is being saved', (WidgetTester tester) async {
        final Completer<void> answer = _answer = Completer<void>();
        await open(tester, form.value());
        await tester.enterText(field(label(form.key)), 'Something else');
        await tester.tap(find.byType(FilledButton));
        await tester.pump();
        await tester.binding.handlePopRoute();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text(question), findsNothing);
        expect(closed(), isTrue);
        answer.complete();
        await tester.pumpAndSettle();
      });

      testWidgets('closes without a question once it was saved', (WidgetTester tester) async {
        await open(tester, form.value());
        await tester.enterText(field(label(form.key)), 'Something else');
        await tap(tester, find.byType(FilledButton));
        expect(find.text(question), findsNothing);
        expect(closed(), isTrue);
      });
    });
  }

  Future<void> choose(WidgetTester tester, Finder now, String next) async {
    await tap(tester, now);
    await tap(tester, find.text(next).last);
  }

  final Finder choices = find.byWidgetPredicate((Widget w) => w is DropdownButton);

  final Map<String, (Widget Function(), Future<void> Function(WidgetTester))> parts =
      <String, (Widget Function(), Future<void> Function(WidgetTester))>{
    for (final (String name, Future<void> Function(WidgetTester) change)
        in <(String, Future<void> Function(WidgetTester))>[
      ('description', (t) => t.enterText(field('Description'), 'Only some')),
      ('priority', (t) => tap(t, find.text('High'))),
      ('date', (t) => tap(t, find.byIcon(Icons.clear).first)),
      ('time estimate', (t) => t.enterText(field('Time estimate (min)'), '30')),
      ('"not before"', (t) => tap(t, find.byTooltip('Clear not before'))),
      ('rule', (t) => choose(t, find.text('Does not repeat'), 'Daily')),
      ('list', (t) => choose(t, find.text('Inbox'), 'Home')),
      ('goal', (t) => choose(t, find.text('None').last, '🎯 Run')),
      ('tags', (t) => tap(t, find.descendant(of: find.byType(Chip), matching: find.byTooltip('Delete')))),
      ('typed tag', (t) => t.enterText(hint('Add a tag'), 'balcony')),
      ('reminders', (t) => tap(t, find.byIcon(Icons.clear).last)),
      ('typed step', (t) => t.enterText(hint('Add a subtask'), 'Fill the can')),
    ])
      'the $name of a task': (() => TaskEditorScreen(task: _task), change),
    for (final (String name, Future<void> Function(WidgetTester) change)
        in <(String, Future<void> Function(WidgetTester))>[
      ('icon', (t) => tap(t, find.text('💧'))),
      ('colour', (t) => tap(t, find.byType(CircleAvatar).last)),
      ('kind', (t) => tap(t, find.text('Do it'))),
      ('target', (t) => t.enterText(field('Daily target'), '9')),
      ('unit', (t) => t.enterText(field('Unit (e.g. glasses)'), 'chapters')),
      ('days', (t) => tap(t, find.widgetWithText(FilterChip, 'We'))),
      ('frequency', (t) => choose(t, choices, 'Every day')),
    ])
      'the $name of a habit': (() => HabitEditorScreen(habit: _habit), change),
    for (final (String name, Future<void> Function(WidgetTester) change)
        in <(String, Future<void> Function(WidgetTester))>[
      ('notes', (t) => t.enterText(field('Notes'), 'Before my birthday')),
      ('icon', (t) => tap(t, find.text('💧'))),
      ('colour', (t) => tap(t, find.byType(CircleAvatar).last)),
      ('target', (t) => t.enterText(field('Target'), '90')),
      ('progress', (t) => t.enterText(field('So far'), '30')),
      ('unit', (t) => t.enterText(field('Unit'), 'miles')),
      ('measure', (t) => choose(t, choices, 'Linked tasks')),
      ('deadline', (t) => tap(t, find.byIcon(Icons.clear))),
    ])
      'the $name of a goal': (() => GoalEditorScreen(goal: _goal), change),
    'the percentage of a goal': (
      () => GoalEditorScreen(goal: _byHand),
      (t) => t.tapAt(t.getCenter(find.byType(Slider)) + const Offset(80, 0)),
    ),
    'how often a week a habit is for': (
      () => HabitEditorScreen(
            habit: Habit.fromJson(<String, dynamic>{
              'id': 'h2',
              'name': 'Swim',
              'frequencyType': 'weekly',
              'weeklyTarget': 2,
            }),
          ),
      (t) => t.tapAt(t.getCenter(find.byType(Slider)) + const Offset(80, 0)),
    ),
  };
  for (final MapEntry<String, (Widget Function(), Future<void> Function(WidgetTester))> part
      in parts.entries) {
    testWidgets('${part.key} counts as well', (WidgetTester tester) async {
      final (Widget Function() form, Future<void> Function(WidgetTester) change) = part.value;
      await open(tester, form());
      await change(tester);
      await tester.pumpAndSettle();
      await back(tester);
      expect(find.text(question), findsOneWidget);
    });
  }

  testWidgets('a number under Repeat that cannot be counts as well', (WidgetTester tester) async {
    await open(
      tester,
      TaskEditorScreen(
        task: Task.fromJson(<String, dynamic>{
          'id': 't2',
          'title': 'Water plants',
          'dueDate': '2026-12-28',
          'recurrence': <String, dynamic>{'freq': 'daily'},
        }),
      ),
    );
    await tester.enterText(field('Every how many days'), '0');
    await tester.pump();
    await back(tester);
    expect(find.text(question), findsOneWidget);
  });

  // They were typed in quick add, or shared by another app, and are kept nowhere else.
  testWidgets('the words that a new task came with are asked about', (WidgetTester tester) async {
    for (final TaskEditorScreen form in <TaskEditorScreen>[
      const TaskEditorScreen(preset: <String, dynamic>{'title': 'Pay rent'}),
      const TaskEditorScreen(presetTitle: 'A page', presetDescription: 'https://example.com'),
    ]) {
      await open(tester, form);
      await back(tester);
      expect(find.text(question), findsOneWidget);
      await tap(tester, find.text('Discard'));
      expect(closed(), isTrue);
    }
  });

  testWidgets('what went without saying is not', (WidgetTester tester) async {
    await open(
      tester,
      const TaskEditorScreen(
          preset: <String, dynamic>{'title': '', 'dueDate': '2026-12-28', 'listId': 'l1'}),
    );
    await back(tester);
    expect(closed(), isTrue);
  });

  testWidgets('deleting it asks nothing', (WidgetTester tester) async {
    await open(tester, TaskEditorScreen(task: _task));
    await tester.enterText(field('Title'), 'Something else');
    await tap(tester, find.byIcon(Icons.delete_outline));
    expect(find.text(question), findsNothing);
    expect(closed(), isTrue);
  });

  group('a step that is on its way', () {
    late Completer<void> answer;

    Future<void> add(WidgetTester tester) async {
      answer = _answer = Completer<void>();
      await open(tester, TaskEditorScreen(task: _task));
      await tester.enterText(hint('Add a subtask'), 'Fill the can');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
    }

    testWidgets('is added all the same, so leaving asks nothing', (WidgetTester tester) async {
      await add(tester);
      await back(tester);
      expect(closed(), isTrue);
      answer.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('is asked about again when it was refused', (WidgetTester tester) async {
      await add(tester);
      answer.completeError('Parent task not found');
      await tester.pump();
      await tester.pump(const Duration(seconds: 10)); // the snack bar goes
      await back(tester);
      expect(find.text(question), findsOneWidget);
    });
  });

  group('quick add', () {
    Future<void> show(WidgetTester tester) async {
      await open(
          tester,
          Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () => QuickAddSheet.show(context),
                child: const Text('Add one'),
              ),
            ),
          ));
      await tap(tester, find.text('Add one'));
    }

    testWidgets('asks about a line that was not added', (WidgetTester tester) async {
      await show(tester);
      await tester.enterText(find.byType(TextField), 'Pay rent tomorrow');
      await tester.pump();
      await tester.tapAt(const Offset(350, 20)); // just beside the sheet
      await tester.pumpAndSettle();
      expect(find.text(question), findsOneWidget);
      await tap(tester, find.text('Cancel'));
      expect(find.text('Pay rent tomorrow'), findsOneWidget);
      await back(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Discard'));
      expect(find.byType(QuickAddSheet), findsNothing);
    });

    for (final (String typed, bool asks) in <(String, bool)>[('Pay rent', true), ('', false)]) {
      testWidgets('swept down ${asks ? 'asks too' : 'just closes when it is empty'}',
          (WidgetTester tester) async {
        await show(tester);
        await tester.enterText(find.byType(TextField), typed);
        await tester.pump();
        // From the middle, and from the edge at the top.
        final Offset corner = tester.getTopLeft(find.byType(QuickAddSheet));
        for (final Offset from in <Offset>[
          tester.getCenter(find.byType(OverflowBar)),
          corner + const Offset(200, 5),
        ]) {
          await tester.flingFrom(from, const Offset(0, 300), 1500);
          await tester.pumpAndSettle();
          expect(find.text(question), asks ? findsOneWidget : findsNothing);
          expect(find.byType(QuickAddSheet), asks ? findsOneWidget : findsNothing);
          await tap(tester, find.text(asks ? 'Cancel' : 'Add one'));
        }
      });
    }

    testWidgets('shows the whole of a long line', (WidgetTester tester) async {
      await show(tester);
      expect(find.byType(LineField), findsOneWidget);
    });

    testWidgets('closes at once when it was, or when nothing was typed',
        (WidgetTester tester) async {
      await show(tester);
      await tester.enterText(find.byType(TextField), 'Pay rent tomorrow');
      await tap(tester, find.widgetWithText(FilledButton, 'Add'));
      await back(tester);
      expect(find.byType(QuickAddSheet), findsNothing);
      await tap(tester, find.text('Add one'));
      await back(tester);
      expect(find.byType(QuickAddSheet), findsNothing);
    });

    testWidgets('hands the line on to the form without a question', (WidgetTester tester) async {
      await show(tester);
      await tester.enterText(find.byType(TextField), 'Pay rent tomorrow');
      await tap(tester, find.text('All details'));
      expect(find.text(question), findsNothing);
      expect(tester.widget<TextField>(field('Title')).controller!.text, 'Pay rent');
    });
  });
}
