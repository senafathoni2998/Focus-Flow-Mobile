import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/notifications.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/chat_provider.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/reminder_poller.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';
import 'package:focusflow_mobile/providers/widget_provider.dart';

import 'support/fake_server.dart';

/// What the next account on this phone gets to see of the one before. The lists
/// are in server_pull_test.dart; this is about what is only on the phone.

void main() {
  late FakeServer server;
  late App app;

  /// What the launcher and the notification shade were told, in order.
  late List<MethodCall> phone;
  List<Object?> told(String method) =>
      phone.where((MethodCall c) => c.method == method).map((MethodCall c) => c.arguments).toList();

  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // the binding answers every request with 400

  /// What the phone takes its time over, by the name of what it was told.
  late Map<String, Completer<void>> busy;

  setUp(() async {
    phone = <MethodCall>[];
    busy = <String, Completer<void>>{};
    for (final String channel in <String>[
      'focusflow/widget',
      'dexterous.com/flutter/local_notifications',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(channel), (MethodCall call) async {
        phone.add(call);
        await busy[call.method]?.future;
        return call.method == 'initialize' ? true : null;
      });
    }
    server = await FakeServer.start();
    server.put('tasks', <String, dynamic>{'id': 't1', 'title': 'Buy milk', 'dueDate': '2026-01-01'});
    app = await App.open(server, await emptyDisk());
  });

  AuthController auth() => app.read(authControllerProvider.notifier);
  List<String> chat() => <String>[for (final m in app.read(chatControllerProvider)) m.content];

  group('the chat and a focus session under way', () {
    setUp(() async {
      await app.read(chatControllerProvider.notifier).send('Plan my day');
      app.read(focusControllerProvider.notifier).setTask('t1');
      await app.read(focusControllerProvider.notifier).start();
      expect(chat(), <String>['Plan my day', 'You asked: Plan my day']);
      expect(app.read(focusControllerProvider).phase, FocusPhase.running);
    });

    void expectGone() {
      expect(chat(), isEmpty);
      expect(app.read(focusControllerProvider).phase, FocusPhase.idle);
      expect(app.read(focusControllerProvider).taskId, isNull);
    }

    test('go when signing out', () async {
      await auth().logout();
      expectGone();
    });

    test('are still there for who signs in again after the session expired', () async {
      auth().onSessionExpired();
      await auth().login('u1', 'secret');
      expect(chat(), hasLength(2));
      expect(app.read(focusControllerProvider).phase, FocusPhase.running);
    });

    test('but not for somebody else', () async {
      auth().onSessionExpired();
      await auth().login('u2', 'secret');
      expectGone();
    });
  });

  test('a reply of the chat that comes too late is not shown to anybody', () async {
    final void Function() release = server.hold('/chat');
    final Future<void> sent = app.read(chatControllerProvider.notifier).send('Plan my day');
    await until(() => server.asked.last == 'POST /chat', 'the question');
    await auth().logout();
    await auth().login('u2', 'secret');
    release();
    await sent;
    expect(chat(), isEmpty);
  });

  test('something else that says no signs nobody out, and what was changed there goes out later', () async {
    await until(() => app.read(tasksControllerProvider).hasValue, 'the tasks');
    server
      ..expired.add('u1') // it is time for a new token
      ..elsewhere = true;
    await app.read(tasksControllerProvider.notifier).create(<String, dynamic>{'title': 'Made there'});
    expect(app.read(authControllerProvider).status, AuthStatus.authenticated);
    expect(app.read(pendingOpsProvider), hasLength(1));

    server.elsewhere = false;
    app.read(queueFlusherProvider).networkIsBack();
    await until(() => app.read(pendingOpsProvider).isEmpty, 'it to be sent');
    expect(server.rows('tasks').map((Row t) => t['title']), contains('Made there'));
  });

  group('a request that was on its way when the session ended', () {
    test('is not made again in the name of who signs in next', () async {
      await until(() => app.read(tasksControllerProvider).hasValue, 'the tasks');
      server.expired.add('u1');
      final void Function() release = server.hold('/tasks');
      final Future<void> created =
          app.read(tasksControllerProvider.notifier).create(<String, dynamic>{'title': 'A secret'});
      await until(() => server.asked.last == 'POST /tasks', 'the task to go out');
      await app.read(tokenStorageProvider).clearTokens(); // as the client does
      auth().onSessionExpired();
      await auth().login('u2', 'secret');
      release();
      await created;
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(server.rows('tasks', account: 'u2'), isEmpty);
    });

    for (final bool renewed in <bool>[true, false]) {
      test('leaves the session of the next one alone (new token: $renewed)', () async {
        server
          ..expired.add('u1')
          ..refreshes = renewed;
        final void Function() release = server.hold('/auth/refresh');
        unawaited(app.read(tasksControllerProvider.notifier).refresh());
        await until(() => server.asked.last == 'POST /auth/refresh', 'the question for a new token');
        await auth().logout();
        await auth().login('u2', 'secret');
        release();
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(app.read(authControllerProvider).user?.id, 'u2');
        expect(await app.read(tokenStorageProvider).getAccessToken(), 'u2');
      });
    }

    test('does not bring back the token that signing out has just thrown away', () async {
      server.expired.add('u1');
      final void Function() release = server.hold('/auth/refresh');
      unawaited(app.read(tasksControllerProvider.notifier).refresh());
      await until(() => server.asked.last == 'POST /auth/refresh', 'the question for a new token');
      await app.read(tokenStorageProvider).clearTokens(); // the first thing that signing out does
      release();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(await app.read(tokenStorageProvider).getAccessToken(), isNull);
    });

    test('does not sign them in again', () async {
      server.reachable = false;
      final App offline = await App.open(server, await emptyDisk());
      server.reachable = true;
      final AuthController auth = offline.read(authControllerProvider.notifier);
      final void Function() release = server.hold('/auth/me');
      final Future<void> who = auth.refreshUser();
      await until(() => server.asked.last == 'GET /auth/me', 'the question');
      await auth.logout();
      release();
      await who;
      expect(offline.read(authControllerProvider).isAuthenticated, isFalse);
    });

    test('does not put their name on the account of the next one', () async {
      server.reachable = false;
      final App offline = await App.open(server, await emptyDisk());
      server.reachable = true;
      final AuthController auth = offline.read(authControllerProvider.notifier);
      final void Function() release = server.hold('/auth/me');
      final Future<void> who = auth.refreshUser();
      await until(() => server.asked.last == 'GET /auth/me', 'the question');
      await auth.logout();
      await auth.login('u2', 'secret');
      release();
      await who;
      expect(offline.read(authControllerProvider).user?.email, 'u2');
    });
  });

  test('the home screen shows no tasks of who signed out', () async {
    app.watch(widgetSyncProvider);
    await until(() => told('updateWidget').isNotEmpty, 'the widget');
    expect(jsonDecode(told('updateWidget').single! as String), containsPair('titles', <String>['Buy milk']));

    await auth().logout();
    await until(() => told('updateWidget').length == 2, 'the widget');
    expect(told('updateWidget').last, isNull); // "Open the app to sync"
  });

  test('and keeps them while the app is still finding out who is signed in', () async {
    await App.open(server, await emptyDisk(), watching: widgetSyncProvider);
    await until(() => told('updateWidget').isNotEmpty, 'the widget');
    expect(told('updateWidget'), isNot(contains(null)));
  });

  test('nor tasks left there by a version that forgot to', () async {
    await auth().logout();
    app.watch(widgetSyncProvider);
    await until(() => told('updateWidget').isNotEmpty, 'the widget');
    expect(told('updateWidget'), <Object?>[null]);
  });

  group('a reminder', () {
    setUp(() => server.put('reminders', <String, dynamic>{
          'id': 'r1',
          'triggerAt': '2026-12-27T09:00:00.000Z',
          'task': <String, dynamic>{'id': 't1', 'title': 'Buy milk'},
        }));

    test('that rang goes when signing out', () async {
      await NotificationService.instance.init();
      app.watch(reminderPollerProvider);
      await until(() => told('show').isNotEmpty, 'the reminder');
      expect(told('show').single, containsPair('body', 'Buy milk'));

      await auth().logout();
      expect(told('cancelAll'), hasLength(1));
    });

    test('that rang goes when somebody else signs in after the session expired', () async {
      await NotificationService.instance.init();
      app.watch(reminderPollerProvider);
      await until(() => told('show').isNotEmpty, 'the reminder');
      auth().onSessionExpired();
      await auth().login('u1', 'secret');
      expect(told('cancelAll'), isEmpty);

      auth().onSessionExpired();
      await auth().login('u2', 'secret');
      expect(told('cancelAll'), hasLength(1));
    });

    test('does not ring once they are being taken back', () async {
      await NotificationService.instance.init();
      final void Function() release = server.hold('/reminders/dispatch');
      busy['cancelAll'] = Completer<void>();
      app.watch(reminderPollerProvider);
      await until(() => server.asked.last == 'POST /reminders/dispatch', 'the mark');
      final Future<void> out = auth().logout();
      await until(() => told('cancelAll').isNotEmpty, 'the notifications to go');
      release();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      busy['cancelAll']!.complete();
      await out;

      expect(told('show'), isEmpty);
    });

    test('nor the second of two, when the first is still being shown', () async {
      server.put('reminders', <String, dynamic>{
        'id': 'r2',
        'triggerAt': '2026-12-27T09:00:00.000Z',
        'task': <String, dynamic>{'id': 't2', 'title': 'Call home'},
      });
      await NotificationService.instance.init();
      busy['show'] = Completer<void>();
      app.watch(reminderPollerProvider);
      await until(() => told('show').isNotEmpty, 'the first');
      await auth().logout();
      busy['show']!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(told('show'), hasLength(1));
    });

    test('found while signing out does not ring for the next one', () async {
      await NotificationService.instance.init();
      final void Function() release = server.hold('/reminders/due');
      app.watch(reminderPollerProvider);
      await until(() => server.asked.last == 'GET /reminders/due', 'the question');
      await auth().logout();
      await auth().login('u2', 'secret');
      release();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(told('show'), isEmpty);
      expect(server.asked, isNot(contains('POST /reminders/dispatch')));
    });

    test('is not marked as shown when the session ended while Android was asked', () async {
      await NotificationService.instance.init();
      busy['areNotificationsEnabled'] = Completer<void>();
      app.watch(reminderPollerProvider);
      await until(() => told('areNotificationsEnabled').isNotEmpty, 'the question to Android');
      auth().onSessionExpired();
      await auth().login('u1', 'secret');
      busy['areNotificationsEnabled']!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(told('show'), isEmpty);
      expect(server.rows('reminders'), hasLength(1)); // for the next look
    });

    test('nor one that was being marked as shown', () async {
      await NotificationService.instance.init();
      final void Function() release = server.hold('/reminders/dispatch');
      app.watch(reminderPollerProvider);
      await until(() => server.asked.last == 'POST /reminders/dispatch', 'the mark');
      await auth().logout();
      await auth().login('u2', 'secret');
      release();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(told('show'), isEmpty);
    });
  });
}
