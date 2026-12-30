import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/offline/habit_overlay.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/models/habit.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/habits_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/fake_server.dart';

/// A day that was not ticked off can be filled in later, and the last six weeks
/// show which those are.

void main() {
  late FakeServer server;
  late Directory disk;
  late DateTime now;

  Row habit({Row? recent = const <String, dynamic>{'2026-12-26': 1}}) => <String, dynamic>{
        'id': 'h1',
        'name': 'Read',
        if (recent != null) 'recent': recent,
        'stats': <String, dynamic>{
          'day': '2026-12-28',
          'todayDone': false,
          'todayAmount': 0,
          'currentStreak': 5,
        },
      };

  setUp(() async {
    now = DateTime(2026, 12, 28, 9);
    disk = await emptyDisk();
    server = await FakeServer.start();
    server.put('habits', habit());
  });

  Future<App> open() async {
    final App app = await App.open(server, disk, clock: () => now);
    await until(() => app.read(habitsControllerProvider).hasValue, 'the habits');
    return app;
  }

  Habit read(App app) => app.read(allHabitsProvider).single;
  Future<SubmitOutcome> tick(App app, DateTime? day, {num delta = 1, num? total, String? id}) => app
      .read(habitsControllerProvider.notifier)
      .checkIn(id ?? read(app).id, delta: delta, total: total, day: day);
  List<Object?> unsent(App app) =>
      app.read(pendingOpsProvider).map((QueuedOp o) => '${o.body!['date']} ${o.body!['delta']}').toList();

  test('the history is what the server sends, by day', () async {
    expect(read(await open()).recent, <String, double>{'2026-12-26': 1});
  });

  test('a server that sends none has no history, not an empty one', () async {
    server.rows('habits').clear();
    server.put('habits', habit(recent: null));
    final App app = await open();
    expect(read(app).recent, isNull);
    server.reachable = false;
    await tick(app, DateTime(2026, 12, 27));
    expect(read(app).recent, isNull);
  });

  test('a day filled in without a signal shows at once, and today is not touched', () async {
    final App app = await open();
    server.reachable = false;
    expect(await tick(app, DateTime(2026, 12, 27)), SubmitOutcome.deferred);

    expect(read(app).recent, <String, double>{'2026-12-26': 1, '2026-12-27': 1});
    expect(read(app).stats.todayDone, isFalse);
    expect(read(app).stats.todayAmount, 0);
    expect(read(app).stats.currentStreak, 5);
    expect(unsent(app), <String>['2026-12-27 1']);
  });

  test('today is in both the tick and the history', () async {
    final App app = await open();
    server.reachable = false;
    await tick(app, DateTime(2026, 12, 28));
    expect(read(app).recent!['2026-12-28'], 1);
    expect(read(app).stats.todayDone, isTrue);
  });

  test('a day that is taken back is gone from the history', () async {
    final App app = await open();
    server.reachable = false;
    await tick(app, DateTime(2026, 12, 26), delta: -1);
    expect(read(app).recent, isEmpty);
  });

  test('taps on different days stay apart, taps on one day are one', () async {
    final App app = await open();
    server.reachable = false;
    await tick(app, DateTime(2026, 12, 24));
    await tick(app, DateTime(2026, 12, 25));
    await tick(app, DateTime(2026, 12, 25));
    await tick(app, DateTime(2026, 12, 24));
    expect(unsent(app), <String>['2026-12-24 1', '2026-12-25 2', '2026-12-24 1']);
    expect(read(app).recent!['2026-12-24'], 2);
    expect(read(app).recent!['2026-12-25'], 2);
  });

  test('a total that was typed without a signal is what the day comes to', () async {
    final App app = await open();
    server.reachable = false;
    await tick(app, DateTime(2026, 12, 24)); // the first in line may be under way
    await tick(app, DateTime(2026, 12, 26), delta: 249.5, total: 250.5);
    expect(read(app).recent!['2026-12-26'], 250.5);
    await tick(app, DateTime(2026, 12, 26));
    expect(read(app).recent!['2026-12-26'], 251.5);
    // One request, which also says what to add, for a server that knows of no total.
    expect(app.read(pendingOpsProvider).last.body,
        <String, dynamic>{'delta': 250.5, 'date': '2026-12-26', 'amount': 251.5});

    // Meanwhile somebody counts 100 of it on the web.
    server.put('habits', habit(recent: <String, dynamic>{'2026-12-26': 101}));
    server.reachable = true;
    await app.read(queueFlusherProvider).flush(force: true);
    await until(() => app.read(pendingOpsProvider).isEmpty, 'it to be sent');
    expect((server.row('habits', 'h1')!['recent'] as Map)['2026-12-26'], 251.5);
    await until(() => read(app).recent!['2026-12-26'] == 251.5, 'the answer');
  });

  test('what is missing for a total goes out as on paper', () async {
    final App app = await open();
    server.reachable = false;
    await tick(app, DateTime(2026, 12, 26), delta: 0.3 - 0.1, total: 0.3); // 0.19999999999999998
    expect(app.read(pendingOpsProvider).single.body,
        <String, dynamic>{'delta': 0.2, 'date': '2026-12-26', 'amount': 0.3});
  });

  test('it is still there after a restart, and is sent for that day', () async {
    final App first = await open();
    server.reachable = false;
    await tick(first, DateTime(2026, 12, 27));
    await first.close();
    now = DateTime(2026, 12, 29, 9);

    final App app = await open();
    expect(read(app).recent!['2026-12-27'], 1);
    expect(unsent(app), <String>['2026-12-27 1']);

    server.reachable = true;
    await app.read(queueFlusherProvider).flush(force: true);
    await until(() => app.read(pendingOpsProvider).isEmpty, 'it to be sent');
    expect((server.row('habits', 'h1')!['recent'] as Map)['2026-12-27'], 1);
    await until(() => read(app).recent!['2026-12-27'] == 1, 'the answer');
  });

  test('the answer brings the history and the streak', () async {
    final App app = await open();
    server.cut.addAll(<String>['/sync', '/habits']);
    expect(await tick(app, DateTime(2026, 12, 27)), SubmitOutcome.sent);
    await until(() => read(app).stats.currentStreak == 6, 'the streak');
    expect(read(app).recent!['2026-12-27'], 1);
  });

  test('with no day named it is the day of the tap', () async {
    final App app = await open();
    server.reachable = false;
    await tick(app, null);
    expect(unsent(app), <String>['2026-12-28 1']);
  });

  test('a habit made without a signal can have a day filled in', () async {
    server.rows('habits').clear();
    final App app = await open();
    server.reachable = false;
    await app.read(habitsControllerProvider.notifier).create(<String, dynamic>{'name': 'Walk'});
    expect(read(app).recent, isEmpty);
    await tick(app, DateTime(2026, 12, 27));
    expect(read(app).recent, <String, double>{'2026-12-27': 1});
  });

  test('a refused day is not shown as done', () {
    final List<Habit> out = applyHabitQueue(
      <Habit>[Habit.fromJson(habit())],
      <QueuedOp>[
        const QueuedOp(
          id: 'o1',
          seq: 1,
          kind: OpKind.checkInHabit,
          target: 'h1',
          body: <String, dynamic>{'delta': 1, 'date': '2026-12-27'},
          summary: 's',
          createdAtMs: 0,
          reason: DeadReason.rejected,
        ),
      ],
      const <String, String>{},
    );
    expect(out.single.recent, <String, double>{'2026-12-26': 1});
  });
}
