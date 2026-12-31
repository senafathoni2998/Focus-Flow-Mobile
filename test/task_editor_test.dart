import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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

/// Save takes what is on the screen — including a tag that was typed but never
/// confirmed with the plus button, which used to vanish without a word.

class _RecordingTasks extends TasksController {
  _RecordingTasks(super.ref, this.saved);
  final List<Map<String, dynamic>> saved;

  @override
  TaskChange remove(String id) =>
      TaskChange(Future<Changed>.error(ApiException('This step cannot go')), () async {});

  /// What the next create waits for, when set. It may be told to fail.
  Completer<void>? answer;

  /// The title that is refused.
  String? unwanted;

  @override
  Future<void> load() async => state = const AsyncValue<List<Task>>.data(<Task>[]);

  @override
  Future<SubmitOutcome> create(Map<String, dynamic> body) async {
    saved.add(body);
    await answer?.future;
    if (body['title'] == unwanted) throw ApiException('Parent task not found');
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
  final List<TaskList> lists;
  @override
  Future<void> load() async => become(lists);
  void become(List<TaskList> lists) => state = AsyncValue<List<TaskList>>.data(lists);
  void fail() => state = AsyncValue<List<TaskList>>.error('Unauthorized', StackTrace.empty);
}

/// Only who is signed in.
class _Queue implements QueueFlusher {
  @override
  String? account = 'u1';
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _NoTags extends TagsController {
  _NoTags(super.ref);
  @override
  Future<void> load() async {}
}

void main() {
  late List<Map<String, dynamic>> saved;
  late _RecordingTasks tasks;
  late _Queue queue;
  late ProviderContainer app;

  Future<void> open(
    WidgetTester tester, {
    Task? task,
    List<TaskList> lists = const <TaskList>[],
    List<Goal> goals = const <Goal>[],
    Widget? home,
    DateTime? now,
  }) async {
    saved = <Map<String, dynamic>>[];
    queue = _Queue();
    // Tall enough for the whole form: it is a lazy list, and a field that is off
    // screen does not exist yet.
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        queueFlusherProvider.overrideWithValue(queue),
        if (now != null) clockProvider.overrideWithValue(() => now),
        tasksControllerProvider.overrideWith((Ref ref) => _RecordingTasks(ref, saved)),
        tagsControllerProvider.overrideWith((Ref ref) => _NoTags(ref)),
        listsControllerProvider.overrideWith((Ref ref) => _Lists(ref, lists)),
        subtasksByParentProvider.overrideWithValue(<String, List<Task>>{
          't1': <Task>[Task.fromJson(<String, dynamic>{'id': 's1', 'title': 'Find the keys'})],
        }),
        allGoalsProvider.overrideWithValue(goals),
      ],
      child: MaterialApp(
        home: home ?? Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => TaskEditorScreen(task: task)),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    app = ProviderScope.containerOf(tester.element(find.byType(home == null ? TextButton : TasksScreen)));
    tasks = app.read(tasksControllerProvider.notifier) as _RecordingTasks;
    if (home != null) return;
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  /// The lists change while the form is open.
  Future<void> listsBecome(WidgetTester tester, List<TaskList> lists) async {
    (app.read(listsControllerProvider.notifier) as _Lists).become(lists);
    await tester.pumpAndSettle();
  }

  /// A list that was made without a signal has been sent, and has got its real id.
  Future<void> sent(WidgetTester tester, String localId, TaskList list) async {
    app.read(queueIdMapProvider.notifier).state = <String, String>{localId: list.id};
    await listsBecome(tester, <TaskList>[list]);
  }

  Finder field(String hint) => find.widgetWithText(TextField, hint);

  testWidgets('the long name of a list or a goal stays on the screen', (WidgetTester tester) async {
    const String long = 'Everything that has to be done before we can move into the new house';
    await open(
      tester,
      task: Task.fromJson(
          <String, dynamic>{'id': 't1', 'title': 'Paint', 'listId': 'l1', 'goalId': 'g1'}),
      lists: <TaskList>[
        TaskList.fromJson(<String, dynamic>{'id': 'l1', 'name': long}),
      ],
      goals: <Goal>[
        Goal.fromJson(<String, dynamic>{'id': 'g1', 'title': long, 'status': 'active'}),
      ],
    );

    expect(tester.takeException(), isNull); // "A RenderFlex overflowed by 376 pixels on the right"
    for (final Element name in find.textContaining(long).evaluate()) {
      expect((name.renderObject! as RenderParagraph).didExceedMaxLines, isTrue); // ends in "…"
    }
  });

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

  testWidgets('a tag that is too long is said at once, and the task waits for it',
      (WidgetTester tester) async {
    await open(tester);
    await tester.enterText(field('Title'), 'Buy milk');
    await tester.enterText(field('Add a tag'), 'x' * 51);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('A tag can have at most 50 characters.'), findsOneWidget);
    expect(find.byType(Chip), findsNothing);

    await tester.tap(find.text('Create task'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty);

    // It is still in the input, to be made shorter.
    await tester.enterText(find.widgetWithText(TextField, 'x' * 51), 'x' * 50);
    await tester.tap(find.text('Create task'));
    await tester.pumpAndSettle();
    expect(saved.single['tags'], <String>['x' * 50]);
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

  group('the date and the reminders', () {
    final Task water = Task.fromJson(<String, dynamic>{
      'id': 't1',
      'title': 'Water the plants',
      'dueDate': '2026-12-29',
      'recurrence': <String, dynamic>{'freq': 'daily'},
      'reminders': <Map<String, dynamic>>[
        <String, dynamic>{'id': 'm1', 'triggerAt': DateTime(2026, 12, 29, 9, 0, 37).toUtc().toIso8601String()},
      ],
    });
    Future<void> save(WidgetTester tester) async {
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
    }

    testWidgets('are only sent when they were changed', (WidgetTester tester) async {
      // Finished without a signal, it goes on to its next day first. An old date that
      // was sent along brought it back, and its reminders with it.
      await open(tester, task: water);
      await tester.enterText(field('Title').first, 'Water the ferns');
      await save(tester);
      expect(saved.single['title'], 'Water the ferns');
      expect(saved.single.keys, isNot(contains('dueDate')));
      expect(saved.single.keys, isNot(contains('reminders')));
    });

    testWidgets('are left alone by a rule that does not move the date', (WidgetTester tester) async {
      await open(tester, task: water);
      await tester.tap(find.text('Count from the day it is finished'));
      await tester.pumpAndSettle();
      await save(tester);
      expect(saved.single.keys, contains('recurrence'));
      expect(saved.single.keys, isNot(contains('dueDate')));
      expect(saved.single.keys, isNot(contains('reminders')));
    });

    testWidgets('go to another day together', (WidgetTester tester) async {
      await open(tester, task: water);
      await tester.tap(find.byIcon(Icons.event));
      await tester.pumpAndSettle();
      await tester.tap(find.text('31'));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await save(tester);
      expect(saved.single['dueDate'], '2026-12-31');
      expect(saved.single['reminders'], <String>[DateTime(2026, 12, 31, 9, 0, 37).toUtc().toIso8601String()]);
    });
  });

  final TaskList work = TaskList(id: 'l1', name: 'Work');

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

      expect(find.text('"Bring a bag" was not added. Parent task not found'), findsOneWidget);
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

    group('while another one is still on its way', () {
      Iterable<Object?> titles() => saved.map((Map<String, dynamic> m) => m['title']);
      Future<void> addOneAndSaveWithTheNext(WidgetTester tester) async {
        await open(tester, task: milk());
        tasks.answer = Completer<void>();
        await type(tester, 'Bring a bag');
        await tester.tap(find.byIcon(Icons.add).last);
        await type(tester, 'Ask the price');
        await press(tester, 'Save changes');
      }

      testWidgets('comes after it, even if the form is left', (WidgetTester tester) async {
        await addOneAndSaveWithTheNext(tester);
        await tester.pageBack();
        for (int i = 0; i < 3; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        expect(find.text('Edit task'), findsNothing);
        expect(titles(), <String>['Bring a bag']);
        tasks.answer!.complete();
        await tester.pumpAndSettle();
        expect(titles(), <String>['Bring a bag', 'Ask the price', 'Buy milk']);
      });

      for (final bool left in <bool>[true, false]) {
        testWidgets('is not sent in the name of who signed in meanwhile (form left: $left)', (WidgetTester tester) async {
          await addOneAndSaveWithTheNext(tester);
          if (left) await tester.pageBack();
          for (int i = 0; i < 3; i++) {
            await tester.pump(const Duration(seconds: 1));
          }
          queue.account = 'u2';
          tasks.answer!.complete();
          await tester.pumpAndSettle();
          expect(titles(), <String>['Bring a bag']);
        });
      }

      testWidgets('does not close the form when that one is refused', (WidgetTester tester) async {
        await addOneAndSaveWithTheNext(tester);
        tasks.unwanted = 'Bring a bag';
        tasks.answer!.complete();
        await tester.pumpAndSettle();
        expect(titles(), <String>['Bring a bag', 'Ask the price']);
        expect(find.text('"Bring a bag" was not added. Parent task not found'), findsOneWidget);
      });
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
      await open(tester, task: milk(listId: 'l1'), lists: <TaskList>[work]);
      expect(find.text('Work'), findsOneWidget);
      await listsBecome(tester, <TaskList>[]);
      expect(find.text('Inbox'), findsOneWidget);
      expect(await listsAfterSaving(tester), <Object?>[null, null]);
    });

    testWidgets('and where a step goes that is added there and then', (WidgetTester tester) async {
      await open(tester, task: milk(listId: 'l1'), lists: <TaskList>[work]);
      await listsBecome(tester, <TaskList>[]);
      await tester.enterText(field('Add a subtask'), 'Bring a bag');
      await tester.tap(find.byIcon(Icons.add).last);
      await tester.pumpAndSettle();
      expect(saved.single, isNot(contains('listId')));
    });

    testWidgets('is where a new task goes no more, when a saved view still names it', (WidgetTester tester) async {
      await open(tester, home: const TasksScreen(), lists: <TaskList>[work]);
      app.read(taskFilterProvider.notifier).state = const TaskFilter(listId: 'l9');
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('All details'));
      await tester.pumpAndSettle();
      expect(find.text('Inbox'), findsOneWidget);
      await tester.enterText(field('Title'), 'Write the report');
      await tester.tap(find.text('Create task'));
      await tester.pumpAndSettle();
      expect(saved.single, isNot(contains('listId')));
    });

    testWidgets('was made on this phone and given up since', (WidgetTester tester) async {
      await open(tester, task: milk(listId: 'local_l9'), lists: <TaskList>[work]);
      expect(await listsAfterSaving(tester), <Object?>[null, null]);
    });

    testWidgets('is not one of which nothing is known since the session expired', (WidgetTester tester) async {
      await open(tester, task: milk(listId: 'l1'), lists: <TaskList>[work]);
      (app.read(listsControllerProvider.notifier) as _Lists).fail();
      await tester.pumpAndSettle();
      expect(await listsAfterSaving(tester), <Object?>['l1', 'l1']);
    });

    testWidgets('is not one that this phone does not know yet', (WidgetTester tester) async {
      await open(tester, task: milk(listId: 'made on the web'), lists: <TaskList>[work]);
      expect(await listsAfterSaving(tester), <Object?>['made on the web', 'made on the web']);
    });
  });

  group('a list that was made without a signal, and has been sent since', () {
    testWidgets('is still the one that was chosen in the form', (WidgetTester tester) async {
      await open(tester, task: milk(listId: 'local_1'), lists: <TaskList>[TaskList(id: 'local_1', name: 'Work')]);
      await sent(tester, 'local_1', work);
      expect(find.text('Work'), findsOneWidget);
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      expect(saved.single['listId'], 'l1');
    });

    testWidgets('is still the one being looked at, and gets what is added there', (WidgetTester tester) async {
      await open(tester, home: const TasksScreen(), lists: <TaskList>[TaskList(id: 'local_1', name: 'Work')]);
      app.read(taskFilterProvider.notifier).state = const TaskFilter(listId: 'local_1');
      await sent(tester, 'local_1', work);
      expect(find.widgetWithText(AppBar, 'Work'), findsOneWidget);

      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('All details'));
      await tester.pumpAndSettle();
      await tester.enterText(field('Title'), 'Write the report');
      await tester.tap(find.text('Create task'));
      await tester.pumpAndSettle();
      expect(saved.single['listId'], 'l1');
    });
  });

