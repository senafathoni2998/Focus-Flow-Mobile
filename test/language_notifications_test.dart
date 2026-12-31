import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/l10n.dart';
import 'package:focusflow_mobile/core/notifications.dart';

/// What is handed to Android, in the language of the reader. In a file of its own:
/// there is one service per run, and it waits in real time.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => L10n.choice = LanguageChoice.phone);

  test('notifications, also when the phone has put one off', () async {
    final List<MethodCall> asked = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'), (MethodCall c) async {
      asked.add(c);
      return switch (c.method) {
        'initialize' => true,
        'pendingNotificationRequests' => <Object?>[],
        _ => null,
      };
    });
    final NotificationService phone = NotificationService.instance;
    Map<Object?, Object?> last(String method) =>
        asked.lastWhere((MethodCall c) => c.method == method).arguments as Map<Object?, Object?>;

      L10n.choice = LanguageChoice.id;
      await phone.init();
      await phone.show((task: 't7', title: 'Call mum', at: DateTime.fromMillisecondsSinceEpoch(5000)));
      final Map<Object?, Object?> shown = last('show');
      expect((shown['title'], shown['body']), ('Pengingat', 'Call mum'));
      final Map<Object?, Object?> android = shown['platformSpecifics']! as Map<Object?, Object?>;
      expect(android['channelName'], 'Pengingat tugas');
      expect((android['actions']! as List<Object?>).single, containsPair('title', '10 menit lagi'));
      expect(jsonDecode(shown['payload']! as String), containsPair('lang', 'id'));

      // What Android runs with the app closed knows nothing of the choice.
      L10n.choice = LanguageChoice.phone;
      await onNotificationAction(NotificationResponse(
          notificationResponseType: NotificationResponseType.selectedNotificationAction,
          id: 7,
          actionId: 'snooze',
          payload: shown['payload']! as String));
      await phone.idle;
      expect((last('zonedSchedule')['platformSpecifics']! as Map<Object?, Object?>)['channelName'],
          'Pengingat tugas');

      // A timer that is already with Android is told again in the new language.
      L10n.choice = LanguageChoice.en;
      await phone.ringAt(DateTime.now().add(const Duration(minutes: 25)),
          title: 'Focus session finished', body: 'Time for a break.');
      expect(last('zonedSchedule')['title'], 'Focus session finished');
      L10n.choice = LanguageChoice.id;
      await phone.sayAgain();
      expect((last('zonedSchedule')['title'], last('zonedSchedule')['body']),
          ('Sesi fokus selesai', 'Waktunya istirahat.'));
      await phone.dontRing();
      int set() => asked.where((MethodCall c) => c.method == 'zonedSchedule').length;
      final int before = set();
      await phone.sayAgain(); // nothing is waiting
      expect(set(), before);
  });
}
