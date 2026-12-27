import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/data/task_repository.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

/// What the task list holds when writes land around the request that loads it.
///
/// Every one of these ends with the user looking at something untrue: tasks
/// missing, or a finished task unticked — and ticking a repeating task a second
/// time skips one of its dates.

/// A task as the server sends it. [version] is the minute it was last changed.
Map<String, dynamic> _row(String id, String title, {int version = 0}) => <String, dynamic>{
      'id': id,
      'title': title,
      'updatedAt': '2026-12-27T09:${'$version'.padLeft(2, '0')}:00.000Z',
    };

/// Answers a list request when the test says so.
class _SlowRepository implements TaskRepository {
  final List<Completer<List<Task>>> _open = <Completer<List<Task>>>[];
  int asked = 0;

  @override
  Future<List<Task>> list() {
    asked++;
    _open.add(Completer<List<Task>>());
    return _open.last.future;
  }

  Future<void> answer(List<Map<String, dynamic>> rows) async {
    for (final Completer<List<Task>> request in _open) {
      request.complete(rows.map(Task.fromJson).toList());
    }
    _open.clear();
    await pumpEventQueue();
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// A queue whose every write reaches the server at once.
class _OnlineQueue implements QueueFlusher {
  @override
  Future<({SubmitOutcome outcome, Map<String, dynamic>? response})> submit(QueuedOp op) async =>
      (outcome: SubmitOutcome.sent, response: null);

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late _SlowRepository server;
  late ProviderContainer container;
  late TasksController tasks;

  setUp(() {
    server = _SlowRepository();
    container = ProviderContainer(overrides: <Override>[
      taskRepositoryProvider.overrideWithValue(server),
      queueFlusherProvider.overrideWithValue(_OnlineQueue()),
    ]);
    addTearDown(container.dispose);
    tasks = container.read(tasksControllerProvider.notifier);
  });

  List<String>? titles() => container
      .read(tasksControllerProvider)
      .valueOrNull
      ?.map((Task t) => t.title)
      .toList();

  group('before the first list has arrived', () {
    test('a confirmed write waits for it, and wins over an older copy', () async {
      tasks.upsertFromServer(_row('t2', 'Call the bank', version: 5));
      expect(titles(), isNull, reason: 'one task is not the list');

      // What the disk serves when the signal drops: saved before the write.
      await server.answer(<Map<String, dynamic>>[_row('t1', 'Buy milk'), _row('t2', 'Bank')]);

      expect(titles(), <String>['Buy milk', 'Call the bank']);
      expect(server.asked, 1);
    });

    test('a delta waits for it too, deletions included', () async {
      tasks.applyServerDelta(
        <Map<String, dynamic>>[_row('t2', 'Call the bank', version: 5)],
        <String>{'t3'},
        full: false,
      );
      await server.answer(<Map<String, dynamic>>[
        _row('t1', 'Buy milk'),
        _row('t2', 'Bank'),
        _row('t3', 'Deleted elsewhere'),
      ]);

      expect(titles(), <String>['Buy milk', 'Call the bank']);
      expect(server.asked, 1);
    });

    test('what waited does not undo a later version already in the list', () async {
      tasks.upsertFromServer(_row('t2', 'Call the bank', version: 5));
      await server.answer(<Map<String, dynamic>>[_row('t2', 'Call the bank today', version: 6)]);

      expect(titles(), <String>['Call the bank today']);
    });

    test('what waited is used once, not on every refresh after it', () async {
      tasks.upsertFromServer(_row('t2', 'Call the bank', version: 5));
      await server.answer(<Map<String, dynamic>>[_row('t1', 'Buy milk')]);
      expect(titles(), <String>['Buy milk', 'Call the bank']);

      unawaited(tasks.refresh()); // by now it has been deleted on another device
      await server.answer(<Map<String, dynamic>>[_row('t1', 'Buy milk')]);

      expect(titles(), <String>['Buy milk']);
    });

    test('what waited is forgotten once everything has been sent', () async {
      tasks.upsertFromServer(_row('t9', 'Deleted a moment later', version: 5));
      tasks.applyServerDelta(
        <Map<String, dynamic>>[_row('t1', 'Buy milk')],
        <String>{},
        full: true,
      );
      unawaited(tasks.refresh());
      await server.answer(<Map<String, dynamic>>[_row('t1', 'Buy milk')]);

      expect(titles(), <String>['Buy milk']);
    });
  });

  test('a delete confirmed while the list is being retried does not empty it', () async {
    unawaited(tasks.load()); // the Retry button
    await tasks.delete('t1');
    // Read before the delete reached the server.
    await server.answer(<Map<String, dynamic>>[_row('t1', 'Buy milk'), _row('t2', 'Call the bank')]);

    expect(titles(), <String>['Call the bank']);
  });

  test('an answer that arrives late does not undo a newer one', () async {
    await server.answer(<Map<String, dynamic>>[_row('t2', 'Call the bank', version: 6)]);
    tasks.applyServerDelta(
      <Map<String, dynamic>>[_row('t2', 'Bank', version: 5)],
      <String>{},
      full: false,
    );

    expect(titles(), <String>['Call the bank']);
  });
}