  // The form is a lazy list: what has been scrolled far enough away is built anew.
  testWidgets('a wrong number is still there after it was scrolled away and back',
      (WidgetTester tester) async {
    await open(tester,
        task: Task.fromJson(<String, dynamic>{
          'id': 't1',
          'title': 'Water the plants',
          'dueDate': '2026-12-28',
          'recurrence': <String, dynamic>{'freq': 'daily'},
        }));
    tester.view.physicalSize = const Size(400, 500);
    await tester.pumpAndSettle();
    final Finder every = find.widgetWithText(TextField, 'Every how many days');
    final Finder form = find.byType(ListView).first;
    Future<void> scrollTo(Finder what, double by) async {
      await tester.scrollUntilVisible(what, by,
          scrollable: find.descendant(of: form, matching: find.byType(Scrollable)).first);
      await tester.pumpAndSettle();
    }

    await scrollTo(every, 200);
    await tester.enterText(every, '0');
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus(); // or the field is kept
    await tester.pump();
    await tester.drag(form, const Offset(0, 3000));
    await tester.pumpAndSettle();
    await tester.drag(form, const Offset(0, -3000));
    await tester.pumpAndSettle();
    await scrollTo(find.text('Save changes'), 200);
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(find.text('Check the numbers under Repeat.'), findsOneWidget);
    expect(saved, isEmpty);
    await scrollTo(every, -100);

    // Save must not be refused for something that is nowhere to be seen.
    expect(tester.widget<TextField>(every).controller!.text, '0');
    expect(find.text('1 to 99'), findsOneWidget);
  });

