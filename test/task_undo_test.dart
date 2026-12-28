import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/goals_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/fake_server.dart';

/// Finishing, moving and deleting a task can be taken back, with or without a signal.

void main() {
  late FakeServer server;
  late Directory disk;

  setUp(() async {
    disk = await emptyDisk();
    server = await FakeServer.start();
    server
      ..put('tasks', <String, dynamic>{
        'id': 't1',
        'title': 'Buy milk',
        'status': 'in-progress',
        'dueDate': '2026-12-28',
        'tags': <Row>[<String, dynamic>{'id': 'g1', 'name': 'shop'}],
      })
      ..put('tasks', <String, dynamic>{'id': 's1', 'title': 'Find the bag', 'parentTaskId': 't1'})
      ..put('tasks', <String, dynamic>{
        'id': 'r1',
        'title': 'Water the plants',
        'status': 'todo',
        'dueDate': '2026-12-28',
        'recurrence': <String, dynamic>{'freq': 'daily'},
      });
  });

  Future<App> open() async {
    final App app = await App.open(server, disk);
    await until(() => app.read(tasksControllerProvider).hasValue, 'the tasks');
    return app;
  }

  TasksController tasks(App app) => app.read(tasksControllerProvider.notifier);
  Task? shown(App app, String id) =>
      app.read(allTasksProvider).where((Task t) => t.id == id).firstOrNull;
  String? due(App app, String id) => shown(app, id)?.dueDate?.toIso8601String().substring(0, 10);
  List<QueuedOp> unsent(App app) => app.read(pendingOpsProvider);
  Row? onServer(String id) => server.row('tasks', id);

  /// The writes that reached the server, without the question of who is there.
  List<String> wrote() =>
      server.asked.where((String a) => !a.startsWith('GET')).toList();

  /// Without a signal, and with something already waiting, so that what comes next
  /// is not even tried.
  Future<void> cutOff(App app) async {
    server.reachable = false;
    await tasks(app).create(<String, dynamic>{'title': 'First in line'});
  }

  Future<void> reconnect(App app) async {
    server.reachable = true;
    await app.read(queueFlusherProvider).flush(force: true);
    await until(() => unsent(app).isEmpty, 'the queue to drain');
  }

  group('finishing', () {
    test('is taken back by putting the former status back', () async {
      final App app = await open();
      final TaskChange change = tasks(app).finish('t1');
      expect((await change.done).canUndo, isTrue);
      expect(onServer('t1')!['status'], 'completed');

      await change.undo();
      await until(() => onServer('t1')!['status'] == 'in-progress', 'the undo');
      expect(shown(app, 't1')!.status, 'in-progress');
      expect(wrote(), <String>['POST /tasks/t1/complete', 'PATCH /tasks/t1']);
    });

    test('is never sent when it is taken back before that', () async {
      final App app = await open();
      await cutOff(app);
      final TaskChange change = tasks(app).finish('t1');
      await change.done;
      expect(shown(app, 't1')!.isCompleted, isTrue);

      await change.undo();
      expect(shown(app, 't1')!.status, 'in-progress');
      expect(unsent(app), hasLength(1));
      await reconnect(app);
      expect(wrote(), <String>['POST /tasks']);
    });

    test('can be taken back while it is on its way', () async {
      final App app = await open();
      final void Function() answer = server.hold('/tasks/t1/complete');
      final TaskChange change = tasks(app).finish('t1');
      await until(() => wrote().isNotEmpty, 'the request');
      await change.undo();
      expect(shown(app, 't1')!.status, 'in-progress');
      answer();
      await until(() => onServer('t1')!['status'] == 'in-progress' && unsent(app).isEmpty, 'both');
      expect(wrote(), <String>['POST /tasks/t1/complete', 'PATCH /tasks/t1']);
    });

    test('of two tasks in a row sends each once', () async {
      final App app = await open();
      final TaskChange first = tasks(app).finish('t1');
      final TaskChange second = tasks(app).finish('r1');
      await first.done;
      await second.done;
      await until(() => unsent(app).isEmpty, 'the queue to drain');
      expect(wrote(), <String>['POST /tasks/t1/complete', 'POST /tasks/r1/complete?on=2026-12-28']);
    });
  });

  group('finishing a repeating task', () {
    test('is taken back with what the server said it was before', () async {
      final App app = await open();
      final TaskChange change = tasks(app).finish('r1');
      final done = await change.done;
      expect((done.recurred, done.canUndo), (true, true));
      await until(() => due(app, 'r1') == '2026-12-29', 'the next date');

      await change.undo();
      await until(() => onServer('r1')!['dueDate'] == '2026-12-28', 'the undo');
      await until(() => due(app, 'r1') == '2026-12-28', 'its answer');
      expect(wrote(), <String>['POST /tasks/r1/complete?on=2026-12-28', 'POST /tasks/r1/complete/undo']);
    });

    test('can be taken back before the server has answered', () async {
      final App app = await open();
      final void Function() answer = server.hold('/tasks/r1/complete');
      final TaskChange change = tasks(app).finish('r1');
      await until(() => wrote().isNotEmpty, 'the request');
      await change.undo();
      expect(shown(app, 'r1')!.status, 'todo');
      answer();
      await until(() => unsent(app).isEmpty && onServer('r1')!['dueDate'] == '2026-12-28', 'both');
      expect(wrote(), <String>['POST /tasks/r1/complete?on=2026-12-28', 'POST /tasks/r1/complete/undo']);
    });

    test('rolls on once when the answer is lost and the app restarts', () async {
      final App first = await open();
      final void Function() answer = server.hold('/tasks/r1/complete');
      final TaskChange change = tasks(first).finish('r1');
      await until(() => wrote().isNotEmpty, 'the request');
      server.reachable = false;
      answer();
      await change.done;
      await first.close();
      server.reachable = true;

      final App app = await open();
      await reconnect(app);
      expect(onServer('r1')!['dueDate'], '2026-12-29');
    });

    test('and taking it back both survive a restart', () async {
      final App first = await open();
      final void Function() answer = server.hold('/tasks/r1/complete');
      final TaskChange change = tasks(first).finish('r1');
      await until(() => wrote().isNotEmpty, 'the request');
      server.reachable = false;
      answer();
      await change.done;
      await change.undo();
      await first.close();

      final App app = await open();
      expect(shown(app, 'r1')!.status, 'todo');
      await reconnect(app);
      expect(onServer('r1')!['dueDate'], '2026-12-28');
      expect(app.read(deadOpsProvider), isEmpty);
    });

    test('for the last time is taken back like any other', () async {
      server.put('tasks', <String, dynamic>{
        'id': 'r1',
        'recurrence': <String, dynamic>{'freq': 'daily', 'last': true},
      });
      final App app = await open();
      final void Function() answer = server.hold('/tasks/r1/complete');
      final TaskChange change = tasks(app).finish('r1');
      await until(() => wrote().isNotEmpty, 'the request');
      await change.undo();
      answer();
      await until(() => unsent(app).isEmpty && onServer('r1')!['status'] == 'todo', 'both');
      expect(wrote(), <String>['POST /tasks/r1/complete?on=2026-12-28', 'PATCH /tasks/r1']);
    });

    test('on an older server has no undo, and no error', () async {
      server.old = true;
      final App app = await open();
      final TaskChange change = tasks(app).finish('r1');
      expect((await change.done).canUndo, isFalse);
      await change.undo();
      expect(unsent(app), isEmpty);
      expect(app.read(deadOpsProvider), isEmpty);
      expect(wrote(), <String>['POST /tasks/r1/complete?on=2026-12-28']);
    });

    test('an older server answering after the undo was pressed says that it cannot', () async {
      server.old = true;
      final App app = await open();
      final void Function() answer = server.hold('/tasks/r1/complete');
      final TaskChange change = tasks(app).finish('r1');
      await until(() => wrote().isNotEmpty, 'the request');
      await change.undo();
      answer();
      await change.done;
      await until(() => unsent(app).isEmpty, 'the queue to drain');
      expect(app.read(deadOpsProvider).single.errorMessage,
          'Could not take back that this task was finished.');
      expect(wrote(), <String>['POST /tasks/r1/complete?on=2026-12-28']);
    });

    test('an undo whose answer is lost is not reported as refused', () async {
      final App app = await open();
      final TaskChange change = tasks(app).finish('r1');
      await change.done;
      final void Function() answer = server.hold('/tasks/r1/complete/undo');
      final Future<void> undone = change.undo();
      await until(() => wrote().length == 2, 'the request');
      server.reachable = false;
      answer();
      await undone;
      await reconnect(app);
      expect(app.read(deadOpsProvider), isEmpty);
      expect(onServer('r1')!['dueDate'], '2026-12-28');
    });
  });

  group('a change that the server refuses', () {
    for (final (String how, bool behind) in <(String, bool)>[
      ('sent at once', false),
      ('sent from the queue', true),
    ]) {
      test('takes its waiting undo with it, $how', () async {
        final App app = await open();
        server.rows('tasks').removeWhere((Row t) => t['id'] == 'r1'); // deleted on the web
        if (behind) await cutOff(app);
        final void Function() answer = server.hold('/tasks/r1/complete');
        final TaskChange change = tasks(app).finish('r1');
        final Future<Object?> done = change.done.then<Object?>((_) => null, onError: (Object e) => e);
        if (behind) {
          await done;
          server.reachable = true;
          app.read(queueFlusherProvider).flush(force: true).ignore();
        }
        await until(() => wrote().any((String a) => a.contains('/complete')), 'the request');
        await change.undo();
        answer();
        await done;
        await until(() => unsent(app).isEmpty, 'the queue to drain');
        expect(app.read(deadOpsProvider).map((QueuedOp o) => o.kind),
            behind ? <OpKind>[OpKind.completeTask] : isEmpty);
      });
    }
  });

  group('a repeating task that has gone on elsewhere', () {
    Row gone() => <String, dynamic>{'id': 'r1', 'dueDate': '2027-01-04'};

    test('is not finished again, and the server says why', () async {
      final App app = await open();
      server.put('tasks', gone()); // finished on the web
      final TaskChange change = tasks(app).finish('r1');
      await expectLater(
        change.done,
        throwsA(isA<ApiException>().having((ApiException e) => e.message, 'message',
            'This was finished already. It is on Mon, Jan 4 now.')),
      );
      await until(() => due(app, 'r1') == '2027-01-04', 'the pull');
      expect(unsent(app), isEmpty);
      expect(app.read(deadOpsProvider), isEmpty);
      await change.undo();
      expect(wrote(), <String>['POST /tasks/r1/complete?on=2026-12-28']);
    });

    test('is done, and nothing to report, when it was sent from the queue', () async {
      final App app = await open();
      await cutOff(app);
      final TaskChange change = tasks(app).finish('r1');
      await change.done;
      server.put('tasks', gone());
      await reconnect(app);
      expect(app.read(deadOpsProvider), isEmpty);
      expect(onServer('r1')!['dueDate'], '2027-01-04');
      await until(() => due(app, 'r1') == '2027-01-04', 'the pull');
      await change.undo();
      expect(wrote(), <String>['POST /tasks', 'POST /tasks/r1/complete?on=2026-12-28']);
    });

    test('takes an undo that was waiting with it', () async {
      final App app = await open();
      await cutOff(app);
      server.put('tasks', gone());
      final TaskChange change = tasks(app).finish('r1');
      await change.done;
      server.reachable = true;
      final void Function() answer = server.hold('/tasks/r1/complete');
      app.read(queueFlusherProvider).flush(force: true).ignore();
      await until(() => wrote().any((String a) => a.contains('/complete')), 'the request');
      await change.undo();
      answer();
      await until(() => unsent(app).isEmpty, 'the queue to drain');
      expect(app.read(deadOpsProvider), isEmpty);
      expect(wrote(), hasLength(2));
    });

    test('is told apart by the day it was shown on, also after a move', () async {
      final App app = await open();
      server.reachable = false;
      await tasks(app).move('r1', DateTime(2026, 12, 31)).done;
      await tasks(app).finish('r1').done;
      await reconnect(app);
      expect(app.read(deadOpsProvider), isEmpty);
      expect(wrote(), <String>['POST /tasks/move', 'POST /tasks/r1/complete?on=2026-12-31']);
    });

    test('an ordinary task names no day', () async {
      final App app = await open();
      await tasks(app).finish('t1').done;
      expect(wrote(), <String>['POST /tasks/t1/complete']);
    });
  });

  group('letting go', () {
    test('is taken back to what it was', () async {
      final App app = await open();
      final TaskChange change = tasks(app).letGo('t1');
      await change.done;
      expect(onServer('t1')!['status'], 'wont-do');
      await change.undo();
      await until(() => onServer('t1')!['status'] == 'in-progress', 'the undo');
    });
  });

  group('deleting', () {
    test('is taken back with its steps', () async {
      final App app = await open();
      final TaskChange change = tasks(app).remove('t1');
      expect((await change.done).canUndo, isTrue);
      expect(onServer('t1'), isNull);
      await until(() => shown(app, 't1') == null, 'it to go');
      expect(shown(app, 's1'), isNull);

      await change.undo();
      await until(() => unsent(app).isEmpty && onServer('s1') != null, 'the restore');
      await until(() => shown(app, 's1') != null && shown(app, 't1') != null, 'them to be back');
      expect(shown(app, 't1')!.tags.single.name, 'shop');
    });

    test('stays back when the server cannot be asked for it just then', () async {
      final App app = await open();
      final TaskChange change = tasks(app).remove('t1');
      await change.done;
      await until(() => shown(app, 't1') == null, 'it to go');
      server.cut.addAll(<String>['/sync', '/tasks']);
      await change.undo();
      await until(() => unsent(app).isEmpty, 'the restore');
      await until(() => shown(app, 't1') != null && shown(app, 's1') != null, 'them to be back');
    });

    test('is never sent when it is taken back before that', () async {
      final App app = await open();
      await cutOff(app);
      final TaskChange change = tasks(app).remove('t1');
      await change.done;
      expect(shown(app, 't1'), isNull);
      await change.undo();
      expect(shown(app, 't1'), isNotNull);
      expect(shown(app, 's1'), isNotNull);
      await reconnect(app);
      expect(wrote(), <String>['POST /tasks']);
    });

    test('can be taken back while it is on its way', () async {
      final App app = await open();
      final void Function() answer = server.hold('/tasks/t1');
      final TaskChange change = tasks(app).remove('t1');
      await until(() => wrote().isNotEmpty, 'the request');
      await change.undo();
      expect(shown(app, 't1'), isNotNull);
      expect(shown(app, 's1'), isNotNull);
      answer();
      await until(() => unsent(app).isEmpty && onServer('t1') != null, 'both');
      expect(wrote().last, startsWith('POST /trash/'));
    });

    test('once sent is taken back without a signal too, and after a restart', () async {
      final App first = await open();
      final TaskChange change = tasks(first).remove('t1');
      await change.done;
      await until(() => shown(first, 't1') == null, 'it to go');
      server.reachable = false;
      await change.undo();
      expect(shown(first, 't1')!.title, 'Buy milk');
      expect(shown(first, 's1')!.parentTaskId, 't1');
      await first.close();

      final App app = await open();
      expect(shown(app, 't1'), isNotNull);
      expect(shown(app, 's1'), isNotNull);
      await reconnect(app);
      expect(onServer('s1'), isNotNull);
      await until(() => shown(app, 't1') != null, 'it to stay');
    });

    test('a restore whose answer is lost is not reported as refused', () async {
      final App app = await open();
      final TaskChange change = tasks(app).remove('t1');
      await change.done;
      final void Function() answer = server.hold('/trash/trash1/restore');
      final Future<void> undone = change.undo();
      await until(() => wrote().length == 2, 'the request');
      server.reachable = false;
      answer();
      await undone;
      await reconnect(app);
      expect(app.read(deadOpsProvider), isEmpty);
      expect(onServer('t1'), isNotNull);
    });

    test('of a task that was gone already says that it cannot be had back', () async {
      final App app = await open();
      server.rows('tasks').removeWhere((Row t) => t['id'] == 't1'); // deleted on the web
      final void Function() answer = server.hold('/tasks/t1');
      final TaskChange change = tasks(app).remove('t1');
      await until(() => wrote().isNotEmpty, 'the request');
      await change.undo();
      answer();
      await until(() => unsent(app).isEmpty, 'the queue to drain');
      expect(app.read(deadOpsProvider).single.errorMessage,
          "The task was deleted, and this server can't bring it back.");
      expect(wrote(), <String>['DELETE /tasks/t1']);
    });

    test('a task that was never sent can be had back', () async {
      final App app = await open();
      await cutOff(app);
      await tasks(app).create(<String, dynamic>{'title': 'New one'});
      final String id = app.read(allTasksProvider).last.id;
      await tasks(app).create(<String, dynamic>{'title': 'Its step', 'parentTaskId': id});
      final TaskChange change = tasks(app).remove(id);
      expect((await change.done).canUndo, isTrue);
      expect(shown(app, id), isNull);

      await change.undo();
      expect(shown(app, id)!.title, 'New one');
      expect(app.read(allTasksProvider).where((Task t) => t.parentTaskId == id), hasLength(1));
      await reconnect(app);
      expect(wrote(), <String>['POST /tasks', 'POST /tasks', 'POST /tasks']);
    });

    test('on an older server has no undo, and no error', () async {
      server.old = true;
      final App app = await open();
      final TaskChange change = tasks(app).remove('t1');
      expect((await change.done).canUndo, isFalse);
      await change.undo();
      expect(unsent(app), isEmpty);
      expect(app.read(deadOpsProvider), isEmpty);
      expect(wrote(), <String>['DELETE /tasks/t1']);
    });
  });

  group('moving', () {
    test('an ordinary task changes its date, and back', () async {
      final App app = await open();
      final TaskChange change = tasks(app).move('t1', DateTime(2027, 1, 4));
      await change.done;
      expect(onServer('t1')!['dueDate'], '2027-01-04');
      await change.undo();
      await until(() => onServer('t1')!['dueDate'] == '2026-12-28', 'the undo');
      expect(wrote(), <String>['PATCH /tasks/t1', 'PATCH /tasks/t1']);
    });

    test('a task without a signal shows at once, and back', () async {
      final App app = await open();
      server.reachable = false;
      final TaskChange change = tasks(app).move('t1', null);
      await change.done;
      expect(due(app, 't1'), isNull);
      await change.undo();
      expect(due(app, 't1'), '2026-12-28');
      await reconnect(app);
      expect(onServer('t1')!['dueDate'], '2026-12-28');
    });

    test('one of a series moves only that one, and back', () async {
      final App app = await open();
      server.reachable = false;
      final TaskChange change = tasks(app).move('r1', DateTime(2026, 12, 31));
      await change.done;
      expect(due(app, 'r1'), '2026-12-31');
      await reconnect(app);
      expect(onServer('r1')!['dueDate'], '2026-12-31');
      await change.undo();
      await until(() => onServer('r1')!['dueDate'] == '2026-12-28', 'the undo');
      expect(wrote(), <String>['POST /tasks/move', 'POST /tasks/move']);
    });

    test('a series that was never sent stays where it was', () async {
      final App app = await open();
      await cutOff(app);
      final TaskChange change = tasks(app).move('r1', DateTime(2026, 12, 31));
      await change.done;
      await change.undo();
      expect(due(app, 'r1'), '2026-12-28');
      await reconnect(app);
      expect(wrote(), <String>['POST /tasks']);
    });

    test('a series made without a signal is moved under its real id', () async {
      final App app = await open();
      server.reachable = false;
      await tasks(app).create(<String, dynamic>{'title': 'Stretch', 'recurrence': 'daily'});
      final String id = app.read(allTasksProvider).last.id;
      await tasks(app).move(id, DateTime(2026, 12, 31)).done;
      await reconnect(app);
      expect(app.read(deadOpsProvider), isEmpty);
      expect(server.rows('tasks').singleWhere((Row t) => t['title'] == 'Stretch')['dueDate'],
          '2026-12-31');
    });

    test('a late task that is counted as put off does not get a later edit refused', () async {
      server.put('tasks', <String, dynamic>{'id': 't1', 'postponed': 2});
      final App app = await open();
      server.reachable = false;
      final DateTime basedOn = shown(app, 't1')!.updatedAt!;
      await tasks(app).move('t1', DateTime(2026, 12, 31)).done;
      await tasks(app).update('t1', <String, dynamic>{'title': 'Renamed'}, basedOn: basedOn);
      await reconnect(app);
      expect(onServer('t1')!['postponed'], 3);
      expect(app.read(deadOpsProvider), isEmpty);
      expect(onServer('t1')!['title'], 'Renamed');
    });

    for (final (String id, String what) in <(String, String)>[('t1', 'task'), ('r1', 'series')]) {
      test('does not get a later edit of the $what refused', () async {
        final App app = await open();
        server.reachable = false;
        final DateTime basedOn = shown(app, id)!.updatedAt!;
        await tasks(app).move(id, DateTime(2026, 12, 31)).done;
        await tasks(app).update(id, <String, dynamic>{'title': 'Renamed'}, basedOn: basedOn);
        await reconnect(app);
        expect(app.read(deadOpsProvider), isEmpty);
        expect(onServer(id)!['title'], 'Renamed');
      });
    }
  });

  // Nothing was on the wire, so there is nothing of it to take back on the server.
  group('a change for which no connection could be made', () {
    for (final (String id, String what) in <(String, String)>[('t1', 'delete'), ('r1', 'series')]) {
      test('is only taken off the queue when it is undone ($what)', () async {
        server.old = true; // no trash, nothing to take a finished one back with
        final App app = await open();
        await server.down();
        final TaskChange change =
            what == 'delete' ? tasks(app).remove(id) : tasks(app).finish(id);
        await change.done;
        expect(unsent(app).single.attempts, 0);

        await change.undo();
        expect(unsent(app), isEmpty);
        expect(shown(app, id), isNotNull);
        expect(due(app, id), '2026-12-28');

        await server.up();
        await app.read(queueFlusherProvider).flush(force: true);
        expect(wrote(), isEmpty);
        expect(onServer(id)!['dueDate'], '2026-12-28');
      });
    }

    test('but one that the server may have heard is followed by what takes it back', () async {
      final App app = await open();
      server.reachable = false; // takes the request, and hangs up
      final TaskChange change = tasks(app).remove('t1');
      await change.done;
      expect(unsent(app).single.attempts, 1);
      await change.undo();
      expect(unsent(app).map((QueuedOp o) => o.kind),
          <OpKind>[OpKind.deleteTask, OpKind.restoreTask]);
    });
  });

  group('what cannot be taken back after all', () {
    for (final (String id, String what, String why) in <(String, String, String)>[
      ('t1', 'delete', "The task was deleted, and this server can't bring it back."),
      ('r1', 'series', 'Could not take back that this task was finished.'),
    ]) {
      test('is said, not dropped ($what)', () async {
        server.old = true;
        final App app = await open();
        server.reachable = false;
        final TaskChange change =
            what == 'delete' ? tasks(app).remove(id) : tasks(app).finish(id);
        await change.done;
        await change.undo();

        await reconnect(app);
        final QueuedOp dead = app.read(deadOpsProvider).single;
        expect(dead.kind, what == 'delete' ? OpKind.restoreTask : OpKind.reopenTask);
        expect(dead.errorMessage, why);
      });
    }
  });

  // The server counts each of these as a change of the task, and the phone cannot
  // know the version that comes of it.
  group('an edit made while this device is still to change the task', () {
    Future<void> edit(App app, String id, DateTime? basedOn) => tasks(app)
        .update(id, <String, dynamic>{'title': 'Renamed'}, basedOn: basedOn);

    Future<void> taken(App app, String id) async {
      await reconnect(app);
      expect(app.read(deadOpsProvider), isEmpty);
      expect(onServer(id)!['title'], 'Renamed');
    }

    for (final String id in <String>['t1', 's1']) {
      test('is not refused after a delete and Undo ($id)', () async {
        final App app = await open();
        final DateTime basedOn = shown(app, id)!.updatedAt!;
        server.reachable = false;
        final TaskChange change = tasks(app).remove('t1');
        await change.done;
        await change.undo();
        await edit(app, id, basedOn);
        await taken(app, id);
      });
    }

    test('is not refused after finishing a series and Undo', () async {
      final App app = await open();
      final DateTime basedOn = shown(app, 'r1')!.updatedAt!;
      server.reachable = false;
      final TaskChange change = tasks(app).finish('r1');
      await change.done;
      await change.undo();
      await edit(app, 'r1', basedOn);
      await taken(app, 'r1');
    });

    test('is not refused after finishing a series', () async {
      final App app = await open();
      final DateTime basedOn = shown(app, 'r1')!.updatedAt!;
      server.reachable = false;
      await tasks(app).finish('r1').done;
      await edit(app, 'r1', basedOn);
      await taken(app, 'r1');
    });

    for (final String kind in <String>['list', 'goal']) {
      test('is not refused after its $kind is deleted', () async {
        server
          ..counts = true
          ..put('${kind}s', <String, dynamic>{'id': 'x1', 'name': 'Work', 'title': 'Work'})
          ..put('tasks', <String, dynamic>{'id': 't1', '${kind}Id': 'x1'});
        final App app = await open();
        if (kind == 'list') {
          await until(() => app.read(listsControllerProvider).hasValue, 'the lists');
        }
        final DateTime basedOn = shown(app, 't1')!.updatedAt!;
        server.reachable = false;
        if (kind == 'list') {
          await app.read(listsControllerProvider.notifier).delete('x1');
        } else {
          await app.read(goalsControllerProvider.notifier).delete('x1');
        }
        await edit(app, 't1', basedOn);
        await taken(app, 't1');
      });
    }

    test('goes together with a tick that was made on it, when it is refused', () async {
      final App app = await open();
      server.reachable = false;
      await tasks(app).update('r1', <String, dynamic>{'dueDate': '2027-01-03'},
          basedOn: shown(app, 'r1')!.updatedAt);
      await tasks(app).finish('r1').done;
      server.put('tasks', <String, dynamic>{'id': 'r1', 'title': 'Changed on the web'});
      await reconnect(app);
      // Not dropped as "finished elsewhere": nobody has finished it.
      final List<QueuedOp> dead = app.read(deadOpsProvider);
      expect(dead.map((QueuedOp o) => o.kind), <OpKind>[OpKind.updateTask, OpKind.completeTask]);
      expect(dead.last.errorMessage, 'Not finished, because a change made before it was not saved.');
    });

    test('is still refused when somebody else changed a task that nothing waits for', () async {
      final App app = await open();
      final DateTime basedOn = shown(app, 't1')!.updatedAt!;
      server.reachable = false;
      await tasks(app).finish('r1').done;
      await edit(app, 't1', basedOn);
      server.put('tasks', <String, dynamic>{'id': 't1', 'title': 'Changed on the web'});
      await reconnect(app);
      expect(app.read(deadOpsProvider).single.errorStatus, 409);
    });
  });

  group('taking a move back', () {
    String? start(App app, String id) =>
        shown(app, id)?.startDate?.toIso8601String().substring(0, 10);

    for (final (String id, String? due) in <(String, String?)>[
      ('t1', '2026-12-28'),
      ('r1', '2026-12-28'),
      ('t1', null),
    ]) {
      test('gives $id its "Not before" back (due $due)', () async {
        server.put('tasks',
            <String, dynamic>{'id': id, 'startDate': '2026-12-27', 'dueDate': due});
        final App app = await open();
        final TaskChange change = tasks(app).move(id, DateTime(2026, 12, 20));
        await change.done;
        await change.undo();
        await until(() => onServer(id)!['dueDate'] == (due ?? ''), 'the undo');
        expect(onServer(id)!['startDate'], '2026-12-27');
        expect(start(app, id), '2026-12-27');
      });
    }

    test('leaves an edit made before the move acceptable', () async {
      server.put('tasks', <String, dynamic>{'id': 't1', 'startDate': '2026-12-27'});
      final App app = await open();
      final DateTime basedOn = shown(app, 't1')!.updatedAt!;
      final TaskChange change = tasks(app).move('t1', DateTime(2026, 12, 20));
      await change.done;
      await change.undo();
      await until(() => onServer('t1')!['dueDate'] == '2026-12-28' && unsent(app).isEmpty,
          'the undo');
      await tasks(app).update('t1', <String, dynamic>{'title': 'Renamed'}, basedOn: basedOn);
      await until(() => unsent(app).isEmpty, 'the edit to go out');
      expect(app.read(deadOpsProvider), isEmpty);
      expect(onServer('t1')!['title'], 'Renamed');
    });
  });
}
