import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/features/tasks/task_editor_screen.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';

/// Save takes what is on the screen — including a tag that was typed but never
/// confirmed with the plus button, which used to vanish without a word.

class _RecordingTasks extends TasksController {
  _RecordingTasks(super.ref, this.saved);
  final List<Map<String, dynamic>> saved;

  @override
  Future<SubmitOutcome> delete(String id) => throw ApiException('This step cannot go');

  /// What the next create waits for, when set. It may be told to fail.
  Completer<void>? answer;

  @override
  Future<void> load() async {}

  @override
  Future<SubmitOutcome> create(Map<String, dynamic> body) async {
    saved.add(body);
    await answer?.future;
    return SubmitOutcome.sent;
  }

  @override
  Future<SubmitOutcome> update(String id, Map<String, dynamic> body, {DateTime? basedOn}) async {
    saved.add(<String, dynamic>{...body, 'basedOn': basedOn});
    return SubmitOutcome.sent;
  }
}

class _Lists extends ListsController {
  _Lists(super.ref, this.lists);
  final List<TaskList>? lists; // null: not here yet
  @override
  Future<void> load() async {
    if (lists != null) state = AsyncValue<List<TaskList>>.data(lists!);
  }
}

class _NoTags extends TagsController {
  _NoTags(super.ref);
  @override
  Future<void> load() async {}
}