  group('that Android can be late', () {
    late bool allowed;

    Future<void> openWith(WidgetTester tester, List<String> reminders) {
      allowed = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (MethodCall c) async => switch (c.method) {
                'canScheduleExactNotifications' => allowed,
                'requestExactAlarmsPermission' => allowed = true,
                _ => null,
              });
      return open(
        tester,
        task: Task.fromJson(<String, dynamic>{
          'id': 't1',
          'title': 'Water the plants',
          'reminders': <Map<String, dynamic>>[
            for (final String at in reminders) <String, dynamic>{'id': at, 'triggerAt': at},
          ],
        }),
      );
    }

    testWidgets('is said below a reminder, until the phone may ring on the second', (WidgetTester tester) async {
      await openWith(tester, <String>['2026-12-28T09:00:00.000Z']);
      expect(find.textContaining('minutes late'), findsOneWidget);
      await tester.tap(find.text('Allow alarms'));
      await tester.pumpAndSettle();
      expect(find.textContaining('minutes late'), findsNothing);
    });

    testWidgets('is not said to who has none', (WidgetTester tester) async {
      await openWith(tester, <String>[]);
      expect(find.textContaining('minutes late'), findsNothing);
    });
  });

  group('the time of a new reminder', () {
    Future<TimeOfDay> offered(WidgetTester tester, DateTime now, {String? due}) async {
      await open(
        tester,
        now: now,
        task: Task.fromJson(<String, dynamic>{'id': 't1', 'title': 'Water the plants', 'dueDate': due}),
      );
      await tester.tap(find.text('Add reminder'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      return tester.widget<TimePickerDialog>(find.byType(TimePickerDialog)).initialTime;
    }

    testWidgets('is still to come when it is for today', (WidgetTester tester) async {
      expect(await offered(tester, DateTime(2026, 12, 28, 17, 53)), const TimeOfDay(hour: 18, minute: 0));
    });

    testWidgets('and late in the evening too', (WidgetTester tester) async {
      expect(await offered(tester, DateTime(2026, 12, 28, 23, 10)), const TimeOfDay(hour: 23, minute: 59));
    });

    testWidgets('is in the morning of another day', (WidgetTester tester) async {
      expect(await offered(tester, DateTime(2026, 12, 28, 17, 53), due: '2027-01-04'),
          const TimeOfDay(hour: 9, minute: 0));
    });

    testWidgets('that is there already is not added again', (WidgetTester tester) async {
      await offered(tester, DateTime(2026, 12, 28, 17, 53));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add reminder'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Dec 28, 6:00 PM'), findsOneWidget);
    });
  });
}
