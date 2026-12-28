import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/notifications.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/core/offline/write_queue_store.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/fake_server.dart';

/// A focus session belongs to the user, not to the running app: Android closes an
/// app in the background whenever it likes, and people swipe it away.

void main() {
  late FakeServer server;
  late Directory disk;
  late App app;
  late DateTime now;

  /// What the phone was told about notifications, in order, and the ones it is
  /// still to show.
  late List<MethodCall> phone;
  late Set<int> waiting;
  late bool exactAllowed;
  late bool broken;
  Completer<void>? slow;
  List<Row> told(String method) => <Row>[
        for (final MethodCall c in phone)
          if (c.method == method) Map<String, dynamic>.from(c.arguments as Map),
      ];

  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // the binding answers every request with 400

  /// Opening it a second time is a restart: same files, nothing in memory.
  Future<void> open({bool signedIn = true}) async => app = await App.open(server, disk,
      signedIn: signedIn, clock: () => now, watching: focusControllerProvider);

  FocusController timer() => app.read(focusControllerProvider.notifier);
  FocusState state() => app.read(focusControllerProvider);
  List<Row> sessions() => server.rows('focusSessions');
  int asked(String what) => server.asked.where((String a) => a == what).length;

  /// Until the server knows that it is over. It need not even know that it began when
  /// start() is done: on a busy computer the queue is still at work then.
  Future<void> finished() => until(
      () => sessions().length == 1 && sessions().single['status'] == 'completed',
      'the server to know that the session is over');

  /// When the phone is to ring, or null if it is not to.
  Future<DateTime?> ringsAt() async {
    await NotificationService.instance.idle;
    return waiting.isEmpty
        ? null
        : DateTime.parse("${told('zonedSchedule').last['scheduledDateTime']}Z").toLocal();
  }

  /// To the second: never before the end, and hardly after it.
  Matcher at(DateTime end) => predicate<DateTime?>(
      (DateTime? t) =>
          t != null && !t.isBefore(end) && t.difference(end) < const Duration(seconds: 1),
      'in the second after $end');

  setUp(() async {
    phone = <MethodCall>[];
    waiting = <int>{};
    exactAllowed = true;
    broken = false;
    slow = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'), (MethodCall c) async {
      phone.add(c);
      switch (c.method) {
        case 'zonedSchedule':
          if (broken) throw PlatformException(code: 'error', message: 'Too many alarms');
          waiting.add((c.arguments as Map)['id'] as int);
        case 'cancel':
          waiting.remove((c.arguments as Map)['id']);
        case 'cancelAll':
          // It takes a moment, in which the app goes on.
          await Future<void>.delayed(const Duration(milliseconds: 20));
          waiting.clear();
        case 'pendingNotificationRequests':
          return <Map<String, Object?>>[
            for (final int id in waiting) <String, Object?>{'id': id},
          ];
        case 'canScheduleExactNotifications':
          await slow?.future;
          return exactAllowed;
        case 'requestExactAlarmsPermission':
          return exactAllowed = true;
        case 'initialize':
          return true;
      }
      return null;
    });
    // The plugin takes no time in the past, by the real clock.
    now = DateTime.now().add(const Duration(days: 1));
    server = await FakeServer.start();
    server.put('tasks', <String, dynamic>{'id': 't1', 'title': 'Write'});
    disk = await emptyDisk();
    await open();
    await until(() => app.read(queueFlusherProvider).account == 'u1', 'the queue');
  });

  Future<void> restartAfter(Duration away) async {
    await app.close();
    now = now.add(away);
    await open();
    await until(() => app.read(queueFlusherProvider).account == 'u1', 'the queue');
  }

  group('a session under way when the app was closed', () {
    test('goes on, with the time that is left', () async {
      timer().setTask('t1');
      await timer().start();
      await restartAfter(const Duration(minutes: 10));

      expect(state().phase, FocusPhase.running);
      expect(state().type, 'pomodoro');
      expect(state().taskId, 't1');
      expect(state().remaining, const Duration(minutes: 15));
    });

    test('is finished when it ended in the meantime', () async {
      await timer().start();
      await restartAfter(const Duration(hours: 3));
      await finished();

      expect(state().phase, FocusPhase.idle);
      expect(asked('POST /sessions'), 1);
      expect(asked('POST /sessions/new1/complete'), 1);

      await restartAfter(const Duration(minutes: 1));
      expect(state().phase, FocusPhase.idle);
      expect(asked('POST /sessions/new1/complete'), 1);
    });

    test('is still paused when it was', () async {
      timer().setType('long-break');
      await timer().start();
      now = now.add(const Duration(minutes: 5));
      timer().pause();
      await restartAfter(const Duration(days: 1));

      expect(state().phase, FocusPhase.paused);
      expect(state().type, 'long-break');
      expect(state().remaining, const Duration(minutes: 10));

      timer().resume();
      await restartAfter(const Duration(minutes: 4));
      expect(state().phase, FocusPhase.running);
      expect(state().remaining, const Duration(minutes: 6));
    });

    test('is counted once, on the time it was, without a signal all along', () async {
      final DateTime started = now;
      server.reachable = false;
      await timer().start();
      await restartAfter(const Duration(minutes: 10));
      expect(state().phase, FocusPhase.running);
      await restartAfter(const Duration(minutes: 20));
      await until(() => state().phase == FocusPhase.idle, 'the session to be finished');

      server.reachable = true;
      app.read(queueFlusherProvider).networkIsBack();
      await finished();
      expect(sessions().single['startTime'], started.toUtc().toIso8601String());
    });

    test('does not come back once it was stopped', () async {
      await timer().start();
      await timer().cancel();
      await restartAfter(const Duration(minutes: 1));

      expect(state().phase, FocusPhase.idle);
      await until(() => asked('POST /sessions/new1/cancel') == 1, 'the server to know');
    });

    test('and is not written down as stopped and under way at once', () async {
      // Android can end the app between two writes. It came back, that way, and its
      // end was refused.
      await timer().start();
      await timer().cancel();
      expect(
        app.written.where((QueueDoc d) =>
            d.focus != null && d.ops.any((QueuedOp o) => o.kind == OpKind.cancelSession)),
        isEmpty,
      );
    });
  });

  test('pausing with nothing left ends it', () async {
    await timer().start();
    await ringsAt();
    now = now.add(const Duration(minutes: 25));
    timer().pause(); // before the next tick
    expect(state().phase, FocusPhase.idle);
    await finished();
    await NotificationService.instance.idle;
    expect(told('show').single['title'], 'Focus session finished');
  });

  /// As on the web: there it is kept per account as well.
  group('a session under way belongs to its account', () {
    AuthController auth() => app.read(authControllerProvider.notifier);

    Future<void> signIn(String account) async {
      await auth().login(account, 'secret');
      await until(() => app.read(queueFlusherProvider).account == account, 'their queue');
    }

    test('and so does the task chosen for the next', () async {
      timer().setTask('t1');
      await auth().logout();
      expect(state().taskId, isNull);
    });

    test('which finds it again after signing out and in', () async {
      final DateTime end = now.add(const Duration(minutes: 25));
      timer().setTask('t1');
      await timer().start();
      now = now.add(const Duration(minutes: 10));
      await auth().logout();
      expect(state().phase, FocusPhase.idle);
      expect(state().taskId, isNull);
      expect(await ringsAt(), isNull);

      await signIn('u1');
      expect(state().phase, FocusPhase.running);
      expect(state().remaining, const Duration(minutes: 15));
      expect(await ringsAt(), at(end));
    });

    for (final bool closed in <bool>[false, true]) {
      test('and not to who signs in next (the app was closed in between: $closed)', () async {
        await timer().start();
        auth().onSessionExpired();
        if (closed) {
          await app.close();
          await open(signedIn: false);
        }
        await signIn('u2');
        expect(state().phase, FocusPhase.idle);
        expect(await ringsAt(), isNull);
        now = now.add(const Duration(hours: 1));
        await Future<void>.delayed(const Duration(milliseconds: 1200)); // a tick
        expect(server.rows('focusSessions', account: 'u2'), isEmpty);

        await auth().logout();
        await signIn('u1');
        await finished();
        expect(asked('POST /sessions/new1/complete'), 1);
      });
    }
  });

  group('the end of a session is announced', () {
    test('by the phone itself, so that the app can be closed', () async {
      await timer().start();
      expect(await ringsAt(), at(now.add(const Duration(minutes: 25))));
      final Row rings = told('zonedSchedule').single;
      expect(rings['title'], 'Focus session finished');
      final Map<dynamic, dynamic> how = rings['platformSpecifics'] as Map;
      expect(how['scheduleMode'], 'exactAllowWhileIdle');
      expect(how['category'], 'alarm'); // or "Do not disturb" keeps it quiet
      expect(how['onlyAlertOnce'], isTrue);
    });

    test('and that of a break as what it is', () async {
      timer().setType('short-break');
      await timer().start();
      expect(await ringsAt(), at(now.add(const Duration(minutes: 5))));
      expect(told('zonedSchedule').single['title'], 'Break is over');
    });

    test('later when it was paused, and not while it is', () async {
      await timer().start();
      now = now.add(const Duration(minutes: 5));
      timer().pause();
      expect(await ringsAt(), isNull);

      now = now.add(const Duration(minutes: 30));
      timer().resume();
      expect(await ringsAt(), at(now.add(const Duration(minutes: 20))));
    });

    test('in the place of the one before, which would keep it quiet', () async {
      await timer().start();
      await ringsAt();
      final List<String> asked = phone.map((MethodCall c) => c.method).toList();
      expect(asked.indexOf('cancel'), inExclusiveRange(-1, asked.indexOf('zonedSchedule')));
    });

    test('not when it was stopped, however soon', () async {
      final Future<void> starting = timer().start();
      await timer().cancel();
      await starting;
      expect(await ringsAt(), isNull);
      expect(told('show'), isEmpty);
    });

    test('nor when signing out, even while it is being set', () async {
      slow = Completer<void>();
      await timer().start();
      final Future<void> out = app.read(authControllerProvider.notifier).logout();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      slow!.complete();
      await out;
      expect(told('zonedSchedule'), hasLength(1));
      expect(await ringsAt(), isNull);
    });

    test('again after a restart of the phone, which forgets it', () async {
      final DateTime end = now.add(const Duration(minutes: 25));
      await timer().start();
      await ringsAt();
      waiting.clear();
      await restartAfter(const Duration(minutes: 10));
      expect(await ringsAt(), at(end));
      // Once more, not twice: a launch learns who is signed in from the phone, and
      // then hears it from the server.
      expect(told('zonedSchedule'), hasLength(2));
    });

    test('once, when the phone rang by itself', () async {
      await timer().start();
      await ringsAt();
      waiting.clear(); // as when it rang
      now = now.add(const Duration(minutes: 25));
      await until(() => state().phase == FocusPhase.idle, 'the session to be finished');
      await NotificationService.instance.idle;
      expect(told('show'), isEmpty);
    });

    test('not again when the app is opened after it', () async {
      await timer().start();
      await ringsAt();
      waiting.clear(); // it rang, with the app closed
      await restartAfter(const Duration(hours: 3));
      await until(() => state().phase == FocusPhase.idle, 'the session to be finished');
      await NotificationService.instance.idle;
      expect(told('zonedSchedule'), hasLength(1));
      expect(told('show'), isEmpty);
    });

    test('by the app when the phone would not take it', () async {
      broken = true;
      await timer().start();
      now = now.add(const Duration(minutes: 25));
      await until(() => state().phase == FocusPhase.idle, 'the session to be finished');
      await NotificationService.instance.idle;
      expect(told('show').single['title'], 'Focus session finished');
    });

    test('by the app when it is open and the phone is late', () async {
      await timer().start();
      await ringsAt();
      now = now.add(const Duration(minutes: 25));
      await until(() => state().phase == FocusPhase.idle, 'the session to be finished');
      await NotificationService.instance.idle;
      expect(told('show').single['title'], 'Focus session finished');
      expect(waiting, isEmpty);
    });

    test('even without leave for exact alarms, and on time once there is', () async {
      exactAllowed = false;
      await timer().start();
      await ringsAt();
      expect((told('zonedSchedule').last['platformSpecifics'] as Map)['scheduleMode'],
          'inexactAllowWhileIdle');

      await timer().askToRingOnTime();
      expect(await ringsAt(), at(now.add(const Duration(minutes: 25))));
      expect((told('zonedSchedule').last['platformSpecifics'] as Map)['scheduleMode'],
          'exactAllowWhileIdle');
    });
  });
}
