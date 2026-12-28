import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/fake_server.dart';

/// Something made without a signal that the server then refuses. It stays on the
/// screen, because the user typed it, and from there it can be put right or deleted.
///
/// The one way this happens in daily life: a task for a list that was deleted on the
/// web in the meantime.
void main() {
  late FakeServer server;
  late App app;

  setUp(() async {
    server = await FakeServer.start();
    server.put('lists', <String, dynamic>{'id': 'l1', 'name': 'Groceries'});
    app = await App.open(server, await emptyDisk());
    await until(
      () => app.read(tasksControllerProvider).hasValue && app.read(listsControllerProvider).hasValue,
      'the lists',
    );
  });

  TasksController tasks() => app.read(tasksControllerProvider.notifier);
  List<Task> shown() => app.read(allTasksProvider);
  Task task(String title) => shown().singleWhere((Task t) => t.title == title);
  List<Object?> onServer(String field) => server.rows('tasks').map((Row t) => t[field]).toList();
  int unsent() => app.read(unsentCountProvider);

  /// Do [things] out of range and come back, to hear what the server says to them.
  Future<void> away(Future<void> Function() things) async {
    server.reachable = false;
    await things();
    server
      ..remove('lists', 'l1') // meanwhile, on the web
      ..reachable = true;
    await app.read(queueFlusherProvider).flush(force: true);
    await until(() => app.read(pendingOpsProvider).isEmpty, 'the queue to go out');
  }

  Future<void> milkForGroceries() async {
    await tasks().create(<String, dynamic>{'title': 'Buy milk', 'listId': 'l1'});
    await tasks().update(task('Buy milk').id, <String, dynamic>{'title': 'Buy oat milk'});
  }

  test('stays on the screen, and is not on the server', () async {
    await away(milkForGroceries);
    expect(shown().single.title, 'Buy oat milk');
    expect(server.rows('tasks'), isEmpty);
    expect(unsent(), 2);
  });

  test('is deleted for good, with all that was done to it', () async {
    await away(() async {
      await milkForGroceries();
      await tasks().create(<String, dynamic>{'title': 'Bring a bag', 'parentTaskId': shown().single.id});
    });

    expect(await tasks().delete(task('Buy oat milk').id), SubmitOutcome.sent);
    expect(shown(), isEmpty);
    expect(unsent(), 0);
    expect(server.asked.where((String r) => r.startsWith('DELETE')), isEmpty);
  });

  test('is saved once it is put right', () async {
    await away(() async {
      await milkForGroceries();
      await tasks().create(<String, dynamic>{'title': 'Bring a bag', 'parentTaskId': shown().single.id});
      await tasks().complete(task('Bring a bag').id);
    });

    // What the form sends: everything on the screen, and null for what is not set.
    final SubmitOutcome outcome = await tasks().update(task('Buy oat milk').id, <String, dynamic>{
      'title': 'Buy oat milk',
      'description': null,
      'dueDate': '',
      'listId': null,
      'tags': <String>[],
    });
    expect(outcome, SubmitOutcome.sent);
    await until(() => unsent() == 0, 'what was waiting for it to go out too');

    expect(onServer('title'), <String>['Buy oat milk', 'Bring a bag']);
    expect(onServer('parentTaskId'), <String?>[null, server.rows('tasks').first['id'] as String]);
    expect(server.rows('tasks').last['status'], 'completed');
    expect(server.rows('tasks').first, isNot(contains('dueDate')));
    expect(shown().map((Task t) => t.title), <String>['Buy oat milk', 'Bring a bag']);
  });

  test('is saved without its list, when that is what was refused', () async {
    await away(() async {
      await app.read(listsControllerProvider.notifier).create('Much too long ' * 10);
      final TaskList list = app.read(allListsProvider).singleWhere((TaskList l) => l.id != 'l1');
      await tasks().create(<String, dynamic>{'title': 'Buy milk', 'listId': list.id});
    });
    expect(unsent(), 2);

    // The task itself never went out, so there is nobody to ask about it.
    await tasks().update(shown().single.id, <String, dynamic>{'listId': null});
    await until(() => unsent() == 1, 'the task to go out');
    expect(onServer('title'), <String>['Buy milk']);
  });

  test('says so when it is ticked, which would not show, and keeps the tick from before', () async {
    await away(() async {
      await milkForGroceries();
      await tasks().complete(shown().single.id);
    });
    expect(shown().single.isCompleted, isFalse);
    await expectLater(
      tasks().complete(shown().single.id),
      throwsA(isA<ApiException>().having((ApiException e) => e.message, 'message', contains('List not found'))),
    );

    await tasks().update(shown().single.id, <String, dynamic>{'listId': null});
    await until(() => unsent() == 0, 'all of it to go out');
    expect(onServer('title'), <String>['Buy oat milk']);
    // Twice would move a task that repeats two days on.
    expect(server.asked.where((String r) => r.endsWith('/complete')), hasLength(1));
  });

  test('says why when it is refused again, and stays as it is now', () async {
    await away(milkForGroceries);

    await expectLater(
      tasks().update(shown().single.id, <String, dynamic>{'title': 'Buy soy milk', 'listId': 'l1'}),
      throwsA(isA<ApiException>().having((ApiException e) => e.message, 'message', 'List not found')),
    );
    expect(shown().single.title, 'Buy soy milk');
    expect(server.rows('tasks'), isEmpty);
  });

  test('waits with the rest when it is put right without a signal', () async {
    await away(milkForGroceries);
    server.reachable = false;

    expect(
      await tasks().update(shown().single.id, <String, dynamic>{'title': 'Buy soy milk', 'listId': null}),
      SubmitOutcome.deferred,
    );
    expect(shown().single.title, 'Buy soy milk');

    server.reachable = true;
    await app.read(queueFlusherProvider).flush(force: true);
    expect(onServer('title'), <String>['Buy soy milk']);
    expect(unsent(), 0);
  });

  for (final String how in <String>['put right', 'tried again']) {
    test('takes along what was added to it behind something else, when $how', () async {
      await away(milkForGroceries);
      server.reachable = false;
      await tasks().create(<String, dynamic>{'title': 'First in line'});
      await tasks().create(<String, dynamic>{'title': 'Bring a bag', 'parentTaskId': task('Buy oat milk').id});
      server.put('lists', <String, dynamic>{'id': 'l1', 'name': 'Groceries'});
      how == 'put right'
          ? await tasks().update(task('Buy oat milk').id, <String, dynamic>{'listId': null})
          : await app.read(queueFlusherProvider).retryDead(app.read(deadOpsProvider).first.id);

      server.reachable = true;
      await app.read(queueFlusherProvider).flush(force: true);
      await until(() => unsent() == 0, 'all of it to go out');
      expect(onServer('title'), <String>['First in line', 'Buy oat milk', 'Bring a bag']);
    });
  }

  test('goes with what was waiting for it when it is tried again', () async {
    await away(() async {
      await milkForGroceries();
      await tasks().create(<String, dynamic>{'title': 'Bring a bag', 'parentTaskId': shown().single.id});
    });
    server.put('lists', <String, dynamic>{'id': 'l1', 'name': 'Groceries'}); // made again elsewhere

    final Future<void> again =
        app.read(queueFlusherProvider).retryDead(app.read(deadOpsProvider).first.id);
    expect(task('Buy oat milk').title, 'Buy oat milk'); // not as it was before the edit
    await again;
    await until(() => unsent() == 0, 'all of it to go out');
    expect(onServer('title'), <String>['Buy oat milk', 'Bring a bag']);
  });

  test('is gone, if it was deleted before the server refused it', () async {
    await away(() async {
      await milkForGroceries(); // tried once already, so it may be there
      await tasks().delete(shown().single.id);
    });
    expect(shown(), isEmpty);
    expect(unsent(), 0);
  });

  test('a list that is deleted leaves the tasks that were typed into it', () async {
    late String list;
    await away(() async {
      await app.read(listsControllerProvider.notifier).create('A name ' * 20);
      list = app.read(allListsProvider).last.id;
      await tasks().create(<String, dynamic>{'title': 'Buy milk', 'listId': list});
      await tasks().complete(task('Buy milk').id);
    });
    expect(server.rows('tasks'), isEmpty);
    expect(app.read(allListsProvider).map((TaskList l) => l.id), contains(list));

    await app.read(listsControllerProvider.notifier).delete(list);
    await until(() => unsent() == 0, 'the task to go out');
    expect(app.read(allListsProvider).map((TaskList l) => l.id), isNot(contains(list)));
    expect(server.rows('tasks').single, containsPair('status', 'completed'));
    expect(server.rows('tasks').single, isNot(contains('listId')));
  });

  test('time spent on a task counts, even if the task is deleted before it was sent', () async {
    server.reachable = false;
    await tasks().create(<String, dynamic>{'title': 'First in line'});
    await tasks().create(<String, dynamic>{'title': 'Write'});
    app.read(focusControllerProvider.notifier).setTask(task('Write').id);
    await app.read(focusControllerProvider.notifier).start();
    await tasks().delete(task('Write').id);

    server.reachable = true;
    await app.read(queueFlusherProvider).flush(force: true);
    await until(() => unsent() == 0, 'the queue to go out');
    expect(onServer('title'), <String>['First in line']);
    expect(server.rows('focusSessions').single, isNot(contains('taskId')));
  });

  test('so does time that is spent after that, with the task still chosen', () async {
    server.reachable = false;
    await tasks().create(<String, dynamic>{'title': 'First in line'});
    await tasks().create(<String, dynamic>{'title': 'Write'});
    app.read(focusControllerProvider.notifier).setTask(task('Write').id);
    await tasks().delete(task('Write').id);
    await app.read(focusControllerProvider.notifier).start();

    server.reachable = true;
    await app.read(queueFlusherProvider).flush(force: true);
    await until(() => unsent() == 0, 'the queue to go out');
    expect(server.rows('focusSessions').single, isNot(contains('taskId')));
  });
}
