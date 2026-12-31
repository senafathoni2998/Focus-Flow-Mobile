import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/alarm_log.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/core/l10n.dart';
import 'package:focusflow_mobile/core/notifications.dart';
import 'package:focusflow_mobile/core/offline/write_queue_store.dart';

import 'support/closed_app.dart';
import 'support/fake_server.dart';

/// With the app closed, the alarms follow what happens on the web.

void main() {
  late FakeServer server;
  late Directory disk;
  late Map<int, Map<Object?, Object?>> alarms;
  final DateTime now = DateTime.now();

  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // the binding answers every request with 400

  void task(String title, int hours, {String status = 'todo'}) => server.put('tasks', <String, dynamic>{
        'id': title,
        'title': title,
        'status': status,
        'reminders': <Row>[
          <String, dynamic>{
            'id': 'r-$title',
            'triggerAt': now.add(Duration(hours: hours)).toUtc().toIso8601String(),
          },
        ],
      });
  List<String> set() => <String>[for (final Map<Object?, Object?> a in alarms.values) '${a['title']}: ${a['body']}'];

  Directory queue() => Directory('${disk.path}/write_queue')..createSync();
  Future<void> check({bool signedIn = true, LanguageChoice? language}) =>
      checkClosed(server, disk, signedIn: signedIn, language: language);

  setUp(() async {
    alarms = <int, Map<Object?, Object?>>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'), (MethodCall c) async {
      final Object? said = c.arguments;
      switch (c.method) {
        case 'initialize' || 'canScheduleExactNotifications':
          return true;
        case 'pendingNotificationRequests':
          return <Map<String, Object?>>[
            for (final Map<Object?, Object?> a in alarms.values)
              <String, Object?>{for (final String k in <String>['id', 'title', 'body', 'payload']) k: a[k]},
          ];
        case 'zonedSchedule':
          alarms[(said! as Map<Object?, Object?>)['id']! as int] = said as Map<Object?, Object?>;
        case 'cancel':
          alarms.remove((said! as Map<Object?, Object?>)['id']);
      }
      return null;
    });
    disk = await emptyDisk();
    NotificationService.restart();
    NotificationService.instance.log = AlarmLog(directory: disk);
    addTearDown(() => L10n.choice = LanguageChoice.phone);
    server = await FakeServer.start();
    task('Call mum', 2);
    await check();
    expect(set(), <String>['Reminder: Call mum']);
  });

  test('what was set on the web rings, and what was finished there does not', () async {
    task('Call mum', 2, status: 'completed');
    task('Pay rent', 5);
    await check(language: LanguageChoice.id);
    expect(set(), <String>['Pengingat: Pay rent']);
  });

  test('all stays as it was without an answer, or without anybody signed in', () async {
    server.rows('tasks').clear();
    server.reachable = false;
    await expectLater(check(), throwsA(isA<ApiException>()));
    server.reachable = true;
    await check(signedIn: false);
    expect(set(), <String>['Reminder: Call mum']);
  });

  test('a key that has run out is changed for a new one, which is not kept', () async {
    server.expired.add('u1'); // the app has not been open for a month
    task('Pay rent', 5);
    await check(); // the keys of closed_app.dart cannot be written to
    expect(set(), <String>['Reminder: Call mum', 'Reminder: Pay rent']);
  });

  test('a phone that was signed out from the web stops ringing, until it is let in again', () async {
    server
      ..expired.add('u1')
      ..refreshes = false;
    await expectLater(check(), throwsA(isA<ApiException>()));
    expect(set(), isEmpty);
    server.expired.clear();
    await check();
    expect(set(), <String>['Reminder: Call mum']);
  });

  test('but not when that was said by something else, at its address', () async {
    server
      ..expired.add('u1')
      ..elsewhere = true;
    await expectLater(check(), throwsA(isA<ApiException>()));
    expect(set(), <String>['Reminder: Call mum']);
  });

  test('unsent changes that cannot be read stay where they are, for the app to say so', () async {
    await (WriteQueueStore(directory: queue())..setScope('u1')).save(const QueueDoc(seq: 1));
    final File file = queue().listSync().whereType<File>().single..writeAsStringSync('{"version"');
    await expectLater(check(), throwsA(isA<FormatException>()));
    expect(file.existsSync(), isTrue);
    expect(queue().listSync(), hasLength(1));
  });
}
