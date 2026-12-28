import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/fake_server.dart';

/// Another password signs out every other device, and not this one.

void main() {
  late FakeServer server;
  late Directory disk;

  setUp(() async {
    disk = await emptyDisk();
    server = await FakeServer.start();
    server.put('tasks', <String, dynamic>{'id': 't1', 'title': 'Buy milk'});
  });

  Future<App> open() async {
    final App app = await App.open(server, disk);
    await until(() => app.read(tasksControllerProvider).hasValue, 'the tasks');
    return app;
  }

  AuthController auth(App app) => app.read(authControllerProvider.notifier);
  Future<String?> token(App app) => app.read(tokenStorageProvider).getAccessToken();
  bool signedIn(App app) => app.read(authControllerProvider).isAuthenticated;
  int asked(String what) => server.asked.where((String a) => a == what).length;

  Future<void> create(App app, String title) =>
      app.read(tasksControllerProvider.notifier).create(<String, dynamic>{'title': title});

  Future<void> arrived(App app, String title) async {
    await until(
        () =>
            server.rows('tasks').any((Row t) => t['title'] == title) &&
            app.read(pendingOpsProvider).isEmpty,
        title);
    expect(app.read(deadOpsProvider), isEmpty);
  }

  test('this phone takes the new tokens, and goes on', () async {
    final App app = await open();
    await auth(app).changePassword('secret', 'sesame');
    expect(server.passwords['u1'], 'sesame');
    expect(await token(app), 'u1#1');
    expect(signedIn(app), isTrue);
    await create(app, 'Bread');
    await arrived(app, 'Bread');
  });

  test('signing out the other devices keeps the password', () async {
    final App app = await open();
    await auth(app).changePassword('secret', null);
    expect(server.passwords['u1'], isNull);
    expect(await token(app), 'u1#1');
  });

  test('what waited in the queue still goes out', () async {
    final App app = await open();
    server.cut.add('/tasks');
    await create(app, 'Bread');
    server.cut.clear();
    await auth(app).changePassword('secret', 'sesame');
    await arrived(app, 'Bread');
  });

  test('what is asked while the answer is on its way does not sign anybody out', () async {
    final App app = await open();
    final void Function() answer = server.hold('/auth/password');
    final Future<void> changing = auth(app).changePassword('secret', 'sesame');
    await until(() => asked('POST /auth/password') == 1, 'the request');
    // The server has already made the old tokens void.
    await create(app, 'Bread');
    await app.read(tasksControllerProvider.notifier).refresh();
    expect(signedIn(app), isTrue);
    answer();
    await changing;
    expect(signedIn(app), isTrue);
    expect(await token(app), 'u1#1');
    await arrived(app, 'Bread');
    await until(() => app.read(allTasksProvider).any((Task t) => t.title == 'Buy milk'), 'the list');
  });

  test('a wrong password is said once, and nobody is signed out', () async {
    final App app = await open();
    await expectLater(
      auth(app).changePassword('nope', 'sesame'),
      throwsA(isA<ApiException>().having((ApiException e) => e.statusCode, 'status', 401)),
    );
    expect(asked('POST /auth/password'), 1, reason: 'each try counts against the limit');
    expect(asked('POST /auth/refresh'), 0);
    expect(signedIn(app), isTrue);
    await create(app, 'Bread');
    await arrived(app, 'Bread');
  });

  test('too many tries and an older server are told apart', () async {
    final App app = await open();
    for (final (bool old, bool tooMany, int status) in <(bool, bool, int)>[
      (false, true, 429),
      (true, false, 404),
    ]) {
      server
        ..old = old
        ..tooMany = tooMany;
      await expectLater(
        auth(app).changePassword('secret', 'sesame'),
        throwsA(isA<ApiException>().having((ApiException e) => e.statusCode, 'status', status)),
      );
    }
    expect(signedIn(app), isTrue);
    expect(await token(app), 'u1');
  });

  test('the name is changed for this account', () async {
    final App app = await open();
    await auth(app).saveProfile(<String, dynamic>{'name': 'Dewi'});
    expect(app.read(authControllerProvider).user!.name, 'Dewi');
  });
}
