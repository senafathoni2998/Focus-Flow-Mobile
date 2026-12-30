import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/notifications.dart';

/// A reminder can be put off from the notification, with the app closed and without
/// a signal: the phone rings again by itself.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<MethodCall> phone;

  setUp(() {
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
  });

  List<Map<String, dynamic>> told(String method) => <Map<String, dynamic>>[
        for (final MethodCall c in phone)
          if (c.method == method) Map<String, dynamic>.from(c.arguments as Map),
      ];

  NotificationResponse pressed(String? action, String? payload, {int id = 7}) => NotificationResponse(
        notificationResponseType: NotificationResponseType.selectedNotificationAction,
        id: id,
        actionId: action,
        payload: payload,
      );

  test('a reminder offers to come back in ten minutes, without opening the app', () async {
    await NotificationService.instance.init();
    await NotificationService.instance.show((task: 't7', title: 'Call mum', at: DateTime.fromMillisecondsSinceEpoch(5000)));
    final Map<String, dynamic> shown = told('show').single;
    final Map<String, dynamic> action = Map<String, dynamic>.from(
        ((shown['platformSpecifics'] as Map)['actions'] as List<Object?>).single! as Map);
    expect((action['title'], action['showsUserInterface']), ('In 10 minutes', false));
    expect(jsonDecode(shown['payload'] as String),
        <String, dynamic>{'title': 'Reminder', 'body': 'Call mum', 'task': 't7', 'of': 5000, 'at': 5000});
    // Android starts no app for it unless somebody is named to take it.
    expect(told('initialize').single, contains('callback_handle'));
  });

  test('pressing it rings the same again, ten minutes on', () async {
    final DateTime before = DateTime.now();
    await onNotificationAction(
        pressed('snooze', '{"title":"Reminder","body":"Call mum","task":"t7","of":5000,"at":5000}'));
    await NotificationService.instance.idle;
    final Map<String, dynamic> later = told('zonedSchedule').single;
    expect((later['id'], later['title'], later['body']), (7, 'Reminder', 'Call mum'));
    final DateTime at = DateTime.parse('${later['scheduledDateTime']}Z').toLocal();
    expect(at.difference(before).inSeconds, inInclusiveRange(599, 602)); // whole seconds
    // And it can be put off again.
    expect((later['platformSpecifics'] as Map)['actions'], hasLength(1));
    expect(jsonDecode(later['payload'] as String), <String, dynamic>{
      'title': 'Reminder',
      'body': 'Call mum',
      'task': 't7',
      'of': 5000,
      'at': inInclusiveRange(at.millisecondsSinceEpoch - 1000, at.millisecondsSinceEpoch),
      'exact': true,
    });
  });

  test('also for one that an older version showed, which did not say for what', () async {
    await onNotificationAction(pressed('snooze', '{"title":"Reminder","body":"Call mum"}'));
    await NotificationService.instance.idle;
    final Map<String, dynamic> later = told('zonedSchedule').single;
    expect((later['id'], later['body']), (7, 'Call mum'));
    expect(jsonDecode(later['payload'] as String), <String, dynamic>{'title': 'Reminder', 'body': 'Call mum'});
  });

  test('anything else pressed rings nothing', () async {
    for (final NotificationResponse r in <NotificationResponse>[
      pressed(null, '{"title":"a","body":"b"}'),
      pressed('other', '{"title":"a","body":"b"}'),
      pressed('snooze', null),
      pressed('snooze', 'not json'),
    ]) {
      await onNotificationAction(r);
    }
    await NotificationService.instance.idle;
    expect(told('zonedSchedule'), isEmpty);
  });

  test('Android knows whom to tell about the button', () {
    expect(
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
      contains('com.dexterous.flutterlocalnotifications.ActionBroadcastReceiver'),
    );
  });
}
