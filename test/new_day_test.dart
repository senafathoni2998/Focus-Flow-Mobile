import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/models/habit.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/habits_provider.dart';
import 'package:focusflow_mobile/providers/server_pull.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/fake_server.dart';

/// An app that is still there the next morning, which is most of them.

void main() {
  late FakeServer server;
  late Directory disk;
  late DateTime now;

  /// A habit as the server works it out on [day].
  Row habit(String? day, {required bool done, int streak = 5}) => <String, dynamic>{
        'id': 'h1',
        'name': 'Read',
        'stats': <String, dynamic>{
          if (day != null) 'day': day,
          'todayDone': done,
          'todayAmount': done ? 1 : 0,
          'currentStreak': streak,
        },
      };

  setUp(() async {
    now = DateTime(2026, 12, 27, 22);
    disk = await emptyDisk();
    server = await FakeServer.start();
    server
      ..put('tasks', <String, dynamic>{'id': 't1', 'title': 'Buy milk', 'dueDate': '2026-12-27'})
      ..put('tasks', <String, dynamic>{'id': 't2', 'title': 'Call the bank', 'dueDate': '2026-12-28'})
      ..put('habits', habit('2026-12-27', done: true));
  });

  Future<App> open() async {
    final App app = await App.open(server, disk, clock: () => now);
    await until(
      () => app.read(tasksControllerProvider).hasValue && app.read(habitsControllerProvider).hasValue,
      'the lists',
    );
    return app;
  }

  /// The next morning, with the app back in front.
  void nextMorning(App app) {
    now = DateTime(2026, 12, 28, 7);
    app.invalidate(todayProvider);
  }

  HabitStats read(App app) => app.read(allHabitsProvider).single.stats;
  int asked(String request) => server.asked.where((String r) => r == request).length;

  test('every request says how far ahead of UTC it is here', () async {
    await open();
    expect(server.offsets, <String>{'${DateTime.now().timeZoneOffset.inMinutes}'});
  });

  test('what was for tomorrow is for today', () async {
    final App app = await open();
    app.read(taskFilterProvider.notifier).state = const TaskFilter(horizon: 'today');
    List<String> titles() => app.read(visibleTasksProvider).map((Task t) => t.title).toList();
    expect(titles(), <String>['Buy milk']);
    expect(app.read(horizonCountsProvider)['tomorrow'], 1);

    nextMorning(app);
    expect(titles(), <String>['Buy milk', 'Call the bank']);
    expect(app.read(horizonCountsProvider)['tomorrow'], 0);
  });

  test('it is a new day at midnight, also with the app in front', () async {
    now = DateTime(2026, 12, 27, 23, 59, 59, 900);
    final App app = await open();
    expect(app.read(todayProvider), DateTime(2026, 12, 27));
    now = DateTime(2026, 12, 28);
    await until(() => app.read(todayProvider) == now, 'midnight');
  });

  group("yesterday's tick", () {
    test('is not today\'s, signal or not', () async {
      final App app = await open();
      expect(read(app).todayDone, isTrue);

      server.reachable = false;
      nextMorning(app);
      expect(read(app).todayDone, isFalse);
      expect(read(app).todayAmount, 0);
      expect(read(app).currentStreak, 5);
      expect(await app.read(habitsControllerProvider.notifier).checkIn('h1'), SubmitOutcome.deferred);
      expect(read(app).todayDone, isTrue);
      expect(read(app).todayAmount, 1);
    });

    test('makes way for the figures that come back with today\'s', () async {
      final App app = await open();
      nextMorning(app);
      server.cut.addAll(<String>['/sync', '/habits']); // nothing else may bring them

      expect(await app.read(habitsControllerProvider.notifier).checkIn('h1'), SubmitOutcome.sent);
      expect(read(app).day, '2026-12-28');
      expect(read(app).todayDone, isTrue);
      expect(read(app).currentStreak, 6);
    });

    test('nor is it when the habit was renamed since', () async {
      final App app = await open();
      await app
          .read(habitsControllerProvider.notifier)
          .update('h1', <String, dynamic>{'name': 'Read a chapter'});
      expect(app.read(allHabitsProvider).single.name, 'Read a chapter');
      expect(read(app).todayDone, isTrue);

      nextMorning(app);
      expect(read(app).todayDone, isFalse);
    });

    test('nor is it after a restart without a signal', () async {
      await (await open()).close();
      server.reachable = false;
      now = DateTime(2026, 12, 28, 7);

      expect(read(await open()).todayDone, isFalse);
    });
  });

  group('the streak', () {
    test('is asked for again, for it goes on or ends without the habit changing', () async {
      final App app = await open();
      await app.read(serverPullProvider).pull();
      expect(asked('GET /habits'), 1);

      server.rows('habits').single['stats'] = habit('2026-12-28', done: false, streak: 0)['stats'];
      nextMorning(app);
      await app.read(serverPullProvider).pull();
      await until(() => read(app).currentStreak == 0, 'the streak');
      await app.read(serverPullProvider).pull();
      expect(asked('GET /habits'), 2);
    });

    test('is left alone when the server does not say what day it is for', () async {
      server.rows('habits').single['stats'] = habit(null, done: true)['stats'];
      final App app = await open();
      nextMorning(app);
      await app.read(serverPullProvider).pull();
      expect(asked('GET /habits'), 1);
      expect(read(app).todayDone, isTrue);
    });
  });

  test('what is still to be sent for yesterday stays there', () async {
    server.rows('habits').single['stats'] = habit('2026-12-27', done: false)['stats'];
    final App app = await open();
    server.reachable = false;
    await app.read(habitsControllerProvider.notifier).checkIn('h1');
    expect(read(app).todayDone, isTrue);
    expect(app.read(pendingOpsProvider).single.body!['date'], '2026-12-27');

    nextMorning(app);
    expect(read(app).todayDone, isFalse);
    await app.read(habitsControllerProvider.notifier).checkIn('h1');
    expect(
      app.read(pendingOpsProvider).map((op) => op.body!['date']),
      <String>['2026-12-27', '2026-12-28'],
    );
  });
}
