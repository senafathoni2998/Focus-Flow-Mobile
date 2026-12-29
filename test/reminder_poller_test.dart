import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/providers/reminder_poller.dart';

import 'support/fake_server.dart';

/// That no reminder gets lost. Whoever shows one tells the server first, and then no
/// other device does. So a phone that cannot show one has to leave it alone.

const String _reminders = 'focusflow_reminders';
const String _timer = 'focusflow_timer';

/// Android, as far as being told to keep quiet goes.
class _Phone {
  bool starts = true;
  bool answers = true;

  /// All of the app, or some of its channels.
  bool quiet = false;
  final Set<String> off = <String>{};

  final List<String> shown = <String>[];
  final List<String> dropped = <String>[];
  void Function()? whenShown;

  Object? take(MethodCall c) {
    switch (c.method) {
      case 'initialize':
        return starts ? true : throw PlatformException(code: 'no');
      case 'areNotificationsEnabled':
        return answers ? !quiet : throw PlatformException(code: 'no');
      case 'getNotificationChannels':
        return <Map<String, Object?>>[
          for (final String id in <String>[_timer, _reminders])
            <String, Object?>{
              'id': id,
              'name': id,
              'showBadge': true,
              'importance': off.contains(id) ? 0 : 4,
              'playSound': true,
              'enableLights': false,
              'enableVibration': true,
              'ledColor': 0,
              'audioAttributesUsage': 5,
            },
        ];
      case 'show':
        final Map<Object?, Object?> said = c.arguments as Map<Object?, Object?>;
        final Object? channel = (said['platformSpecifics']! as Map<Object?, Object?>)['channelId'];
        (quiet || off.contains(channel) ? dropped : shown).add('${said['body']}');
        whenShown?.call();
    }
    return null;
  }
}

void main() {
  late FakeServer server;
  late App app;
  late _Phone phone;
  late int minutes;

  void remindAt(String time) => server.put('reminders', <String, dynamic>{
        'id': 'r1',
        'triggerAt': time,
        'task': <String, dynamic>{'id': 't1', 'title': 'Buy milk'},
      });

  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // the binding answers every request with 400

  setUp(() async {
    phone = _Phone();
    minutes = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        (MethodCall c) async => phone.take(c));
    server = await FakeServer.start();
    remindAt('2026-12-27T09:00:00.000Z');
    app = await App.open(server, await emptyDisk());
  });

  /// Look for reminders every minute, which takes 10 milliseconds here.
  void look() => runZoned(() => app.watch(reminderPollerProvider),
      zoneSpecification: ZoneSpecification(
          createPeriodicTimer: (_, ZoneDelegate parent, Zone zone, __, void Function(Timer) tick) =>
              parent.createPeriodicTimer(zone, const Duration(milliseconds: 10), (Timer t) {
                minutes++;
                tick(t);
              })));

  Future<void> expectLeftAlone() async {
    await until(() => minutes > 20, 'some minutes');
    expect(server.rows('reminders'), hasLength(1), reason: 'no other device would show it');
    expect(phone.dropped, isEmpty);
    // That is also how the app finds out that it has a signal again.
    expect(server.asked.where((String r) => r == 'GET /reminders/due').length, greaterThan(1));
  }

  Future<void> expectShown() async {
    await until(() => phone.shown.isNotEmpty, 'the reminder');
    expect(phone.shown, <String>['Buy milk']);
    expect(server.rows('reminders'), isEmpty);
  }

  // The first in this file: there is one service per run, and it starts once.
  test('a phone whose notifications do not start leaves a reminder alone, until they do', () async {
    phone.starts = false;
    look();
    await expectLeftAlone();
    phone.starts = true;
    await expectShown();
  });

  <String, void Function(bool)>{
    'the app': (bool quiet) => phone.quiet = quiet,
    'its reminders': (bool quiet) => quiet ? phone.off.add(_reminders) : phone.off.clear(),
  }.forEach((String what, void Function(bool) hush) {
    test('a phone that was told to keep $what quiet leaves one alone, until it may speak',
        () async {
      hush(true);
      look();
      await expectLeftAlone();
      hush(false);
      await expectShown();
    });
  });

  test('a phone that keeps quiet about the timer shows them', () async {
    phone.off.add(_timer);
    look();
    await expectShown();
  });

  test('and so does one that does not say', () async {
    phone.answers = false;
    look();
    await expectShown();
  });

  test('one is shown once, also when the signal goes and the last answer is read again', () async {
    phone.whenShown = () => server.cut.add('/reminders/due');
    look();
    await until(() => phone.shown.isNotEmpty, 'the reminder');
    minutes = 0;
    await until(() => minutes > 20, 'some minutes');
    expect(phone.shown, <String>['Buy milk']);
  });

  test('one that could not be marked, for the signal was gone, is shown when it is back', () async {
    server.cut.add('/reminders/dispatch');
    look();
    await expectLeftAlone();
    server.cut.clear();
    await expectShown();
  });

  // The server moves it when a repeating task is done, or when it is put off on the web.
  test('one that comes again at another time is shown again', () async {
    look();
    await expectShown();
    phone.shown.clear();
    remindAt('2026-12-28T09:00:00.000Z');
    await expectShown();
  });
}
