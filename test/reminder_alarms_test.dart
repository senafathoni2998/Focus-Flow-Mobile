import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show NotificationResponse, NotificationResponseType;
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/alarm_log.dart';
import 'package:focusflow_mobile/core/date_format.dart';
import 'package:focusflow_mobile/core/news.dart';
import 'package:focusflow_mobile/core/notifications.dart';
import 'package:focusflow_mobile/core/offline/write_queue_store.dart';
import 'package:focusflow_mobile/core/reminders.dart';
import 'package:focusflow_mobile/core/response_cache.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/reminder_alarms.dart';
import 'package:focusflow_mobile/providers/reminder_poller.dart';
import 'package:focusflow_mobile/providers/server_pull.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/closed_app.dart';
import 'support/fake_server.dart';

/// Reminders come with the app closed as well: Android rings for them, once each, and for
/// nothing that is finished, moved or gone.

/// Android, as far as alarms go.
class _Phone {
  bool onTime = true, quiet = false;

  /// What somebody says to the question whether the app may show anything.
  Completer<bool>? answer;

  final Map<int, Map<Object?, Object?>> alarms = <int, Map<Object?, Object?>>{};

  /// How often one was set.
  int set = 0;

  /// What it does not take.
  String? refuses;

  /// What was taken back.
  final List<String> cancelled = <String>[];

  /// By Android itself, and by the app.
  final List<String> rung = <String>[], shown = <String>[];

  Future<Object?> take(MethodCall c) async {
    final Object? said = c.arguments;
    switch (c.method) {
      case 'requestNotificationsPermission':
        if (answer == null) return null;
        quiet = !await answer!.future;
        return !quiet;
      case 'initialize':
        return true;
      case 'areNotificationsEnabled':
        return !quiet;
      case 'canScheduleExactNotifications':
        return onTime;
      case 'pendingNotificationRequests':
        return <Map<String, Object?>>[
          for (final Map<Object?, Object?> a in alarms.values)
            <String, Object?>{for (final String k in <String>['id', 'title', 'body', 'payload']) k: a[k]},
        ];
      case 'zonedSchedule':
        final Map<Object?, Object?> alarm = said! as Map<Object?, Object?>;
        if (alarm['body'] == refuses) throw PlatformException(code: 'no');
        set++;
        alarms[alarm['id']! as int] = alarm;
      case 'cancel':
        final Map<Object?, Object?>? gone = alarms.remove((said! as Map<Object?, Object?>)['id']);
        if (gone != null) cancelled.add('${gone['body']}');
      case 'cancelAll':
        alarms.clear();
      case 'show':
        shown.add('${(said! as Map<Object?, Object?>)['body']}');
    }
    return null;
  }

  static DateTime _timeOf(Map<Object?, Object?> alarm) => DateTime.parse('${alarm['scheduledDateTime']}Z');

  void ringUntil(DateTime now) => alarms.removeWhere((_, Map<Object?, Object?> a) {
        if (_timeOf(a).isAfter(now)) return false;
        if (!quiet) rung.add('${a['body']}');
        return true;
      });

  /// "In 10 minutes" is pressed on what [alarm] shows.
  static Future<void> putOff(Map<Object?, Object?> alarm) async {
    await onNotificationAction(NotificationResponse(
      notificationResponseType: NotificationResponseType.selectedNotificationAction,
      id: alarm['id']! as int,
      actionId: 'snooze',
      payload: '${alarm['payload']}',
    ));
    await NotificationService.instance.idle;
  }

  /// What was put off, and is to ring again.
  List<String> get putOffs => <String>[
        for (final Map<Object?, Object?> a in alarms.values)
          if (jsonDecode('${a['payload']}') case {'of': final int of, 'at': final int at} when at > of)
            '${a['body']}',
      ];

  /// "Call mum in 2h", soonest first.
  List<String> inHours(DateTime from) => <String>[
        for (final Map<Object?, Object?> a in alarms.values.toList()
          ..sort((Map<Object?, Object?> a, Map<Object?, Object?> b) => _timeOf(a).compareTo(_timeOf(b))))
          '${a['body']} in ${(_timeOf(a).difference(from).inSeconds / 3600).round()}h',
      ];
}

