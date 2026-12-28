import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/date_format.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/core/offline/task_overlay.dart';
import 'package:focusflow_mobile/core/today.dart';
import 'package:focusflow_mobile/features/tasks/task_actions.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/fake_server.dart';

/// The cases of the web's `today.test.ts`.

final DateTime _day = DateTime(2026, 12, 28); // a Monday

int _made = 0;
Task task(String title, [Map<String, dynamic> given = const <String, dynamic>{}]) =>
    Task.fromJson(<String, dynamic>{
      'id': title,
      'title': title,
      'status': 'todo',
      'priority': 'none',
      'order': _made += 10,
      'dueDate': '2026-12-28',
      ...given,
    });

List<String> titles(List<Task> tasks) => <String>[for (final Task t in tasks) t.title];

void main() {
  test('all that is late, moved without a signal and taken back, is where it was', () async {
    final FakeServer server = await FakeServer.start();
    for (final (String id, String due) in <(String, String)>[('a', '2026-12-20'), ('b', '2026-12-27')]) {
      server.put('tasks', <String, dynamic>{'id': id, 'title': id, 'dueDate': due, 'status': 'todo'});
    }
    final App app = await App.open(server, await emptyDisk());
    app.watch(allTasksProvider);
    await until(() => app.read(allTasksProvider).length == 2, 'the tasks');
    DayPlan plan() => planFor(_day, app.read(allTasksProvider));

    server.reachable = false;
    final TasksController tasks = app.read(tasksControllerProvider.notifier);
    final TaskChange all =
        asOne(<TaskChange>[for (final Task t in plan().overdue) tasks.move(t.id, _day)]);
    expect((await all.done).outcome, SubmitOutcome.deferred);
    expect((plan().overdue.length, plan().today.length), (0, 2));

    await all.undo();
    expect((plan().overdue.length, plan().today.length), (2, 0));

    server.reachable = true;
    app.read(queueFlusherProvider).kick();
    await until(() => app.read(pendingOpsProvider).isEmpty, 'the queue to be sent');
    expect(server.row('tasks', 'a')!['dueDate'], '2026-12-20');
    expect(server.row('tasks', 'b')!['dueDate'], '2026-12-27');
  });

  test('has what is overdue, what is due and what was done that day', () {
    final DayPlan plan = planFor(_day, <Task>[
      task('due'),
      task('begun', <String, dynamic>{'status': 'in-progress'}),
      task('late', <String, dynamic>{'dueDate': '2026-12-27'}),
      task('later', <String, dynamic>{'dueDate': '2026-12-29'}),
      task('some day', <String, dynamic>{'dueDate': null}),
      task('given up', <String, dynamic>{'status': 'wont-do'}),
      task('a step', <String, dynamic>{'parentTaskId': 'due'}),
      task('done', <String, dynamic>{'status': 'completed', 'completedAt': '2026-12-28T09:12:00'}),
      task('done without a date', <String, dynamic>{
        'status': 'completed',
        'dueDate': null,
        'completedAt': '2026-12-28T23:59:59',
      }),
      task('done yesterday',
          <String, dynamic>{'status': 'completed', 'completedAt': '2026-12-27T23:59:59'}),
      task('done long ago', <String, dynamic>{'status': 'completed'}),
    ]);
    expect(titles(plan.overdue), <String>['late']);
    expect(titles(plan.today), <String>['due', 'begun']);
    expect(titles(plan.done), <String>['done without a date', 'done']); // the last one first
  });

  test('puts the most urgent first, and the oldest of what is late', () {
    final DayPlan plan = planFor(_day, <Task>[
      task('low', <String, dynamic>{'priority': 'low'}),
      task('one', <String, dynamic>{'order': 30}),
      task('two', <String, dynamic>{'order': 20}),
      task('high', <String, dynamic>{'priority': 'high'}),
      task('late', <String, dynamic>{'dueDate': '2026-12-26'}),
      task('late and high', <String, dynamic>{'dueDate': '2026-12-26', 'priority': 'high'}),
      task('very late', <String, dynamic>{'dueDate': '2026-11-01'}),
    ]);
    expect(titles(plan.today), <String>['high', 'low', 'two', 'one']);
    expect(titles(plan.overdue), <String>['very late', 'late and high', 'late']);
  });

  test('what has no place yet goes last, and ties stay as they came', () {
    final DayPlan plan = planFor(_day, <Task>[
      // More than sort() keeps in place by itself.
      for (int i = 0; i < 40; i++) task('n$i', <String, dynamic>{'order': null}),
      task('placed', <String, dynamic>{'order': 5}),
    ]);
    expect(titles(plan.today), <String>['placed', for (int i = 0; i < 40; i++) 'n$i']);
  });

  test('adds up what is planned, of what is still to be done', () {
    final DayPlan plan = planFor(_day, <Task>[
      task('a', <String, dynamic>{'timeEstimateMin': 90}),
      task('b'),
      task('late', <String, dynamic>{'timeEstimateMin': 45, 'dueDate': '2026-12-27'}),
      task('done', <String, dynamic>{
        'timeEstimateMin': 60,
        'status': 'completed',
        'completedAt': '2026-12-28T09:00:00',
      }),
    ]);
    expect(plan.minutes, 135);
    expect(Dates.minutes(0), '0m');
  });

  test('a priority changed on the phone counts before the server has heard of it', () {
    final List<Task> server = <Task>[
      task('first', <String, dynamic>{'priority': 'medium', 'priorityRank': 2}),
      task('second', <String, dynamic>{'priority': 'low', 'priorityRank': 1}),
    ];
    final List<Task> shown = applyQueue(server, <QueuedOp>[
      QueuedOp(
        id: 'op',
        seq: 1,
        kind: OpKind.updateTask,
        target: 'second',
        body: const <String, dynamic>{'priority': 'high'},
        summary: '',
        createdAtMs: 0,
      ),
    ], const <String, String>{});
    expect(titles(planFor(_day, shown).today), <String>['second', 'first']);
  });

  test('what was finished without a signal is done today', () {
    final List<Task> shown = applyQueue(<Task>[task('a')], <QueuedOp>[
      QueuedOp(
        id: 'op',
        seq: 1,
        kind: OpKind.updateTask,
        target: 'a',
        body: const <String, dynamic>{'status': 'completed'},
        summary: '',
        createdAtMs: DateTime(2026, 12, 28, 10).millisecondsSinceEpoch,
      ),
    ], const <String, String>{});
    expect(titles(planFor(_day, shown).done), <String>['a']);
  });
}
