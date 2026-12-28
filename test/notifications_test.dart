import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/notifications.dart';

/// The reminders and the timer share one service. In a file and a test of its own:
/// there is one per run.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('starts again after it failed, asks for the permission once, and waits for no answer', () async {
    final List<String> asked = <String>[];
    bool broken = true;
    final Completer<bool> answer = Completer<bool>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'), (MethodCall c) async {
      asked.add(c.method);
      return switch (c.method) {
        'initialize' => broken ? throw PlatformException(code: 'error') : true,
        'requestNotificationsPermission' => await answer.future,
        _ => null,
      };
    });

    final NotificationService phone = NotificationService.instance;
    Future<void> ring() => phone.ringAt(DateTime.now().add(const Duration(minutes: 25)),
        title: 'Focus session finished', body: '');
    await ring();
    expect(asked, <String>['initialize']);

    broken = false;
    unawaited(phone.init());
    await ring();
    expect(asked, contains('zonedSchedule'));
    await phone.clear(); // which signing out waits for

    expect(asked.where((String m) => m == 'requestNotificationsPermission'), hasLength(1));
    answer.complete(true);
  });
}