void main() {
  late FakeServer server;
  late Directory disk;
  late App app;
  late _Phone phone;
  late DateTime start, now;

  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // the binding answers every request with 400

  String at(int hours) => start.add(Duration(hours: hours)).toUtc().toIso8601String();
  void task(String title, List<int> hours, {String status = 'todo', Row more = const <String, dynamic>{}}) =>
      server.put('tasks', <String, dynamic>{
        ...more,
        'id': title.replaceAll(' ', '-'),
        'title': title,
        'status': status,
        'reminders': <Row>[
          for (final int h in hours) <String, dynamic>{'id': 'r-$title-$h', 'triggerAt': at(h)},
        ],
      });
  /// Somebody else changes a task, or deletes them all.
  void onTheWeb(String title, Row changes) =>
      server.put('tasks', <String, dynamic>{'id': title.replaceAll(' ', '-'), ...changes});
  void deleteAll() {
    for (final Row t in <Row>[...server.rows('tasks')]) {
      server.remove('tasks', '${t['id']}');
    }
  }
  void due(String title, int hours) => server.put('reminders', <String, dynamic>{
        'id': 'r-$title-$hours',
        'triggerAt': at(hours),
        'task': <String, dynamic>{'id': title.replaceAll(' ', '-'), 'title': title},
      });

  /// Not [back]: Android has just started it, and nobody has left it and come back yet.
  Future<void> open({bool back = true}) async {
    NotificationService.restart();
    app = await App.open(server, disk, clock: () => now, watching: reminderAlarmsProvider);
    await until(() => app.read(tasksControllerProvider).hasValue, 'the tasks');
    // Only that asks what has changed. The start asks for the list.
    if (back) await app.read(serverPullProvider).pull();
  }

  Future<void> expectAlarms(List<String> what) async {
    await until(() => '${phone.inHours(start)}' == '$what', '$what, not ${phone.inHours(start)}');
    await NotificationService.instance.idle;
    expect(phone.inHours(start), what);
  }

  /// The check in the background, with the app closed.
  Future<void> check({DateTime? asked}) async {
    await checkClosed(server, disk, clock: () => asked ?? now);
    await NotificationService.instance.idle;
  }

  /// The minutes of the poller take 10 milliseconds here.
  int minutes = 0;
  Future<void> aFewMinutes() async {
    runZoned(() => app.watch(reminderPollerProvider),
        zoneSpecification: ZoneSpecification(
            createPeriodicTimer: (_, ZoneDelegate parent, Zone zone, __, void Function(Timer) tick) =>
                parent.createPeriodicTimer(zone, const Duration(milliseconds: 10), (Timer t) {
                  minutes++;
                  tick(t);
                })));
    int questions() => server.asked.where((String a) => a == 'GET /reminders/due').length;
    final (int then, int asked) = (minutes + 12, questions());
    // The third is only asked when all is done about the second.
    await until(
        () => minutes > then && (!server.reachable || server.elsewhere || questions() > asked + 2),
        'some minutes');
  }

  setUp(() async {
    phone = _Phone();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        (MethodCall c) => phone.take(c));
    start = now = DateTime.now();
    disk = await emptyDisk();
    NotificationService.instance
      ..log = AlarmLog(directory: disk)
      ..clock = () => now;
    addTearDown(() async {
      await NotificationService.instance.idle; // or it writes into a folder that is being deleted
      NotificationService.instance.clock = DateTime.now;
    });
    server = await FakeServer.start();
  });

  test('Android rings for the reminders of open tasks that are to come, and for no others', () async {
    task('Call mum', <int>[30, 2, -1]);
    task('Step of something', <int>[5]);
    task('Finished', <int>[3], status: 'completed');
    task('Given up', <int>[3], status: 'wont-do');
    await open();
    await expectAlarms(<String>['Call mum in 2h', 'Step of something in 5h', 'Call mum in 30h']);
    expect((phone.alarms.values.first['platformSpecifics']! as Map<Object?, Object?>)['scheduleMode'],
        'exactAllowWhileIdle');
  });

  test('what changes on the web changes here, as soon as the app hears of it', () async {
    task('Moved', <int>[2]);
    task('Renamed', <int>[3]);
    task('Deleted', <int>[4]);
    task('Same', <int>[5]);
    await open();
    await expectAlarms(<String>['Moved in 2h', 'Renamed in 3h', 'Deleted in 4h', 'Same in 5h']);
    phone.set = 0;

    onTheWeb('Moved', <String, dynamic>{
      'reminders': <Row>[
        <String, dynamic>{'id': 'r-Moved-2', 'triggerAt': at(9)},
      ],
    });
    onTheWeb('Renamed', <String, dynamic>{'title': 'New name'});
    server.remove('tasks', 'Deleted');
    await app.read(tasksControllerProvider.notifier).refresh();
    await expectAlarms(<String>['New name in 3h', 'Same in 5h', 'Moved in 9h']);
    expect(phone.set, 2, reason: 'one that stays as it is, is left alone');
  });

  test('without a signal: a finished task keeps quiet, and new ones ring, two at one time as well', () async {
    task('Finished here', <int>[2]);
    await open();
    await expectAlarms(<String>['Finished here in 2h']);
    server.reachable = false;
    final TasksController tasks = app.read(tasksControllerProvider.notifier);
    await tasks.complete('Finished-here');
    for (final String title in <String>['One', 'Two']) {
      await tasks.create(<String, dynamic>{'title': title, 'reminders': <String>[at(6)]});
    }
    await until(() => phone.alarms.length == 2, 'both');
    expect(phone.inHours(start).toSet(), <String>{'One in 6h', 'Two in 6h'});
  });

  test('what rang with the app closed is not shown again, and the other devices are told', () async {
    task('Call mum', <int>[2]);
    await open();
    await expectAlarms(<String>['Call mum in 2h']);
    await app.close();

    now = start.add(const Duration(hours: 3));
    phone.ringUntil(now);
    expect(phone.rung, <String>['Call mum']);
    due('Call mum', 2);
    await open();
    await aFewMinutes();
    expect(phone.shown, isEmpty);
    expect(server.rows('reminders'), isEmpty);
  });

  test('what Android holds up is left to it for a moment, and then shown by the app', () async {
    task('Call mum', <int>[2]);
    await open();
    await expectAlarms(<String>['Call mum in 2h']);
    due('Call mum', 2);

    now = start.add(const Duration(hours: 2, seconds: 30));
    task('Another', <int>[5]);
    await app.read(tasksControllerProvider.notifier).refresh();
    await until(() => phone.alarms.length == 2, 'both: it is still to ring');
    await aFewMinutes();
    expect(phone.shown, isEmpty);
    expect(server.rows('reminders'), hasLength(1), reason: 'nobody has heard it yet');

    now = start.add(const Duration(hours: 2, minutes: 2));
    await until(() => phone.shown.isNotEmpty, 'the reminder');
    expect(phone.shown, <String>['Call mum']);
    expect(server.rows('reminders'), isEmpty);
    expect(phone.inHours(start), <String>['Another in 5h'], reason: 'or it would ring once more');
  });

  test('what was put off comes when it was asked for, unless its task is finished by then', () async {
    task('Call mum', <int>[2]);
    await open();
    await expectAlarms(<String>['Call mum in 2h']);
    now = start.add(const Duration(hours: 2));
    final Map<Object?, Object?> shown = phone.alarms.values.single;
    phone.ringUntil(now);
    await _Phone.putOff(shown);
    expect(phone.alarms, hasLength(1));

    due('Call mum', 2);
    now = start.add(const Duration(hours: 2, minutes: 5));
    await aFewMinutes();
    expect(phone.shown, isEmpty, reason: 'it was heard');
    expect(phone.alarms, hasLength(1), reason: 'and is to come again');
    expect(server.rows('reminders'), isEmpty);

    await app.read(tasksControllerProvider.notifier).refresh();
    await NotificationService.instance.idle;
    expect(phone.alarms, hasLength(1));
    await app.read(tasksControllerProvider.notifier).complete('Call-mum');
    await until(() => phone.alarms.isEmpty, 'it to be taken back');
  });

  test('all are handed over again when the app starts, for Android may have dropped them', () async {
    task('Call mum', <int>[2]);
    task('Pay rent', <int>[4]);
    await open();
    await expectAlarms(<String>['Call mum in 2h', 'Pay rent in 4h']);
    await app.close();
    phone.set = 0;
    await open();
    await until(() => phone.set == 2, 'both again');
  });

  test('without leave to ring on the second they are set all the same', () async {
    phone.onTime = false;
    task('Call mum', <int>[2]);
    await open();
    await expectAlarms(<String>['Call mum in 2h']);
    expect((phone.alarms.values.single['platformSpecifics']! as Map<Object?, Object?>)['scheduleMode'],
        'inexactAllowWhileIdle');
  });

  test('nothing rings for whoever signed out, and nothing is written down about it', () async {
    task('Call mum', <int>[2]);
    await open();
    await expectAlarms(<String>['Call mum in 2h']);
    expect((await NotificationService.instance.log.read()).set, isNotEmpty);
    await app.read(authControllerProvider.notifier).logout();
    await expectAlarms(<String>[]);
    final (:DateTime? asOf, :List<SetAlarm> set) = await NotificationService.instance.log.read();
    expect(asOf, isNull);
    expect(set, isEmpty);
  });

  test('they stay when something else says no, at the address of the server', () async {
    task('Call mum', <int>[2]);
    await open();
    await expectAlarms(<String>['Call mum in 2h']);
    await app.close();
    server
      ..expired.add('u1')
      ..elsewhere = true;
    await open(back: false); // which waits until somebody is signed in
    await aFewMinutes();
    await expectAlarms(<String>['Call mum in 2h']);
    expect(phone.cancelled, isEmpty);
  });

  test('nor for whoever was signed out from the web, but for what was put off', () async {
    task('Call mum', <int>[2]);
    task('Pay rent', <int>[4]);
    await open();
    await expectAlarms(<String>['Call mum in 2h', 'Pay rent in 4h']);
    now = start.add(const Duration(hours: 2));
    final Map<Object?, Object?> shown = phone.alarms.values.first;
    phone.ringUntil(now);
    await _Phone.putOff(shown);
    server
      ..expired.add('u1')
      ..refreshes = false;
    await app.read(tasksControllerProvider.notifier).refresh();
    await expectAlarms(<String>['Call mum in 2h']);
    expect(phone.putOffs, <String>['Call mum']);
  });

  // Most of what follows lost a reminder, or rang for nothing, in a first version. Found by
  // somebody who went through what can happen, and not by the tests above.
  group('who heard from the server last', () {
    setUp(() async {
      task('Finished on the web', <int>[2]);
      task('Still there', <int>[4]);
      await open();
      await expectAlarms(<String>['Finished on the web in 2h', 'Still there in 4h']);
      await app.close();
      now = start.add(const Duration(minutes: 30));
      onTheWeb('Finished on the web', <String, dynamic>{'status': 'completed'});
      task('Set on the web', <int>[3]);
      await check();
      await expectAlarms(<String>['Set on the web in 3h', 'Still there in 4h']);
      now = start.add(const Duration(hours: 1));
    });

    test('decides: an app that opens without a signal takes what the check has heard', () async {
      onTheWeb('Still there', <String, dynamic>{'title': 'Renamed on the web'});
      await check();
      server.reachable = false;
      await open();
      await aFewMinutes();
      await expectAlarms(<String>['Set on the web in 3h', 'Renamed on the web in 4h']);
      expect(<String>[for (final Task t in app.read(allTasksProvider)) if (!t.isTerminal) t.title],
          unorderedEquals(<String>['Set on the web', 'Renamed on the web']));

      final TasksController tasks = app.read(tasksControllerProvider.notifier);
      await tasks.create(<String, dynamic>{'title': 'Made here', 'reminders': <String>[at(5)]});
      await tasks.update('Set-on-the-web', <String, dynamic>{'title': 'Renamed here'});
      await tasks.delete('Still-there');
      await expectAlarms(<String>['Renamed here in 3h', 'Made here in 5h']);
    });

    test('so does one that Android kept in memory', () async {
      server.reachable = false;
      await open();
      await expectAlarms(<String>['Set on the web in 3h', 'Still there in 4h']);
      server.reachable = true;
      now = start.add(const Duration(minutes: 90));
      server.remove('tasks', 'Still-there');
      task('Newer still', <int>[5]);
      await check();
      await expectAlarms(<String>['Set on the web in 3h', 'Newer still in 5h']);
      server.reachable = false;
      await app.read(tasksControllerProvider.notifier).complete('Set-on-the-web');
      await expectAlarms(<String>['Newer still in 5h']);
    });

    test('also when an answer to the app was overtaken by one that never came', () async {
      server.reachable = false;
      await open();
      await expectAlarms(<String>['Set on the web in 3h', 'Still there in 4h']);
      server.reachable = true;
      now = start.add(const Duration(minutes: 90));
      task('Newer still', <int>[5]);
      await check();
      const List<String> all = <String>['Set on the web in 3h', 'Still there in 4h', 'Newer still in 5h'];
      await expectAlarms(all);

      now = start.add(const Duration(minutes: 100));
      final TasksController tasks = app.read(tasksControllerProvider.notifier);
      final int before = server.asked.length;
      final void Function() answer = server.hold('/tasks');
      final Future<void> first = tasks.refresh();
      await until(() => server.asked.length > before, 'the first question');
      server.cut.add('/tasks');
      await tasks.refresh(); // so the first does not count any more
      server.cut.remove('/tasks');
      answer();
      await first;
      server.reachable = false;
      await tasks.create(<String, dynamic>{'title': 'Made here', 'reminders': <String>[at(6)]});
      await expectAlarms(<String>[...all, 'Made here in 6h']);
    });

    for (final bool back in <bool>[false, true]) {
      test('not when the app itself has heard more since${back ? ', twice' : ''}', () async {
        server.remove('tasks', 'Set-on-the-web'); // which the check had heard of
        await open(back: back);
        await aFewMinutes();
        await expectAlarms(<String>['Still there in 4h']);
        await app.close();
        server.reachable = false;
        now = start.add(const Duration(minutes: 70));
        await open(back: false); // and what it heard is still on disk
        await aFewMinutes();
        await expectAlarms(<String>['Still there in 4h']);
        expect(app.read(allTasksProvider).where((Task t) => t.title == 'Set on the web'), isEmpty);
      });
    }

    test('also what a check has heard that was cut off before it set anything', () async {
      now = start.add(const Duration(minutes: 90));
      final ResponseCache kept = ResponseCache(directory: Directory('${disk.path}/response_cache'))
        ..setScope('u1');
      final Row news = (await kept.read(News.key))! as Row;
      await kept.write(News.key, <String, dynamic>{...news, 'asOf': now.millisecondsSinceEpoch});
      server.reachable = false;
      now = start.add(const Duration(minutes: 91));
      await open(back: false);
      await aFewMinutes();
      await expectAlarms(<String>['Set on the web in 3h', 'Still there in 4h']);
    });

    test('and when that cannot be read, the app goes by what it has', () async {
      for (final File f in Directory('${disk.path}/response_cache').listSync().whereType<File>()) {
        if (f.path.contains('news')) f.writeAsStringSync('{"asOf"');
      }
      server.reachable = false;
      await open();
      await app
          .read(tasksControllerProvider.notifier)
          .create(<String, dynamic>{'title': 'Made here', 'reminders': <String>[at(5)]});
      await expectAlarms(<String>['Finished on the web in 2h', 'Still there in 4h', 'Made here in 5h']);
    });

    for (final bool back in <bool>[false, true]) {
      test('and the app decides again once it has heard from the server${back ? ' twice' : ''}', () async {
        deleteAll();
        task('Set on the web', <int>[3]);
        task('Newer still', <int>[4]);
        await open(back: back);
        await expectAlarms(<String>['Set on the web in 3h', 'Newer still in 4h']);
      });
    }

    test('an answer to the check that was slow does not undo what the app heard since', () async {
      deleteAll();
      task('Heard by the app', <int>[4]);
      await open();
      await expectAlarms(<String>['Heard by the app in 4h']);
      deleteAll();
      task('Long gone', <int>[5]);
      await check(asked: start.add(const Duration(minutes: 59)));
      await expectAlarms(<String>['Heard by the app in 4h']);
    });

    test('a clock that was turned back does not make the old news the newest for ever', () async {
      deleteAll();
      task('Call mum', <int>[2]);
      now = start.add(const Duration(minutes: 1));
      await open();
      await expectAlarms(<String>['Call mum in 2h']);
    });
  });

  test('no change is lost while the app finds out that there is no news', () async {
    task('Call mum', <int>[2]);
    await open();
    await expectAlarms(<String>['Call mum in 2h']);
    now = start.add(const Duration(minutes: 30));
    await check(); // nothing has changed
    server.reachable = false;
    final TasksController tasks = app.read(tasksControllerProvider.notifier);
    final void Function() found = app.holdNews();
    await tasks.create(<String, dynamic>{'title': 'One', 'reminders': <String>[at(5)]});
    await tasks.create(<String, dynamic>{'title': 'Two', 'reminders': <String>[at(6)]});
    await expectAlarms(<String>['Call mum in 2h', 'One in 5h', 'Two in 6h']);
    found(); // for the first of the two, which knows nothing of the other
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await expectAlarms(<String>['Call mum in 2h', 'One in 5h', 'Two in 6h']);
    expect(phone.cancelled, isEmpty);
  });

  // Opened without a signal the app has nobody to ask, and does all that by itself.
  group('without a signal from the start:', () {
    Future<void> openWithout() async {
      await open();
      await app.close();
      server.reachable = false;
      now = start.add(const Duration(minutes: 30));
      await open(back: false);
    }

    test('what is taken back rings as before', () async {
      final DateTime day = Dates.startOfDay(start);
      final Row daily = <String, dynamic>{
        'dueDate': Dates.ymd(day),
        'recurrence': <String, dynamic>{'freq': 'daily', 'interval': 1},
      };
      task('Finished', <int>[2]);
      task('Deleted', <int>[3]);
      task('Pill', <int>[4], more: daily);
      task('Moved', <int>[5], more: <String, dynamic>{'dueDate': Dates.ymd(day)});
      task('Edited', <int>[6]);
      const List<String> before = <String>[
        'Finished in 2h', 'Deleted in 3h', 'Pill in 4h', 'Moved in 5h', 'Edited in 6h', //
      ];
      await openWithout();
      await expectAlarms(before);

      final TasksController tasks = app.read(tasksControllerProvider.notifier);
      final List<TaskChange> changes = <TaskChange>[
        tasks.finish('Finished'),
        tasks.remove('Deleted'),
        tasks.finish('Pill'),
        tasks.move('Moved', DateTime(day.year, day.month, day.day + 2)),
      ];
      for (final TaskChange c in changes) {
        await c.done;
      }
      await tasks.update('Edited', <String, dynamic>{'reminders': <String>[at(20)]});
      await expectAlarms(<String>['Edited in 20h', 'Pill in 28h', 'Moved in 53h']);
      for (final TaskChange c in changes) {
        await c.undo();
      }
      await tasks.update('Edited', <String, dynamic>{'reminders': <String>[at(6)]});
      await expectAlarms(before);
    });

    test('also after the app was closed in between', () async {
      task('Finished', <int>[2]);
      await openWithout();
      await app.read(tasksControllerProvider.notifier).complete('Finished');
      await expectAlarms(<String>[]);
      await app.close();
      await open(back: false);
      await app
          .read(tasksControllerProvider.notifier)
          .update('Finished', <String, dynamic>{'status': 'todo'});
      await expectAlarms(<String>['Finished in 2h']);
    });

    test('a task that was made here and is gone again does not ring', () async {
      await openWithout();
      final TasksController tasks = app.read(tasksControllerProvider.notifier);
      await tasks.create(<String, dynamic>{'title': 'Made here', 'reminders': <String>[at(5)]});
      await expectAlarms(<String>['Made here in 5h']);
      await tasks.delete(app.read(allTasksProvider).single.id);
      await expectAlarms(<String>[]);
    });

    test('nor one that got through, and was finished after that', () async {
      await openWithout();
      final TasksController tasks = app.read(tasksControllerProvider.notifier);
      await tasks.create(<String, dynamic>{'title': 'Made here', 'reminders': <String>[at(5)]});
      await expectAlarms(<String>['Made here in 5h']);
      server
        ..cut.add('/sync') // so that nothing else is heard
        ..reachable = true;
      app.read(queueFlusherProvider).networkIsBack();
      await until(() => app.read(pendingOpsProvider).isEmpty, 'it to be sent');
      server.reachable = false;
      await tasks.complete(app.read(allTasksProvider).single.id);
      await expectAlarms(<String>[]);
    });
  });

  test('an app that Android kept in memory decides again once it has asked what changed', () async {
    task('Finished on the web', <int>[2]);
    await open();
    await expectAlarms(<String>['Finished on the web in 2h']);
    now = start.add(const Duration(minutes: 30));
    task('Finished on the web', <int>[2], status: 'completed');
    task('Set on the web', <int>[3]);
    await check();
    await expectAlarms(<String>['Set on the web in 3h']);

    now = start.add(const Duration(hours: 1));
    server.remove('tasks', 'Set-on-the-web'); // which the check had heard of
    task('Newer still', <int>[4]);
    await app.read(serverPullProvider).pull();
    await expectAlarms(<String>['Newer still in 4h']);
  });

  group('the check goes by what was changed on this phone, as the app does:', () {
    /// All that was changed is on disk, and the app is closed. Half an hour later.
    Future<void> closeAndCheck() async {
      await app.close();
      server
        ..reachable = true
        ..cut.clear();
      now = start.add(const Duration(minutes: 30));
      await check();
    }

    test('what waits to be sent', () async {
      task('Finished here', <int>[2]);
      task('Finished on the web', <int>[3]);
      task('Deleted on the web', <int>[5]);
      await open();
      await expectAlarms(
          <String>['Finished here in 2h', 'Finished on the web in 3h', 'Deleted on the web in 5h']);
      server.reachable = false;
      final TasksController tasks = app.read(tasksControllerProvider.notifier);
      await tasks.complete('Finished-here');
      await tasks.create(<String, dynamic>{'title': 'Made here', 'reminders': <String>[at(6)]});
      await expectAlarms(
          <String>['Finished on the web in 3h', 'Deleted on the web in 5h', 'Made here in 6h']);

      server.remove('tasks', 'Deleted-on-the-web');
      onTheWeb('Finished on the web', <String, dynamic>{'status': 'completed'});
      task('Set on the web', <int>[4]);
      await closeAndCheck();
      await expectAlarms(<String>['Set on the web in 4h', 'Made here in 6h']);
    });

    test('under the name that the server gave it', () async {
      await open();
      server.reachable = false;
      final TasksController tasks = app.read(tasksControllerProvider.notifier);
      for (final String title in <String>['Finished', 'Put later']) {
        await tasks.create(<String, dynamic>{'title': title, 'reminders': <String>[at(5)]});
      }
      final List<String> ids = <String>[for (final Task t in app.read(allTasksProvider)) t.id];
      await tasks.complete(ids.first);
      await tasks.update(ids.last, <String, dynamic>{'reminders': <String>[at(9)]});
      await expectAlarms(<String>['Put later in 9h']);

      server
        ..cut.add('/tasks/new1/complete') // the two tasks get through, and nothing after that
        ..reachable = true;
      app.read(queueFlusherProvider).networkIsBack();
      await until(() => app.written.last.idMap.length == 2, 'both to have a name');
      await closeAndCheck();
      await expectAlarms(<String>['Put later in 9h']);
    });

    test('the steps of a task that was deleted', () async {
      task('Task', <int>[3]);
      task('Step', <int>[4], more: <String, dynamic>{'parentTaskId': 'Task'});
      await open();
      await expectAlarms(<String>['Task in 3h', 'Step in 4h']);
      server.reachable = false;
      await app.read(tasksControllerProvider.notifier).remove('Task').done;
      await expectAlarms(<String>[]);
      await closeAndCheck();
      await expectAlarms(<String>[]);
    });

    test('and of one that is to come back', () async {
      task('Task', <int>[3]);
      task('Step', <int>[4], more: <String, dynamic>{'parentTaskId': 'Task'});
      await open();
      await expectAlarms(<String>['Task in 3h', 'Step in 4h']);
      final TaskChange deleted = app.read(tasksControllerProvider.notifier).remove('Task');
      await deleted.done;
      await expectAlarms(<String>[]);
      server.reachable = false;
      await deleted.undo();
      await expectAlarms(<String>['Task in 3h', 'Step in 4h']);
      await closeAndCheck(); // on the server both are still deleted
      await expectAlarms(<String>['Task in 3h', 'Step in 4h']);
    });

    test('and changes no file of it but the news, which is for the app', () async {
      task('Call mum', <int>[2]);
      await open();
      await expectAlarms(<String>['Call mum in 2h']);
      server.reachable = false;
      await app.read(tasksControllerProvider.notifier).create(<String, dynamic>{'title': 'Made here'});
      await app.close();
      Map<String, String> files() => <String, String>{
            for (final File f in disk.listSync(recursive: true).whereType<File>())
              if (!f.path.endsWith('/alarms.json')) f.path.split('/').last: f.readAsStringSync(),
          };
      final Map<String, String> before = files();
      server.reachable = true;
      task('Set on the web', <int>[3]);
      now = start.add(const Duration(minutes: 30));
      await check();
      await expectAlarms(<String>['Call mum in 2h', 'Set on the web in 3h']);
      final Map<String, String> after = files();
      expect(after.keys.toSet().difference(before.keys.toSet()), <String>{'u1__news.json'});
      expect(<String, String>{...after}..remove('u1__news.json'), before);
    });

    test('a reminder that the server refused, and the one that it goes by itself', () async {
      task('Plan', <int>[2]);
      await open();
      await expectAlarms(<String>['Plan in 2h']);
      server.reachable = false;
      await app.read(tasksControllerProvider.notifier).update(
          'Plan', <String, dynamic>{'reminders': <String>[at(30)]},
          basedOn: app.read(allTasksProvider).single.updatedAt);
      await expectAlarms(<String>['Plan in 30h']);
      task('Plan', <int>[3]); // changed on the web in the meantime
      server.reachable = true;
      app.read(queueFlusherProvider).networkIsBack();
      await until(() => app.written.last.dead.isNotEmpty, 'it to be refused');
      await app.read(serverPullProvider).pull();
      await expectAlarms(<String>['Plan in 3h', 'Plan in 30h']);
      await closeAndCheck();
      await expectAlarms(<String>['Plan in 3h', 'Plan in 30h']);
    });

    test('what the server refused, which keeps nothing else away', () async {
      task('Plan', <int>[2]);
      await open();
      await expectAlarms(<String>['Plan in 2h']);
      server.reachable = false;
      final Task shown = app.read(allTasksProvider).single;
      await app
          .read(tasksControllerProvider.notifier)
          .update('Plan', <String, dynamic>{'title': 'My plan'}, basedOn: shown.updatedAt);
      task('Plan', <int>[8]); // changed on the web in the meantime
      server.reachable = true;
      app.read(queueFlusherProvider).networkIsBack();
      await until(() => app.written.last.dead.isNotEmpty, 'it to be refused');
      await closeAndCheck();
      await expectAlarms(<String>['My plan in 8h']);
      onTheWeb('Plan', <String, dynamic>{'status': 'completed'});
      await check();
      await expectAlarms(<String>[]);
    });

    test('what the server has done already, without this phone having heard so', () async {
      task('Take the pill', <int>[2], more: <String, dynamic>{
        'dueDate': Dates.ymd(start),
        'recurrence': <String, dynamic>{'freq': 'daily', 'interval': 1},
      });
      await open();
      await expectAlarms(<String>['Take the pill in 2h']);
      final TasksController tasks = app.read(tasksControllerProvider.notifier);
      final void Function() finished = server.hold('/tasks/Take-the-pill/complete');
      unawaited(tasks.finish('Take-the-pill').done);
      await until(() => server.row('tasks', 'Take-the-pill')!['dueDate'] != Dates.ymd(start), 'that');
      server.reachable = false;
      finished();
      await expectAlarms(<String>['Take the pill in 26h']);
      await closeAndCheck();
      await expectAlarms(<String>['Take the pill in 26h']);
    });

    // The names that the phone makes up begin with "local", and either can come first.
    for (final String name in <String>['cm1', 'new1']) {
      test('and a task that it has under two names rings once ($name)', () async {
        await open();
        final void Function() made = server.hold('/tasks');
        unawaited(app
            .read(tasksControllerProvider.notifier)
            .create(<String, dynamic>{'title': 'Made here', 'reminders': <String>[at(5)]}));
        await until(() => server.rows('tasks').isNotEmpty, 'the task');
        server.reachable = false;
        server.row('tasks', 'new1')!['id'] = name;
        onTheWeb(name, <String, dynamic>{
          'reminders': <Row>[
            <String, dynamic>{'id': 'r1', 'triggerAt': at(5)},
          ],
        });
        made();
        await expectAlarms(<String>['Made here in 5h']);
        await closeAndCheck();
        await expectAlarms(<String>['Made here in 5h']);
        server.reachable = false;
        await open(back: false);
        await until(() => app.read(allTasksProvider).length == 2, 'both');
        await expectAlarms(<String>['Made here in 5h']);
        now = start.add(const Duration(hours: 5, minutes: 1));
        phone.ringUntil(now);
        due(name, 5);
        server.row('reminders', 'r-$name-5')!['task'] = <String, dynamic>{'id': name, 'title': 'Made here'};
        server
          ..cut.add('/tasks') // it is still not sent
          ..reachable = true;
        await aFewMinutes();
        expect(<String>[...phone.rung, ...phone.shown], <String>['Made here']);
      });
    }

    test('but not while the app is sending', () async {
      task('Call mum', <int>[2]);
      await open();
      await expectAlarms(<String>['Call mum in 2h']);
      await app.close();
      task('Set on the web', <int>[3]);
      now = start.add(const Duration(minutes: 30));
      server.asked.clear();
      final void Function() answer = server.hold('/sync');
      final Future<void> checking = check();
      await until(() => server.asked.isNotEmpty, 'the question');
      expect(server.asked.single, startsWith('GET /sync?since='), reason: 'and not all of it');
      await (WriteQueueStore(directory: Directory('${disk.path}/write_queue'))..setScope('u1'))
          .save(const QueueDoc(seq: 7));
      answer();
      await checking;
      expect(phone.inHours(start), <String>['Call mum in 2h']);
      await check();
      await expectAlarms(<String>['Call mum in 2h', 'Set on the web in 3h']);
    });
  });

  test('a task that is moved to another day without a signal takes its reminder along', () async {
    final DateTime day = DateTime(start.year, start.month, start.day);
    task('Moved', <int>[2], more: <String, dynamic>{'dueDate': Dates.ymd(day)});
    task('One of a series', <int>[3], more: <String, dynamic>{
      'dueDate': Dates.ymd(day),
      'recurrence': <String, dynamic>{'freq': 'weekly', 'interval': 1},
    });
    await open();
    await expectAlarms(<String>['Moved in 2h', 'One of a series in 3h']);
    server.reachable = false;
    final TasksController tasks = app.read(tasksControllerProvider.notifier);
    final DateTime other = DateTime(day.year, day.month, day.day + 2);
    await tasks.move('Moved', other).done;
    final TaskChange series = tasks.move('One-of-a-series', other);
    await series.done;
    await expectAlarms(<String>['Moved in 50h', 'One of a series in 51h']);
    await series.undo();
    await expectAlarms(<String>['One of a series in 3h', 'Moved in 50h']);
  });

  test('a repeating task that is finished without a signal rings the next time', () async {
    task('Take the pill', <int>[2], more: <String, dynamic>{
      'dueDate': Dates.ymd(start),
      'recurrence': <String, dynamic>{'freq': 'daily', 'interval': 1},
    });
    task('The last time', <int>[3], more: <String, dynamic>{
      'dueDate': Dates.ymd(start),
      'recurrence': <String, dynamic>{'freq': 'daily', 'interval': 1, 'count': 3, 'completedCount': 2},
    });
    await open();
    await expectAlarms(<String>['Take the pill in 2h', 'The last time in 3h']);
    server.reachable = false;
    final TasksController tasks = app.read(tasksControllerProvider.notifier);
    final TaskChange pill = tasks.finish('Take-the-pill');
    await pill.done;
    await tasks.finish('The-last-time').done;
    await expectAlarms(<String>['Take the pill in 26h']);
    await pill.undo();
    await expectAlarms(<String>['Take the pill in 2h']);
  });

  test('that next time stays the same, whenever the app looks again', () async {
    Row every(int days, String from) => <String, dynamic>{
          'dueDate': Dates.ymd(start),
          'recurrence': <String, dynamic>{'freq': 'daily', 'interval': days, 'anchorMode': from},
        };
    task('Take the pill', <int>[2], more: every(1, 'due'));
    task('Water the plants', <int>[3], more: every(3, 'completion'));
    await open();
    await expectAlarms(<String>['Take the pill in 2h', 'Water the plants in 3h']);
    server.reachable = false;
    final TasksController tasks = app.read(tasksControllerProvider.notifier);
    await tasks.finish('Take-the-pill').done;
    await tasks.finish('Water-the-plants').done;
    // Until four at night it is the day before, as it is for the server.
    final DateTime done = Dates.startOfDay(DateTime.now().subtract(const Duration(hours: 4)));
    final int on = Dates.daysBetween(Dates.startOfDay(start), done) + 3;
    final List<String> next = <String>['Take the pill in 26h', 'Water the plants in ${3 + 24 * on}h'];
    await expectAlarms(next);

    now = start.add(const Duration(hours: 24));
    app.invalidate(todayProvider); // as at midnight
    await aFewMinutes();
    await expectAlarms(next);
    await app.close();
    await open(); // two hours before the pill
    await aFewMinutes();
    await expectAlarms(next);
  });

  test('one that was put off on the web goes by its first time from then on, as there', () async {
    final DateTime day = Dates.startOfDay(start);
    Row putOff(int hours, int from, Row more) => <String, dynamic>{
          ...more,
          'dueDate': Dates.ymd(day),
          'reminders': <Row>[
            <String, dynamic>{'id': 'r$hours', 'triggerAt': at(hours), 'snoozedFrom': at(from)},
          ],
        };
    task('Pill', <int>[], more: const <String, dynamic>{
      'recurrence': <String, dynamic>{'freq': 'daily', 'interval': 1},
    });
    onTheWeb('Pill', putOff(3, 2, const <String, dynamic>{}));
    task('Moved', <int>[]);
    onTheWeb('Moved', putOff(5, 4, const <String, dynamic>{}));
    task('Stays', <int>[]);
    onTheWeb('Stays', putOff(7, 6, const <String, dynamic>{}));
    await open();
    await expectAlarms(<String>['Pill in 3h', 'Moved in 5h', 'Stays in 7h']);
    server.reachable = false;
    final TasksController tasks = app.read(tasksControllerProvider.notifier);
    await tasks.finish('Pill').done;
    await tasks.move('Moved', DateTime(day.year, day.month, day.day + 2)).done;
    await tasks.move('Stays', day).done;
    await expectAlarms(<String>['Stays in 7h', 'Pill in 26h', 'Moved in 52h']);
  });

  test('a series that was put on another day here is counted from there', () async {
    final DateTime day = Dates.startOfDay(start);
    task('Weekly', <int>[2], more: <String, dynamic>{
      'dueDate': Dates.ymd(day),
      'recurrence': <String, dynamic>{'freq': 'weekly', 'interval': 1, 'anchorDate': Dates.ymd(day)},
    });
    await open();
    await expectAlarms(<String>['Weekly in 2h']);
    server.reachable = false;
    final TasksController tasks = app.read(tasksControllerProvider.notifier);
    await tasks.update('Weekly', <String, dynamic>{
      'dueDate': Dates.ymd(DateTime(day.year, day.month, day.day + 2)),
      'reminders': <String>[at(50)],
    });
    await expectAlarms(<String>['Weekly in 50h']);
    await tasks.finish('Weekly').done;
    await expectAlarms(<String>['Weekly in ${50 + 7 * 24}h']);
  });

  test('a repeating task that was also made without a signal rings the next time', () async {
    await open();
    server.reachable = false;
    final TasksController tasks = app.read(tasksControllerProvider.notifier);
    await tasks.create(<String, dynamic>{
      'title': 'Take the pill',
      'dueDate': Dates.ymd(start),
      'recurrence': 'daily',
      'reminders': <String>[at(2)],
    });
    await expectAlarms(<String>['Take the pill in 2h']);
    await tasks.finish(app.read(allTasksProvider).single.id).done;
    await expectAlarms(<String>['Take the pill in 26h']);
  });

  test('what rings while Android keeps quiet is not taken for heard', () async {
    phone.quiet = true;
    task('Call mum', <int>[2]);
    await open();
    await expectAlarms(<String>['Call mum in 2h']);
    await app.close();
    now = start.add(const Duration(hours: 3));
    phone
      ..ringUntil(now)
      ..quiet = false;
    due('Call mum', 2);
    await open();
    await aFewMinutes();
    expect(phone.shown, <String>['Call mum']);
  });

  test('it does count as heard when that was allowed before it rang', () async {
    phone
      ..quiet = true
      ..answer = Completer<bool>();
    task('Call mum', <int>[2]);
    task('Pay rent', <int>[4]);
    await open();
    await expectAlarms(<String>['Call mum in 2h', 'Pay rent in 4h']);
    expect((await NotificationService.instance.log.read()).set, isEmpty);
    phone.answer!.complete(true); // a while after they were set
    await until(() => !phone.quiet, 'the answer');
    await NotificationService.instance.idle;
    now = start.add(const Duration(hours: 2, seconds: 5));
    phone.ringUntil(now);
    due('Call mum', 2);
    await aFewMinutes();
    expect(phone.shown, isEmpty);

    // Forbidden, and allowed again, in the settings of Android.
    phone.quiet = true;
    await aFewMinutes();
    expect((await NotificationService.instance.log.read()).set, isEmpty);
    phone.quiet = false;
    await aFewMinutes();
    now = start.add(const Duration(hours: 4, seconds: 5));
    phone.ringUntil(now);
    due('Pay rent', 4);
    await until(() => server.rows('reminders').isEmpty, 'the server to be told');
    expect(phone.rung, <String>['Call mum', 'Pay rent']);
    expect(phone.shown, isEmpty);
  });

  test('neither is one that Android took back with the leave to ring on the second', () async {
    task('Call mum', <int>[2]);
    await open();
    await expectAlarms(<String>['Call mum in 2h']);
    await app.close();
    phone
      ..onTime = false
      ..alarms.clear(); // and a restart of the phone
    now = start.add(const Duration(hours: 3));
    due('Call mum', 2);
    await open();
    await aFewMinutes();
    expect(phone.shown, <String>['Call mum']);
  });

  group('what was put off', () {
    late Map<Object?, Object?> shown;

    setUp(() async {
      task('Call mum', <int>[2]);
      await open();
      await expectAlarms(<String>['Call mum in 2h']);
      now = start.add(const Duration(hours: 2, seconds: 1));
      shown = phone.alarms.values.single;
      phone.ringUntil(now);
      await _Phone.putOff(shown);
    });

    test('stays when it was set on the web just now, and this phone did not know of it', () async {
      onTheWeb('Call mum', <String, dynamic>{
        'reminders': <Row>[
          <String, dynamic>{'id': 'r-Call mum-2', 'triggerAt': at(2)},
          <String, dynamic>{'id': 'new', 'triggerAt': now.toUtc().toIso8601String()},
        ],
      });
      server.put('reminders', <String, dynamic>{
        'id': 'new',
        'triggerAt': now.toUtc().toIso8601String(),
        'task': <String, dynamic>{'id': 'Call-mum', 'title': 'Call mum'},
      });
      await aFewMinutes();
      expect(phone.shown, <String>['Call mum']);
      await until(() => app.read(allTasksProvider).single.reminders.length == 2, 'the list to have it');
      expect(phone.putOffs, <String>['Call mum']);
    });

    test('stays when its task gets another reminder', () async {
      server.reachable = false;
      await app.read(tasksControllerProvider.notifier).update('Call-mum', <String, dynamic>{
        'reminders': <String>[at(2), at(9)],
      });
      await expectAlarms(<String>['Call mum in 2h', 'Call mum in 9h']);
    });

    test('comes back when finishing the task is taken back', () async {
      server.reachable = false;
      final TaskChange finished = app.read(tasksControllerProvider.notifier).finish('Call-mum');
      await finished.done;
      await expectAlarms(<String>[]);
      await finished.undo();
      await until(() => phone.alarms.length == 1, 'it to be back');
      expect(phone.putOffs, <String>['Call mum']);
    });

    test('also when the next time of its task has taken its place by then', () async {
      server.reachable = false;
      final TasksController tasks = app.read(tasksControllerProvider.notifier);
      await tasks.update('Call-mum', <String, dynamic>{'dueDate': Dates.ymd(start), 'recurrence': 'daily'});
      await until(() => app.read(allTasksProvider).single.isRecurring, 'that');
      final TaskChange finished = tasks.finish('Call-mum');
      await finished.done;
      await expectAlarms(<String>['Call mum in 26h']);
      await finished.undo();
      await expectAlarms(<String>['Call mum in 2h']);
      expect(phone.putOffs, <String>['Call mum']);
    });

    test('but not once the server knows that it was finished', () async {
      onTheWeb('Call mum', <String, dynamic>{
        'dueDate': Dates.ymd(start),
        'recurrence': <String, dynamic>{'freq': 'daily', 'interval': 1},
      });
      final TasksController tasks = app.read(tasksControllerProvider.notifier);
      await tasks.refresh();
      final void Function() finished = server.hold('/tasks/Call-mum/complete');
      final Future<Changed> done = tasks.finish('Call-mum').done;
      await expectAlarms(<String>['Call mum in 26h']); // as the phone works it out
      phone.set = 0;
      finished();
      expect((await done).recurred, isTrue);
      task('Another', <int>[5]);
      await tasks.refresh(); // so that it is certain to have looked again
      await expectAlarms(<String>['Another in 5h', 'Call mum in 26h']); // as the server says
      expect(phone.set, 1, reason: 'it was not put off again in between');
    });

    test('does not come back when the web had it ring sooner', () async {
      onTheWeb('Call mum', <String, dynamic>{
        'reminders': <Row>[
          <String, dynamic>{
            'id': 'r-Call mum-2',
            'triggerAt': now.add(const Duration(minutes: 5)).toUtc().toIso8601String(),
          },
        ],
      });
      final TasksController tasks = app.read(tasksControllerProvider.notifier);
      await tasks.refresh();
      await until(() => phone.putOffs.isEmpty, 'that');
      now = now.add(const Duration(minutes: 6));
      phone.ringUntil(now);
      task('Another', <int>[9]);
      await tasks.refresh();
      await expectAlarms(<String>['Another in 9h']);
      expect(phone.rung, <String>['Call mum', 'Call mum']);
    });
  });

  test('what was put off for a task without a signal stays when the server gives it a name', () async {
    await open();
    server.reachable = false;
    await app
        .read(tasksControllerProvider.notifier)
        .create(<String, dynamic>{'title': 'Call mum', 'reminders': <String>[at(2)]});
    await expectAlarms(<String>['Call mum in 2h']);
    now = start.add(const Duration(hours: 2, seconds: 1));
    final Map<Object?, Object?> shown = phone.alarms.values.single;
    phone.ringUntil(now);
    await _Phone.putOff(shown);
    server.reachable = true;
    app.read(queueFlusherProvider).networkIsBack();
    await until(() => app.read(pendingOpsProvider).isEmpty, 'it to be sent');
    onTheWeb('new1', <String, dynamic>{
      'reminders': <Row>[
        <String, dynamic>{'id': 'r1', 'triggerAt': at(2)},
      ],
    });
    task('Another', <int>[5]);
    await app.read(serverPullProvider).pull();
    await expectAlarms(<String>['Call mum in 2h', 'Another in 5h']);
    expect(phone.putOffs, <String>['Call mum']);
  });

  test('one that was made without a signal, and rang, is not shown again under its new name', () async {
    await open();
    server.reachable = false;
    await app
        .read(tasksControllerProvider.notifier)
        .create(<String, dynamic>{'title': 'Call mum', 'reminders': <String>[at(2)]});
    await expectAlarms(<String>['Call mum in 2h']);
    now = start.add(const Duration(hours: 2, minutes: 1));
    phone.ringUntil(now);
    server.reachable = true;
    due('Call mum', 2); // which the server calls r-Call mum-2
    await aFewMinutes();
    expect(phone.shown, isEmpty);
    expect(server.rows('reminders'), isEmpty);
  });

  test('the next one is not taken for the one that has just rung', () async {
    final String day = Dates.ymd(start);
    task('Pill', <int>[2], more: <String, dynamic>{
      'dueDate': day,
      'recurrence': <String, dynamic>{'freq': 'daily', 'interval': 1},
    });
    task('Call mum', <int>[1], more: <String, dynamic>{'dueDate': day});
    await open();
    await expectAlarms(<String>['Call mum in 1h', 'Pill in 2h']);
    now = start.add(const Duration(hours: 2, minutes: 5));
    phone.ringUntil(now);
    server.reachable = false;
    final TasksController tasks = app.read(tasksControllerProvider.notifier);
    await tasks.finish('Pill').done;
    await tasks.move('Call-mum', DateTime(start.year, start.month, start.day + 1)).done;
    await expectAlarms(<String>['Call mum in 25h', 'Pill in 26h']);
    due('Pill', 2);
    due('Call mum', 1);
    server
      ..cut.addAll(<String>['/tasks/Pill/complete', '/tasks/Call-mum']) // not through yet
      ..reachable = true;
    await aFewMinutes();
    expect(phone.shown, isEmpty);
    await expectAlarms(<String>['Call mum in 25h', 'Pill in 26h']);
  });

  test('one that is put off just while the server is asked about it is not taken back', () async {
    task('Call mum', <int>[2]);
    await open();
    await expectAlarms(<String>['Call mum in 2h']);
    final Map<Object?, Object?> shown = phone.alarms.values.single;
    now = start.add(const Duration(hours: 2, minutes: 5));
    phone.ringUntil(now);
    due('Call mum', 2);
    final void Function() answer = server.hold('/reminders/due');
    final Future<void> minutes = aFewMinutes();
    await until(() => server.asked.contains('GET /reminders/due'), 'the question');
    await _Phone.putOff(shown);
    answer();
    await minutes;
    expect(phone.shown, isEmpty);
    expect(phone.putOffs, <String>['Call mum']);
  });

  test('one that Android still held up when it was taken back has not rung', () async {
    phone.onTime = false;
    task('Call mum', <int>[2]);
    await open();
    await expectAlarms(<String>['Call mum in 2h']);
    now = start.add(const Duration(hours: 2, seconds: 30));
    server.reachable = false;
    final TaskChange finished = app.read(tasksControllerProvider.notifier).finish('Call-mum');
    await finished.done;
    await expectAlarms(<String>[]);
    await finished.undo();
    due('Call mum', 2);
    server.reachable = true;
    now = start.add(const Duration(hours: 2, minutes: 5));
    await aFewMinutes();
    expect(phone.rung, isEmpty);
    expect(phone.shown, <String>['Call mum']);
  });

  test('one that Android refuses takes no others along, and is shown by the app', () async {
    task('Call mum', <int>[2]);
    task('Pay rent', <int>[4]);
    phone.refuses = 'Call mum';
    await open();
    await expectAlarms(<String>['Pay rent in 4h']);

    due('Call mum', 2);
    now = start.add(const Duration(hours: 2));
    await aFewMinutes();
    expect(phone.shown, <String>['Call mum']);
  });

  test('one whose time comes just when it is set again has rung, and not been refused', () async {
    task('Call mum', <int>[2]);
    await open();
    await expectAlarms(<String>['Call mum in 2h']);
    await app.close();
    phone.refuses = 'Call mum'; // as the plugin does with a time that is over
    now = start.add(const Duration(hours: 1));
    await open();
    await aFewMinutes();
    now = start.add(const Duration(hours: 3));
    phone.ringUntil(now);
    due('Call mum', 2);
    await until(() => server.rows('reminders').isEmpty, 'the server to be told');
    expect(phone.shown, isEmpty);
  });

  test('the next time is counted from the day it was finished, which ends at four at night', () {
    Task pill(DateTime? done, [Row rule = const <String, dynamic>{}]) => Task.fromJson(<String, dynamic>{
          'id': 't1',
          'title': 'Take the pill',
          'status': done == null ? 'todo' : 'completed',
          'completedAt': done?.toUtc().toIso8601String(),
          'dueDate': '2026-12-29',
          'recurrence': <String, dynamic>{'freq': 'daily', 'interval': 1, ...rule},
          'reminders': <Row>[
            <String, dynamic>{'id': 'r1', 'triggerAt': DateTime(2026, 12, 29, 20).toUtc().toIso8601String()},
          ],
        });
    DateTime next(DateTime done, [Row rule = const <String, dynamic>{}]) =>
        nextRemindersOf(<Task>[pill(null)], <Task>[pill(done, rule)]).single.at.toLocal();
    expect(next(DateTime(2026, 12, 30, 1)), DateTime(2026, 12, 30, 20));
    expect(next(DateTime(2026, 12, 30, 5)), DateTime(2026, 12, 31, 20));
    // Every week from its date on, or a week after it was done: sooner, or later.
    const Row weekly = <String, dynamic>{'freq': 'weekly'};
    const Row afterwards = <String, dynamic>{...weekly, 'anchorMode': 'completion'};
    expect(next(DateTime(2026, 12, 30, 5), weekly), DateTime(2027, 1, 5, 20));
    expect(next(DateTime(2026, 12, 30, 5), afterwards), DateTime(2027, 1, 6, 20));
    expect(next(DateTime(2026, 12, 27, 5), afterwards), DateTime(2027, 1, 3, 20));
  });

  test('a hundred at most, the soonest', () async {
    for (int i = 1; i <= 120; i++) {
      task('T$i', <int>[i]);
    }
    await open();
    await until(() => phone.alarms.length == kMostAlarms, 'a hundred');
    expect(phone.inHours(start).last, 'T100 in 100h');
  });

  test('a log that cannot be read counts as none', () async {
    File('${disk.path}/alarms.json').writeAsStringSync('{"asOf": 12, "set": [');
    expect((await AlarmLog(directory: disk).read()).asOf, isNull);
  });
}
