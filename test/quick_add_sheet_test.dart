import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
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

/// "New task" takes a whole line, and stays for the next one.

class _Tasks extends TasksController {
  _Tasks(super.ref);
  final List<Map<String, dynamic>> made = <Map<String, dynamic>>[];
  bool refuse = false;

  /// What the answer to the next line waits for, when set.
  Completer<void>? answer;

  @override
  Future<void> load() async => state = const AsyncValue<List<Task>>.data(<Task>[]);

  @override
  Future<SubmitOutcome> create(Map<String, dynamic> body) async {
    final Completer<void>? held = answer;
    answer = null;
    if (held != null) await held.future; // then it is refused
    if (refuse || held != null) throw ApiException('No room for it');
    made.add(body);
    return SubmitOutcome.sent;
  }
}

class _Lists extends ListsController {
  _Lists(super.ref);
  @override
  Future<void> load() async => state = AsyncValue<List<TaskList>>.data(
      <TaskList>[TaskList(id: 'l1', name: 'Home'), TaskList(id: 'l2', name: 'Side projects')]);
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

void main() {
  late ProviderContainer app;
  late _Tasks tasks;

  /// Monday, July 13, 2026, half past nine.
  Future<void> open(WidgetTester tester, {TaskFilter filter = const TaskFilter()}) async {
    tester.view
      ..physicalSize = const Size(600, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        queueFlusherProvider.overrideWithValue(_Queue()),
        tasksControllerProvider.overrideWith((Ref ref) => _Tasks(ref)),
        listsControllerProvider.overrideWith((Ref ref) => _Lists(ref)),
        tagsControllerProvider.overrideWith((Ref ref) => _Tags(ref)),
        allGoalsProvider.overrideWithValue(const <Goal>[]),
        clockProvider.overrideWithValue(() => DateTime(2026, 7, 13, 9, 30)),
      ],
      child: const MaterialApp(home: TasksScreen()),
    ));
    app = ProviderScope.containerOf(tester.element(find.byType(TasksScreen)));
    app.read(taskFilterProvider.notifier).state = filter;
    await tester.pumpAndSettle();
    tasks = app.read(tasksControllerProvider.notifier) as _Tasks;
    await tester.tap(find.byTooltip('New task'));
    await tester.pumpAndSettle();
  }

  Finder field() => find.byType(TextField);
  String typed(WidgetTester tester) => tester.widget<TextField>(field()).controller!.text;

  Future<void> add(WidgetTester tester, String line) async {
    await tester.enterText(field(), line);
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();
  }

  testWidgets('it is ready to be typed in', (WidgetTester tester) async {
    await open(tester);
    expect(find.byType(TaskEditorScreen), findsNothing);
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('what was read is shown while typing', (WidgetTester tester) async {
    await open(tester);
    await tester.enterText(
        field(), 'Bayar kos besok jam 9 45m setiap bulan #rumah !tinggi ~home');
    await tester.pump();
    for (final String chip in <String>[
      'Tomorrow', '09:00', '45 min', 'Monthly', 'Home', 'High', '#rumah'
    ]) {
      expect(find.widgetWithText(Chip, chip), findsOneWidget, reason: chip);
    }
    await tester.enterText(field(), 'Bayar kos');
    await tester.pump();
    expect(find.byType(Chip), findsNothing);
  });

  testWidgets('adding makes the task and waits for the next one', (WidgetTester tester) async {
    await open(tester);
    await add(tester, 'Bayar kos besok jam 9 45m #rumah !tinggi ~home');
    expect(tasks.made.single, <String, dynamic>{
      'title': 'Bayar kos',
      'priority': 'high',
      'dueDate': '2026-07-14',
      'listId': 'l1',
      'tags': <String>['rumah'],
      'timeEstimateMin': 45,
      'reminders': <String>[DateTime(2026, 7, 14, 9).toUtc().toIso8601String()],
    });
    expect(typed(tester), isEmpty);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(find.text('Added "Bayar kos"'), findsOneWidget);
  });

  testWidgets("the keyboard's done key adds too", (WidgetTester tester) async {
    await open(tester);
    await tester.enterText(field(), 'Water the plants every day');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(tasks.made.single, <String, dynamic>{
      'title': 'Water the plants',
      'dueDate': '2026-07-13',
      'recurrence': 'daily',
    });
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('nothing is made of an empty line', (WidgetTester tester) async {
    await open(tester);
    await add(tester, '  #rumah  ');
    expect(tasks.made, isEmpty);
    expect(typed(tester), '  #rumah  ');
  });

  testWidgets('a line that could not be added stays', (WidgetTester tester) async {
    await open(tester);
    tasks.refuse = true;
    await add(tester, 'Buy milk');
    expect(typed(tester), 'Buy milk');
    expect(find.textContaining('No room for it'), findsOneWidget);
  });

  testWidgets('a line refused while the next is typed is said, and comes back after it',
      (WidgetTester tester) async {
    await open(tester);
    final Completer<void> answer = tasks.answer = Completer<void>();
    await add(tester, 'Buy milk');
    await tester.enterText(field(), 'Buy eggs');
    await tester.pump();
    answer.complete();
    await tester.pumpAndSettle();
    expect(typed(tester), 'Buy eggs');
    await tester.enterText(field(), 'Buy eggs now'); // and it stays said
    await tester.pump();
    expect(find.text('"Buy milk" was not added. No room for it'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();
    expect(typed(tester), 'Buy milk');
    expect(find.text('"Buy milk" was not added. No room for it'), findsOneWidget);
  });

  testWidgets('a line refused after the sheet was closed is said, and comes back',
      (WidgetTester tester) async {
    await open(tester);
    final Completer<void> answer = tasks.answer = Completer<void>();
    await add(tester, 'Buy milk');
    await tester.tapAt(const Offset(10, 10)); // beside the sheet
    await tester.pumpAndSettle();
    expect(field(), findsNothing);
    answer.complete();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(SnackBar, '"Buy milk" was not added. No room for it'),
        findsOneWidget);

    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('New task'));
    await tester.pumpAndSettle();
    expect(typed(tester), 'Buy milk');
  });

  testWidgets('on the Today list a line without a day is for today', (WidgetTester tester) async {
    await open(tester, filter: const TaskFilter(horizon: 'today'));
    await add(tester, 'Buy milk');
    await add(tester, 'Buy eggs tomorrow');
    expect(tasks.made.map((Map<String, dynamic> t) => t['dueDate']),
        <String>['2026-07-13', '2026-07-14']);
  });

  testWidgets('a line without a list goes into the one that is shown', (WidgetTester tester) async {
    await open(tester, filter: const TaskFilter(listId: 'l2'));
    await add(tester, 'Fix the build');
    await add(tester, 'Paint the fence ~home');
    expect(tasks.made.map((Map<String, dynamic> t) => t['listId']), <String>['l2', 'l1']);
  });

  testWidgets('a list that is gone takes nothing', (WidgetTester tester) async {
    await open(tester, filter: const TaskFilter(listId: 'l9'));
    await add(tester, 'Buy milk');
    expect(tasks.made.single, isNot(contains('listId')));
  });

  testWidgets('a time without a day it can be on stays in the title', (WidgetTester tester) async {
    await open(tester);
    await add(tester, 'Rapat Senin depan jam 9');
    expect(tasks.made.single, <String, dynamic>{'title': 'Rapat Senin depan 09:00'});
    // Not even on the Today list is it known to be about today.
    app.read(taskFilterProvider.notifier).state = const TaskFilter(horizon: 'today');
    await tester.pump();
    await add(tester, 'Call next friday at 5pm');
    expect(tasks.made.last,
        <String, dynamic>{'title': 'Call next friday 17:00', 'dueDate': '2026-07-13'});
  });

  testWidgets('"All details" opens the editor with what was read', (WidgetTester tester) async {
    await open(tester);
    await tester.enterText(
        field(), 'Bayar kos besok jam 9 45m setiap bulan #rumah !tinggi ~home');
    await tester.tap(find.text('All details'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Bayar kos'), findsOneWidget);
    expect(tasks.made, isEmpty);

    await tester.tap(find.text('Create task'));
    await tester.pumpAndSettle();
    expect(tasks.made.single, <String, dynamic>{
      'title': 'Bayar kos',
      'priority': 'high',
      'dueDate': '2026-07-14',
      'listId': 'l1',
      'tags': <String>['rumah'],
      'timeEstimateMin': 45,
      'reminders': <String>[DateTime(2026, 7, 14, 9).toUtc().toIso8601String()],
      'recurrence': 'monthly',
    });
    // The sheet is gone too.
    expect(find.text('All details'), findsNothing);
  });

  testWidgets('a rule with more to it goes whole, and is called what the web calls it',
      (WidgetTester tester) async {
    await open(tester);
    await tester.enterText(field(), 'Buang sampah setiap Selasa dan Jumat');
    await tester.pump();
    expect(find.widgetWithText(Chip, 'Tue, Fri'), findsOneWidget);
    await add(tester, 'Buang sampah setiap Selasa dan Jumat');
    await add(tester, 'Change the filter every 3 months');
    expect(tasks.made.map((Map<String, dynamic> t) => t['recurrence']), <Object>[
      <String, dynamic>{
        'freq': 'weekly',
        'interval': 1,
        'byWeekday': <int>[2, 5],
        'anchorMode': 'due',
        'until': null,
        'times': null,
      },
      <String, dynamic>{
        'freq': 'monthly',
        'interval': 3,
        'byWeekday': <int>[],
        'anchorMode': 'due',
        'until': null,
        'times': null,
      },
    ]);
  });

  testWidgets('it fits a small phone with large text and the keyboard up', (WidgetTester tester) async {
    await open(tester);
    tester.view
      ..physicalSize = const Size(360, 640)
      ..viewInsets = const FakeViewPadding(bottom: 300);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.enterText(
        field(), 'Bayar kos besok jam 9 45m setiap bulan #rumah !tinggi ~home');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
