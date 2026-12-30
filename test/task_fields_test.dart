import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/date_format.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/core/theme.dart';
import 'package:focusflow_mobile/features/tasks/task_editor_screen.dart';
import 'package:focusflow_mobile/features/tasks/tasks_screen.dart';
import 'package:focusflow_mobile/models/goal.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

/// Repeat and "Not before" in the editor, and what cannot start yet on the list.

class _Tasks extends TasksController {
  _Tasks(super.ref, this.rows);
  final List<Task> rows;
  final List<Map<String, dynamic>> saved = <Map<String, dynamic>>[];

  @override
  Future<void> load() async => state = AsyncValue<List<Task>>.data(rows);
  @override
  Future<SubmitOutcome> create(Map<String, dynamic> body) async {
    saved.add(body);
    return SubmitOutcome.sent;
  }

  @override
  Future<SubmitOutcome> update(String id, Map<String, dynamic> body, {DateTime? basedOn}) async {
    saved.add(body);
    return SubmitOutcome.sent;
  }
}

class _Lists extends ListsController {
  _Lists(super.ref);
  @override
  Future<void> load() async => state = const AsyncValue<List<TaskList>>.data(<TaskList>[]);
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

/// "Dec 28", and with the year once that is over: that goes by the real clock.
String said(int year, int month, int day) => Dates.dayLabel(DateTime(year, month, day));

Task task(Map<String, dynamic> more) =>
    Task.fromJson(<String, dynamic>{'id': 't1', 'title': 'Water plants', ...more});

void main() {
  late ProviderContainer app;
  late _Tasks tasks;

  /// Monday, December 28, 2026.
  Future<void> show(WidgetTester tester, Widget home, {List<Task> rows = const <Task>[]}) async {
    tester.view
      ..physicalSize = const Size(600, 2400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        queueFlusherProvider.overrideWithValue(_Queue()),
        tasksControllerProvider.overrideWith((Ref ref) => _Tasks(ref, rows)),
        listsControllerProvider.overrideWith((Ref ref) => _Lists(ref)),
        tagsControllerProvider.overrideWith((Ref ref) => _Tags(ref)),
        allGoalsProvider.overrideWithValue(const <Goal>[]),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 28, 9)),
      ],
      child: MaterialApp(theme: AppTheme.light(), home: home),
    ));
    await tester.pumpAndSettle();
    app = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    tasks = app.read(tasksControllerProvider.notifier) as _Tasks;
  }

  Future<void> edit(WidgetTester tester, Task? of) =>
      show(tester, TaskEditorScreen(task: of), rows: <Task>[if (of != null) of]);

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String now, String next) async {
    await tap(tester, find.text(now));
    await tap(tester, find.text(next).last);
  }

  Future<void> save(WidgetTester tester, {bool made = false}) async {
    if (made) await tester.enterText(find.widgetWithText(TextField, 'Title'), 'Water plants');
    await tap(tester, find.text(made ? 'Create task' : 'Save changes'));
  }

  Finder field(String label) => find.widgetWithText(TextField, label);
  Finder dayChip(String day) => find.widgetWithText(FilterChip, day);
  bool chosen(WidgetTester tester, String day) =>
      tester.widget<FilterChip>(dayChip(day)).selected;

  testWidgets('a rule that was not touched is not sent', (WidgetTester tester) async {
    await edit(tester, task(<String, dynamic>{
      'dueDate': '2026-12-28',
      'recurrence': rule(<String, dynamic>{'interval': 2}),
    }));
    await save(tester);
    expect(tasks.saved.single, isNot(contains('recurrence')));
    expect(tasks.saved.single, isNot(contains('startDate')));
  });

  testWidgets('every how many, on which days, and how often more', (WidgetTester tester) async {
    await edit(tester, null);
    await choose(tester, 'Does not repeat', 'Weekly');
    // A task that repeats has a date: today, and no button to take it off.
    expect(find.text(said(2026, 12, 28)), findsOneWidget);
    expect(find.byIcon(Icons.clear), findsNothing);
    expect(chosen(tester, 'Mo'), isTrue);

    await tester.enterText(field('Every how many weeks'), '2');
    await tester.pump();
    await tap(tester, dayChip('Tu'));
    await tap(tester, dayChip('Fr'));
    await tap(tester, dayChip('Mo'));
    // The date is one of the days.
    expect(find.text(said(2026, 12, 29)), findsOneWidget);
    expect(find.text('Count from the day it is finished'), findsNothing);
    await choose(tester, 'Never ends', 'Ends after');
    expect(field('More times'), findsOneWidget);
    await tester.enterText(field('More times'), '5');
    await save(tester, made: true);
    expect(tasks.saved.single['recurrence'], <String, dynamic>{
      'freq': 'weekly',
      'interval': 2,
      'byWeekday': <int>[2, 5],
      'anchorMode': 'due',
      'until': null,
      'times': 5,
    });
    expect(tasks.saved.single['dueDate'], '2026-12-29');
  });

  testWidgets('the one day that is left cannot be taken off', (WidgetTester tester) async {
    // Every Tuesday, and this one moved to Thursday.
    await edit(tester, task(<String, dynamic>{
      'dueDate': '2026-12-31',
      'recurrence': rule(<String, dynamic>{'byWeekday': <int>[2]}),
    }));
    await tap(tester, dayChip('Tu'));
    expect(chosen(tester, 'Tu'), isTrue);
    expect(chosen(tester, 'Th'), isFalse);
    expect(find.text(said(2026, 12, 31)), findsOneWidget);
    await save(tester);
    expect(tasks.saved.single, isNot(contains('recurrence')));
  });

  testWidgets('counting from the finish, until a day', (WidgetTester tester) async {
    await edit(tester, null);
    await choose(tester, 'Does not repeat', 'Monthly');
    await tap(tester, find.text('Count from the day it is finished'));
    await choose(tester, 'Never ends', 'Ends on');
    // A year from the date, for what comes round that seldom.
    expect(find.text(said(2027, 12, 28)), findsOneWidget);
    await save(tester, made: true);
    expect(tasks.saved.single['recurrence'], <String, dynamic>{
      'freq': 'monthly',
      'interval': 1,
      'byWeekday': <int>[],
      'anchorMode': 'completion',
      'until': '2027-12-28',
      'times': null,
    });
  });

  testWidgets('a plain one goes as the word alone, and not repeating as nothing',
      (WidgetTester tester) async {
    await edit(tester, null);
    await choose(tester, 'Does not repeat', 'Daily');
    await save(tester, made: true);
    expect(tasks.saved.single['recurrence'], 'daily');
  });

  testWidgets('a rule can be taken off', (WidgetTester tester) async {
    await edit(tester, task(<String, dynamic>{
      'dueDate': '2026-12-28',
      'recurrence': <String, dynamic>{'freq': 'daily'},
    }));
    await choose(tester, 'Daily', 'Does not repeat');
    expect(find.byIcon(Icons.clear), findsOneWidget);
    await save(tester);
    expect(tasks.saved.single, containsPair('recurrence', null));
  });

  testWidgets('a number that cannot be is not saved', (WidgetTester tester) async {
    await edit(tester, null);
    await choose(tester, 'Does not repeat', 'Daily');
    for (final String wrong in <String>['0', '100', '']) {
      await tester.enterText(field('Every how many days'), wrong);
      await save(tester, made: true);
      expect(find.text('1 to 99'), findsOneWidget, reason: wrong);
    }
    expect(tasks.saved, isEmpty);
  });

  testWidgets('"Not before" is not after the date, and moves with it', (WidgetTester tester) async {
    await edit(tester, task(<String, dynamic>{'dueDate': '2026-12-31', 'startDate': '2026-12-30'}));
    expect(find.text(said(2026, 12, 30)), findsOneWidget);
    Future<void> pick(String button, String day) async {
      await tap(tester, find.text(button));
      await tap(tester, find.text(day).last);
      await tap(tester, find.text('OK'));
    }

    await pick(said(2026, 12, 31), '29');
    expect(find.text(said(2026, 12, 29)), findsNWidgets(2));
    // Not offered beyond the date.
    await tap(tester, find.text(said(2026, 12, 29)).last);
    await tap(tester, find.text('31').last);
    await tap(tester, find.text('OK'));
    expect(find.text(said(2026, 12, 29)), findsNWidgets(2));
    await save(tester);
    expect(tasks.saved.single['startDate'], '2026-12-29');
  });

  testWidgets('"Not before" can be set and taken off', (WidgetTester tester) async {
    await edit(tester, task(<String, dynamic>{'startDate': '2026-12-30'}));
    await tap(tester, find.byTooltip('Clear not before'));
    await save(tester);
    expect(tasks.saved.single['startDate'], '');
  });

  group('the time estimate', () {
    final Finder minutes = field('Time estimate (min)');
    String shown(WidgetTester tester) => tester.widget<TextField>(minutes).controller!.text;

    testWidgets('is there, and is not sent when it was not changed', (WidgetTester tester) async {
      await edit(tester, task(<String, dynamic>{'timeEstimateMin': 45}));
      expect(shown(tester), '45');
      await save(tester);
      expect(tasks.saved.single, isNot(contains('timeEstimateMin')));
    });

    for (final (String typed, int? sent) in <(String, int?)>[('90', 90), ('', null), ('0', null)]) {
      testWidgets('is sent as $sent for "$typed"', (WidgetTester tester) async {
        await edit(tester, task(<String, dynamic>{'timeEstimateMin': 45}));
        await tester.enterText(minutes, typed);
        await save(tester);
        expect(tasks.saved.single, containsPair('timeEstimateMin', sent));
      });
    }

    for (final (String typed, Matcher sent) in <(String, Matcher)>[
      ('30', containsPair('timeEstimateMin', 30)),
      ('', isNot(contains('timeEstimateMin'))),
      ('0', isNot(contains('timeEstimateMin'))),
    ]) {
      testWidgets('of a new task goes along when there is one ("$typed")',
          (WidgetTester tester) async {
        await edit(tester, null);
        await tester.enterText(minutes, typed);
        await save(tester, made: true);
        expect(tasks.saved.single, sent);
      });

      testWidgets('that quick add has read can be changed to "$typed"',
          (WidgetTester tester) async {
        await show(
            tester,
            const TaskEditorScreen(
                preset: <String, dynamic>{'title': 'Water plants', 'timeEstimateMin': 20}));
        expect(shown(tester), '20');
        await tester.enterText(minutes, typed);
        await save(tester, made: true);
        expect(tasks.saved.single, sent);
      });
    }

    testWidgets('takes nothing but figures, and not more than fit', (WidgetTester tester) async {
      await edit(tester, null);
      await tester.enterText(minutes, '-1h30 000');
      expect(shown(tester), '1300');
    });
  });

  group('the list', () {
    List<Task> rows() => <Task>[
          task(<String, dynamic>{'id': 'a', 'title': 'Now'}),
          task(<String, dynamic>{'id': 'b', 'title': 'Paint fence', 'startDate': '2027-01-04'}),
          task(<String, dynamic>{
            'id': 'c',
            'title': 'Due today',
            'startDate': '2027-01-04',
            'dueDate': '2026-12-28',
          }),
        ];

    Future<void> view(WidgetTester tester, String name) async {
      await tap(tester, find.byTooltip('More options'));
      await tap(tester, find.text(name).last);
    }

    testWidgets('leaves out what cannot start yet, and says so', (WidgetTester tester) async {
      await show(tester, const TasksScreen(), rows: rows());
      for (final String name in <String>['List', 'Matrix']) {
        await view(tester, name);
        expect(find.text('Now'), findsOneWidget, reason: name);
        expect(find.text('Due today'), findsOneWidget, reason: name);
        expect(find.text('Paint fence'), findsNothing, reason: name);
        await tester.scrollUntilVisible(find.text("Show 1 that can't start yet"), 200,
            scrollable: find.byType(Scrollable).last);
      }
      await view(tester, 'List');
      await tap(tester, find.text("Show 1 that can't start yet"));
      expect(find.text('Paint fence'), findsOneWidget);
      await tap(tester, find.text("Hide 1 that can't start yet"));
      expect(find.text('Paint fence'), findsNothing);
    });

    testWidgets('says so also when that is all there is', (WidgetTester tester) async {
      await show(tester, const TasksScreen(), rows: <Task>[rows()[1]]);
      expect(find.text("Show 1 that can't start yet"), findsOneWidget);
    });

    testWidgets('the calendar shows it on its date', (WidgetTester tester) async {
      await show(tester, const TasksScreen(), rows: <Task>[
        task(<String, dynamic>{
          'title': 'Paint fence',
          'startDate': '2026-12-29',
          'dueDate': '2026-12-31',
        }),
      ]);
      await view(tester, 'Calendar');
      await tap(tester, find.text('31'));
      expect(find.text('Paint fence'), findsOneWidget);
      expect(find.textContaining("can't start yet"), findsNothing);
    });

    testWidgets('a card says how it repeats', (WidgetTester tester) async {
      await show(tester, const TasksScreen(), rows: <Task>[
        task(<String, dynamic>{
          'recurrence': rule(<String, dynamic>{'byWeekday': <int>[2, 5]}),
        }),
      ]);
      expect(find.text('Tue, Fri'), findsOneWidget);
    });
  });
}

Map<String, dynamic> rule(Map<String, dynamic> more) =>
    <String, dynamic>{'freq': 'weekly', 'interval': 1, 'byWeekday': <int>[], ...more};
