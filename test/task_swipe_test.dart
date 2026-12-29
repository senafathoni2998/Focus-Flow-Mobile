import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/features/tasks/task_card.dart';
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

/// Swiping a task finishes or moves it, and what was done can be taken back.

class _Tasks extends TasksController {
  _Tasks(super.ref, this.rows);
  final List<Task> rows;
  final List<String> did = <String>[];

  /// The next answer, when a test wants to choose it.
  Completer<Changed>? answer;

  @override
  Future<void> load() async => state = AsyncValue<List<Task>>.data(rows);

  TaskChange _note(String what) {
    did.add(what);
    return TaskChange(
      answer?.future ??
          Future<Changed>.value((outcome: SubmitOutcome.sent, recurred: false, canUndo: true)),
      () async => did.add('undo $what'),
    );
  }

  @override
  TaskChange finish(String id) => _note('finish $id');
  @override
  TaskChange remove(String id) => _note('delete $id');
  @override
  TaskChange move(String id, DateTime? to) =>
      _note('move $id ${to == null ? 'nowhere' : to.toIso8601String().substring(0, 10)}');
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

Task task(String id, String title, {Map<String, dynamic> more = const <String, dynamic>{}}) =>
    Task.fromJson(<String, dynamic>{'id': id, 'title': title, 'dueDate': '2026-12-28', ...more});

void main() {
  late _Tasks tasks;

  /// Monday, December 28, 2026.
  Future<void> show(WidgetTester tester, {List<Task>? rows, bool inShell = false}) async {
    tester.view
      ..physicalSize = const Size(500, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        queueFlusherProvider.overrideWithValue(_Queue()),
        tasksControllerProvider.overrideWith((Ref ref) => _Tasks(
            ref,
            rows ??
                <Task>[
                  task('t1', 'Buy milk'),
                  task('r1', 'Water plants',
                      more: <String, dynamic>{'recurrence': <String, dynamic>{'freq': 'daily'}}),
                ])),
        listsControllerProvider.overrideWith((Ref ref) => _Lists(ref)),
        tagsControllerProvider.overrideWith((Ref ref) => _Tags(ref)),
        allGoalsProvider.overrideWithValue(const <Goal>[]),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 28, 9)),
      ],
      // The app has it inside another Scaffold, which is where snack bars appear.
      child: MaterialApp(home: inShell ? const Scaffold(body: TasksScreen()) : const TasksScreen()),
    ));
    await tester.pumpAndSettle();
    tasks = ProviderScope.containerOf(tester.element(find.byType(TasksScreen)))
        .read(tasksControllerProvider.notifier) as _Tasks;
  }

  Future<void> swipe(WidgetTester tester, String title, {required bool right}) async {
    await tester.drag(find.text(title), Offset(right ? 400 : -400, 0));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String item) async {
    await tester.tap(find.text(item));
    await tester.pumpAndSettle();
  }

  testWidgets('a swipe to the right finishes, with eight seconds to undo',
      (WidgetTester tester) async {
    await show(tester);
    await swipe(tester, 'Buy milk', right: true);
    expect(tasks.did, <String>['finish t1']);
    expect(find.text('Finished "Buy milk"'), findsOneWidget);

    await tester.pump(const Duration(seconds: 6));
    expect(find.text('Undo'), findsOneWidget);
    await choose(tester, 'Undo');
    expect(tasks.did, <String>['finish t1', 'undo finish t1']);

    await swipe(tester, 'Buy milk', right: true);
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets('two swipes finish two tasks, and the snack bar is about the last',
      (WidgetTester tester) async {
    await show(tester);
    await swipe(tester, 'Buy milk', right: true);
    await swipe(tester, 'Water plants', right: true);
    expect(find.text('Finished "Water plants"'), findsOneWidget);
    expect(find.text('Finished "Buy milk"'), findsNothing);
    await choose(tester, 'Undo');
    expect(tasks.did, <String>['finish t1', 'finish r1', 'undo finish r1']);
  });

  testWidgets('the tick finishes in the same way', (WidgetTester tester) async {
    await show(tester);
    await tester.tap(find.byIcon(Icons.radio_button_unchecked).first);
    await tester.pumpAndSettle();
    expect(tasks.did, <String>['finish t1']);
    expect(find.text('Undo'), findsOneWidget);
  });

  testWidgets('a swipe to the left offers other days', (WidgetTester tester) async {
    await show(tester);
    for (final (String item, String day) in <(String, String)>[
      ('Tomorrow', '2026-12-29'),
      ('Next week', '2027-01-04'),
      ('No date', 'nowhere'),
    ]) {
      await swipe(tester, 'Buy milk', right: false);
      expect(tasks.did.where((String d) => d.endsWith(day)), isEmpty);
      await choose(tester, item);
      expect(tasks.did.last, 'move t1 $day');
    }
    expect(find.text('Took the date off "Buy milk"'), findsOneWidget);

    await swipe(tester, 'Buy milk', right: false);
    await choose(tester, 'Pick a date');
    await tester.tap(find.text('31'));
    await choose(tester, 'OK');
    expect(tasks.did.last, 'move t1 2026-12-31');
    expect(find.textContaining('Moved "Buy milk" to'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
  });

  testWidgets('one of a series is not offered to lose its date', (WidgetTester tester) async {
    await show(tester);
    await swipe(tester, 'Water plants', right: false);
    expect(find.text('Tomorrow'), findsWidgets);
    expect(find.text('No date'), findsNothing);
  });

  testWidgets('holding a task offers everything a swipe does, and delete',
      (WidgetTester tester) async {
    await show(tester);
    for (final (String item, String did) in <(String, String)>[
      ('Finish', 'finish t1'),
      ('Delete', 'delete t1'),
    ]) {
      await tester.longPress(find.text('Buy milk'));
      await tester.pumpAndSettle();
      for (final String other in <String>['Tomorrow', 'Next week', 'Pick a date', 'No date']) {
        expect(find.text(other), findsWidgets);
      }
      await choose(tester, item);
      expect(tasks.did.last, did);
    }
    expect(find.text('Deleted "Buy milk"'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
  });

  testWidgets('a screen reader has the same without swiping', (WidgetTester tester) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await show(tester);
    Future<void> act(String label) async {
      final SemanticsNode node = tester.getSemantics(find.text('Buy milk'));
      tester.renderObject(find.byType(TasksScreen)).owner!.semanticsOwner!.performAction(
          node.id,
          SemanticsAction.customAction,
          CustomSemanticsAction.getIdentifier(CustomSemanticsAction(label: label)));
      await tester.pumpAndSettle();
    }

    await act('Finish');
    expect(tasks.did, <String>['finish t1']);
    await act('Delete');
    expect(tasks.did.last, 'delete t1');
    await act('Move to another day');
    expect(find.text('Tomorrow'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('a finished task can be moved, not finished again', (WidgetTester tester) async {
    await show(tester, rows: <Task>[task('t1', 'Buy milk', more: <String, dynamic>{'status': 'completed'})]);
    ProviderScope.containerOf(tester.element(find.byType(TasksScreen)))
        .read(taskFilterProvider.notifier)
        .state = const TaskFilter(showCompleted: true);
    await tester.pumpAndSettle();
    await swipe(tester, 'Buy milk', right: true);
    expect(tasks.did, isEmpty);
  });

  testWidgets('the drawer is still pulled from the edge', (WidgetTester tester) async {
    await show(tester);
    final double y = tester.getCenter(find.text('Buy milk')).dy;
    await tester.dragFrom(Offset(5, y), const Offset(350, 0));
    // The drawer's saved views are still being asked for, so it does not settle.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(Drawer), findsOneWidget);
    expect(tasks.did, isEmpty);
  });

  testWidgets('the calendar and the matrix swipe too', (WidgetTester tester) async {
    await show(tester);
    for (final IconData view in <IconData>[Icons.grid_view_outlined, Icons.calendar_month_outlined]) {
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(view).last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Buy milk'));
      await swipe(tester, 'Buy milk', right: true);
      expect(tasks.did.last, 'finish t1');
      tasks.did.clear();
    }
  });

  testWidgets('a server too old to take it back is offered no undo', (WidgetTester tester) async {
    await show(tester);
    tasks.answer = Completer<Changed>();
    await swipe(tester, 'Buy milk', right: true);
    expect(find.text('Undo'), findsOneWidget);
    tasks.answer!.complete((outcome: SubmitOutcome.sent, recurred: false, canUndo: false));
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
    expect(find.text('Finished "Buy milk"'), findsOneWidget);
  });

  testWidgets('a series that rolled on says so, and can still be undone',
      (WidgetTester tester) async {
    await show(tester);
    tasks.answer = Completer<Changed>();
    await swipe(tester, 'Water plants', right: true);
    tasks.answer!.complete((outcome: SubmitOutcome.sent, recurred: true, canUndo: true));
    await tester.pumpAndSettle();
    expect(find.text('Recurring task moved to its next date'), findsOneWidget);
    await choose(tester, 'Undo');
    expect(tasks.did.last, 'undo finish r1');
  });

  testWidgets('a late answer about an earlier task leaves the snack bar alone',
      (WidgetTester tester) async {
    await show(tester);
    final Completer<Changed> slow = tasks.answer = Completer<Changed>();
    await swipe(tester, 'Water plants', right: true);
    tasks.answer = null;
    await swipe(tester, 'Buy milk', right: true);
    slow.complete((outcome: SubmitOutcome.sent, recurred: true, canUndo: true));
    await tester.pumpAndSettle();
    expect(find.text('Finished "Buy milk"'), findsOneWidget);
  });

  testWidgets('what the server refuses is said', (WidgetTester tester) async {
    await show(tester);
    tasks.answer = Completer<Changed>();
    await swipe(tester, 'Buy milk', right: true);
    tasks.answer!.completeError(ApiException('Task not found'));
    await tester.pumpAndSettle();
    expect(find.text('Task not found'), findsOneWidget);
  });

  testWidgets('deleting in the editor asks nothing and can be undone', (WidgetTester tester) async {
    await show(tester);
    await tester.tap(find.text('Buy milk'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    expect(find.byType(TaskEditorScreen), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Deleted "Buy milk"'), findsOneWidget);
    await choose(tester, 'Undo');
    expect(tasks.did, <String>['delete t1', 'undo delete t1']);
    expect(find.byType(TaskCard), findsNWidgets(2));
  });

  testWidgets('the snack bar leaves "New task" within reach', (WidgetTester tester) async {
    await show(tester, inShell: true);
    tester.view.physicalSize = const Size(360, 800);
    await tester.pumpAndSettle();
    await swipe(tester, 'Buy milk', right: true);
    expect(find.text('Undo').hitTestable(), findsOneWidget);
    expect(find.byTooltip('New task').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // It used to take up half the screen.
  testWidgets('a long title is named short in the snack bar', (WidgetTester tester) async {
    const String long = 'Send the quarterly figures to the accountant and ask about the rest';
    await show(tester, rows: <Task>[task('t1', long)]);
    await swipe(tester, long, right: true);
    expect(find.text('Finished "Send the quarterly figures to…"'), findsOneWidget);
  });

  testWidgets('the snack bar names the day as in a sentence', (WidgetTester tester) async {
    await show(tester);
    for (final (String item, String day) in <(String, String)>[
      ('Tomorrow', 'tomorrow'),
      ('Next week', 'Jan 4, 2027'),
    ]) {
      await swipe(tester, 'Buy milk', right: false);
      await choose(tester, item);
      expect(find.text('Moved "Buy milk" to $day'), findsOneWidget);
    }
  });
}
