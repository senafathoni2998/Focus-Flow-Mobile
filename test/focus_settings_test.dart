import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/notifications.dart';
import 'package:focusflow_mobile/core/offline/write_queue_store.dart';
import 'package:focusflow_mobile/models/focus_session.dart';
import 'package:focusflow_mobile/models/kept_focus.dart';
import 'package:focusflow_mobile/models/user.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/dashboard_provider.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/fake_server.dart';

/// Session lengths and the goal for a day are kept with the account, and known
/// without a signal.

void main() {
  late FakeServer server;
  late Directory disk;
  late DateTime now;
  late List<MethodCall> phone;

  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // the binding answers every request with 400

  setUp(() async {
    now = DateTime(2026, 12, 28, 9);
    phone = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'), (MethodCall c) async {
      phone.add(c);
      return switch (c.method) {
        'initialize' || 'canScheduleExactNotifications' => true,
        'pendingNotificationRequests' => <Map<String, Object?>>[],
        _ => null,
      };
    });
    disk = await emptyDisk();
    server = await FakeServer.start();
    server.settings['u1'] = <String, dynamic>{
      'focusMin': 50,
      'shortBreakMin': 10,
      'longBreakMin': 30,
      'focusGoalMin': 120,
    };
  });

  Future<App> open() async {
    final App app = await App.open(server, disk, clock: () => now, watching: focusControllerProvider);
    return app;
  }

  FocusSettings set(App app) => app.read(focusSettingsProvider);
  List<int?> lengths(App app) =>
      <int?>[set(app).focusMin, set(app).shortBreakMin, set(app).longBreakMin, set(app).goalMin];
  FocusState timer(App app) => app.read(focusControllerProvider);
  FocusController focus(App app) => app.read(focusControllerProvider.notifier);
  List<Row> sessions() => server.rows('focusSessions');

  test('are what the account says', () async {
    final App app = await open();
    expect(lengths(app), <int?>[50, 10, 30, 120]);
    expect(timer(app).remaining, const Duration(minutes: 50));
    focus(app).setType('long-break');
    expect(timer(app).remaining, const Duration(minutes: 30));
  });

  test('are 25, 5 and 15 with no goal from an older server', () async {
    server.old = true;
    final App app = await open();
    expect(lengths(app), <int?>[25, 5, 15, null]);
  });

  test('are known without a signal after a restart', () async {
    await (await open()).close();
    server.reachable = false;
    final App app = await open();
    expect(lengths(app), <int?>[50, 10, 30, 120]);
    expect(timer(app).remaining, const Duration(minutes: 50));
  });

  test('are asked for after signing in, and forgotten on signing out', () async {
    final App app = await App.open(server, disk, signedIn: false, watching: focusControllerProvider);
    expect(lengths(app), <int?>[25, 5, 15, null]);
    await app.read(authControllerProvider.notifier).login('u1', 'secret');
    await until(() => set(app).focusMin == 50, 'the settings');
    await app.read(authControllerProvider.notifier).logout();
    expect(lengths(app), <int?>[25, 5, 15, null]);
  });

  test('a session of another length is sent with it, rings at its end and counts down to it',
      () async {
    now = DateTime(2030, 1, 7, 9); // the phone takes no alarm for a time that is over
    final App app = await open();
    server.reachable = false;
    await focus(app).start();
    expect(timer(app).session!.duration, 3000);
    await NotificationService.instance.idle;
    final MethodCall ring = phone.lastWhere((MethodCall c) => c.method == 'zonedSchedule');
    expect(
      DateTime.parse('${(ring.arguments as Map)['scheduledDateTime']}Z').toLocal(),
      DateTime(2030, 1, 7, 9, 50),
    );
    now = DateTime(2030, 1, 7, 9, 25);
    await until(() => timer(app).remaining == const Duration(minutes: 25), 'half of it');
    expect(timer(app).progress, 0.5);

    now = DateTime(2030, 1, 7, 9, 50);
    await until(() => timer(app).phase == FocusPhase.idle, 'the end');
    expect(timer(app).remaining, const Duration(minutes: 50));
    server.reachable = true;
    await app.read(queueFlusherProvider).flush(force: true);
    await until(() => sessions().length == 1 && sessions().single['status'] == 'completed', 'both');
    expect(sessions().single['duration'], 3000);
  });

  test('a session under way keeps its length, also across a restart', () async {
    final App first = await open();
    await focus(first).start();
    await first.read(authControllerProvider.notifier).saveProfile(<String, dynamic>{'focusMin': 15});
    expect(set(first).focusMin, 15);
    expect(timer(first).plannedSeconds, 3000);
    now = DateTime(2026, 12, 28, 9, 20);
    await until(() => timer(first).remaining == const Duration(minutes: 30), 'the count');
    await first.close();

    final App app = await open();
    await until(() => timer(app).phase == FocusPhase.running, 'the session');
    expect(timer(app).plannedSeconds, 3000);
    expect(timer(app).remaining, const Duration(minutes: 30));
    expect(timer(app).progress, 0.4);
    await focus(app).cancel();
    expect(timer(app).remaining, const Duration(minutes: 15));
  });

  test('a session taken up does not forget how long the next one is', () async {
    final App app = await open();
    expect(set(app).focusMin, 50);
    app.read(keptFocusProvider.notifier).state = KeptFocus(
      session: FocusSession(
          id: 's1', type: 'pomodoro', duration: 1500, status: 'running', startTime: now),
      left: const Duration(minutes: 10),
    );
    expect(timer(app).plannedSeconds, 1500);
    await focus(app).cancel();
    expect(timer(app).remaining, const Duration(minutes: 50));
  });

  test('a session kept by the version before this one still works', () async {
    // As that version wrote it, with its own 25 minutes.
    final Map<String, dynamic> kept = <String, dynamic>{
      'session': <String, dynamic>{
        'id': 's1',
        'type': 'pomodoro',
        'duration': 1500,
        'startTime': DateTime(2026, 12, 28, 8, 50).toUtc().toIso8601String(),
      },
      'endsAt': DateTime(2026, 12, 28, 9, 15).toUtc().toIso8601String(),
      'leftMs': 1500000,
    };
    final WriteQueueStore store = WriteQueueStore(
        directory: Directory('${disk.path}/write_queue')..createSync())
      ..setScope('u1');
    await store.save(QueueDoc(focus: KeptFocus.fromJson(jsonDecode(jsonEncode(kept)))));

    final App app = await open();
    await until(() => timer(app).phase == FocusPhase.running, 'the session');
    expect(timer(app).plannedSeconds, 1500);
    expect(timer(app).remaining, const Duration(minutes: 15));
    expect(timer(app).progress, 0.4);
  });

  test('saving them is remembered without a signal', () async {
    final App first = await open();
    await first.read(authControllerProvider.notifier).saveProfile(
        <String, dynamic>{'focusMin': 40, 'focusGoalMin': null});
    expect(lengths(first), <int?>[40, 10, 30, null]);
    await first.close();
    server.reachable = false;
    expect(lengths(await open()), <int?>[40, 10, 30, null]);
  });

  test('the hours of each day are the account\'s, or four', () async {
    expect((await open()).read(focusSettingsProvider).dayMinutes, List<int>.filled(7, 240));
    server.settings['u1']!['dayMinutes'] = <int>[0, 60, 120, 180, 240, 300, 360];
    final App app = await open();
    expect(set(app).dayMinutes, <int>[0, 60, 120, 180, 240, 300, 360]);
    await app.close();
    server.reachable = false;
    expect(set(await open()).dayMinutes, <int>[0, 60, 120, 180, 240, 300, 360]);
  });

  group('what was focused today', () {
    test('is what the server says, today', () async {
      server.focusToday = 50;
      final App app = await open();
      app.watch(dashboardControllerProvider);
      await until(() => app.read(dashboardControllerProvider).hasValue, 'the figures');
      expect(app.read(dashboardControllerProvider).value!.focusToday('2026-12-28'), 50);
    });

    test('is not known from the copy of another day', () async {
      server.focusToday = 50;
      final App first = await open();
      first.watch(dashboardControllerProvider);
      await until(() => first.read(dashboardControllerProvider).hasValue, 'the figures');
      await first.close();

      server.reachable = false;
      now = DateTime(2026, 12, 29, 9);
      final App app = await open();
      app.watch(dashboardControllerProvider);
      await until(() => app.read(dashboardControllerProvider).hasValue, 'the copy');
      expect(app.read(dashboardControllerProvider).value!.focusToday('2026-12-29'), isNull);
      expect(app.read(dashboardControllerProvider).value!.focusToday('2026-12-28'), 50);
    });
  });
}
