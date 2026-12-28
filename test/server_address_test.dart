import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/fake_server.dart';

/// The user has put TLS in front of their server, say, and gives the app the new
/// address: Settings, Server URL.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // the binding answers every request with 400

  late FakeServer before;
  late FakeServer after;
  late DateTime now;
  late App app;
  AuthController auth() => app.read(authControllerProvider.notifier);

  setUp(() async {
    now = DateTime.now();
    before = await FakeServer.start();
    after = await FakeServer.start();
    app = await App.open(before, await emptyDisk(),
        clock: () => now, watching: focusControllerProvider);
    await until(() => app.read(queueFlusherProvider).account == 'u1', 'the queue');
  });

  test('what was still unsent arrives once they are signed in there', () async {
    before.reachable = false;
    await app.read(tasksControllerProvider.notifier).create(<String, dynamic>{'title': 'Buy milk'});
    await app.read(focusControllerProvider.notifier).start();

    final Completer<void> done = Completer<void>();
    app.slowToSignOut(done);
    final Future<void> moved = auth().useServer(after.base);
    now = now.add(const Duration(minutes: 25)); // the session ends right then
    await until(() => app.read(focusControllerProvider).phase == FocusPhase.idle, 'its end');
    done.complete();
    await moved;

    await auth().login('u1', 'secret');
    await until(() => after.rows('tasks').isNotEmpty, 'the task');
    await until(
        () => after.rows('focusSessions').any((Row s) => s['status'] == 'completed'), 'the session');
    expect(after.rows('tasks').single['title'], 'Buy milk');
  });

  test('and the new one is asked nothing in their name before that', () async {
    final Completer<void> done = Completer<void>();
    app.slowToSignOut(done);
    final Future<void> moved = auth().useServer(after.base);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    // The screens are still there, and so are the tokens.
    unawaited(app.read(tasksControllerProvider.notifier).refresh());
    await Future<void>.delayed(const Duration(milliseconds: 100));
    done.complete();
    await moved;
    expect(after.asked, isEmpty);
    expect(app.read(apiBaseProvider), after.base);
    expect(await app.read(tokenStorageProvider).getBaseUrl(), after.base); // the next launch too
  });

  test('the same address again changes nothing', () async {
    await auth().useServer(before.base);
    expect(app.read(authControllerProvider).isAuthenticated, isTrue);
  });
}