void main() {
  late List<Map<String, dynamic>> saved;
  late _RecordingTasks tasks;

  Future<void> open(WidgetTester tester, {Task? task, List<TaskList>? lists = const <TaskList>[]}) async {
    saved = <Map<String, dynamic>>[];
    // Tall enough for the whole form: it is a lazy list, and a field that is off
    // screen does not exist yet.
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        tasksControllerProvider.overrideWith((Ref ref) => _RecordingTasks(ref, saved)),
        tagsControllerProvider.overrideWith((Ref ref) => _NoTags(ref)),
        listsControllerProvider.overrideWith((Ref ref) => _Lists(ref, lists)),
        allListsProvider.overrideWithValue(lists ?? const <TaskList>[]),
        subtasksByParentProvider.overrideWithValue(<String, List<Task>>{
          't1': <Task>[Task.fromJson(<String, dynamic>{'id': 's1', 'title': 'Find the keys'})],
        }),
        allGoalsProvider.overrideWithValue(const []),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => TaskEditorScreen(task: task)),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    tasks = ProviderScope.containerOf(tester.element(find.byType(TaskEditorScreen)))
        .read(tasksControllerProvider.notifier) as _RecordingTasks;
  }

  Finder field(String hint) => find.widgetWithText(TextField, hint);

  testWidgets('a new task keeps a tag left in the input', (WidgetTester tester) async {
    await open(tester);
    await tester.enterText(field('Title'), 'Buy milk');
    await tester.enterText(field('Add a tag'), 'errands');
    await tester.tap(find.text('Create task'));
    await tester.pumpAndSettle();

    expect(saved.single['tags'], <String>['errands']);
  });

  testWidgets('an edited task keeps it too, next to the tags it had', (WidgetTester tester) async {
    await open(
      tester,
      task: Task.fromJson(<String, dynamic>{
        'id': 't1',
        'title': 'Buy milk',
        'tags': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'tag1', 'name': 'errands'},
        ],
      }),
    );
    await tester.enterText(field('Add a tag'), 'urgent');
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    expect(saved.single['tags'], <String>['errands', 'urgent']);
  });

  testWidgets('an edit says which version it was made on', (WidgetTester tester) async {
    await open(
      tester,
      task: Task.fromJson(<String, dynamic>{
        'id': 't1',
        'title': 'Buy milk',
        'updatedAt': '2026-12-27T09:00:00.000Z',
      }),
    );
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    expect((saved.single['basedOn'] as DateTime).toUtc(), DateTime.utc(2026, 12, 27, 9));
  });

  Task milk({String? listId}) =>
      Task.fromJson(<String, dynamic>{'id': 't1', 'title': 'Buy milk', 'listId': listId});

  group('a step typed, but not added yet, when the task is saved', () {
    Future<void> type(WidgetTester tester, String text) => tester.enterText(field('Add a subtask'), text);
    Future<void> press(WidgetTester tester, String button) async {
      await tester.tap(find.text(button));
      await tester.pump();
    }

    testWidgets('is saved with it, and first', (WidgetTester tester) async {
      await open(tester, task: milk());
      await type(tester, 'Bring a bag');
      await press(tester, 'Save changes');
      await tester.pumpAndSettle();

      expect(saved.map((Map<String, dynamic> m) => m['title']), <String>['Bring a bag', 'Buy milk']);
      expect(saved.first['parentTaskId'], 't1');
      expect(find.text('Edit task'), findsNothing);
    });

    testWidgets('keeps the form open when it is refused', (WidgetTester tester) async {
      await open(tester, task: milk());
      tasks.answer = Completer<void>()..future.ignore();
      await type(tester, 'Bring a bag');
      await press(tester, 'Save changes');
      tasks.answer!.completeError(ApiException('Parent task not found'));
      await tester.pumpAndSettle();

      expect(find.text('Parent task not found'), findsOneWidget);
      expect(find.text('Bring a bag'), findsOneWidget);
      expect(saved, hasLength(1));

      tasks.answer = null;
      await press(tester, 'Save changes');
      await tester.pumpAndSettle();
      expect(saved, hasLength(3));
    });

    testWidgets('is added once, however often it is asked for', (WidgetTester tester) async {
      await open(tester, task: milk());
      tasks.answer = Completer<void>();
      await type(tester, 'Bring a bag');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await press(tester, 'Save changes');
      expect(saved, hasLength(1));

      await type(tester, 'Bring a big bag'); // meanwhile
      tasks.answer!.complete();
      tasks.answer = null;
      await tester.pumpAndSettle();
      expect(saved.map((Map<String, dynamic> m) => m['title']),
          <String>['Bring a bag', 'Bring a big bag', 'Buy milk']);
    });

    testWidgets('is still there after looking at the top of the form', (WidgetTester tester) async {
      await open(tester, task: milk());
      tester.view.physicalSize = const Size(800, 500); // a real screen shows a part of it
      await tester.pumpAndSettle();
      final Finder form = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(field('Add a subtask'), 200, scrollable: form);
      await type(tester, 'Bring a bag');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.scrollUntilVisible(field('Title'), -200, scrollable: form);
      await press(tester, 'Save changes');
      await tester.pumpAndSettle();
      expect(saved.first['title'], 'Bring a bag');
    });
  });

  testWidgets('a step that cannot be deleted says so', (WidgetTester tester) async {
    await open(tester, task: milk());
    await tester.tap(find.descendant(
        of: find.widgetWithText(ListTile, 'Find the keys'), matching: find.byIcon(Icons.clear)));
    await tester.pumpAndSettle();
    expect(find.text('This step cannot go'), findsOneWidget);
  });

  group('a list that is gone', () {
    /// Where the task goes, and the step that was typed with it.
    Future<List<Object?>> listsAfterSaving(WidgetTester tester) async {
      await tester.enterText(field('Add a subtask'), 'Bring a bag');
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      return saved.map((Map<String, dynamic> m) => m['listId']).toList();
    }

    testWidgets('shows as Inbox, so that is where the task goes', (WidgetTester tester) async {
      await open(tester, task: milk(listId: 'gone'), lists: <TaskList>[TaskList(id: 'l1', name: 'Work')]);
      expect(find.text('Inbox'), findsOneWidget);
      expect(await listsAfterSaving(tester), <Object?>[null, null]);
    });

    testWidgets('is not one that has not come yet', (WidgetTester tester) async {
      await open(tester, task: milk(listId: 'l1'), lists: null);
      expect(await listsAfterSaving(tester), <Object?>['l1', 'l1']);
    });
  });
}
