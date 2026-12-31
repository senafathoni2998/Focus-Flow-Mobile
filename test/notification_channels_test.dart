import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/l10n.dart';
import 'package:focusflow_mobile/core/notifications.dart';

/// What comes through a channel that Android does not know, it drops, and tells nobody.
/// In a file and a test of its own: there is one service per run.

/// Android and the plugin, as far as channels go.
class _Phone {
  final Map<String, String> channels = <String, String>{};
  final List<String> seen = <String>[];
  final List<String> dropped = <String>[];

  Object? take(MethodCall c) {
    final Map<Object?, Object?> said =
        c.arguments is Map ? c.arguments as Map<Object?, Object?> : <Object?, Object?>{};
    switch (c.method) {
      case 'initialize':
        return true;
      case 'createNotificationChannel':
        channels['${said['id']}'] = '${said['name']}';
      case 'show' || 'zonedSchedule':
        final Map<Object?, Object?> how = said['platformSpecifics']! as Map<Object?, Object?>;
        final String id = '${how['channelId']}';
        final bool update =
            how['channelAction'] == AndroidNotificationChannelAction.update.index;
        // canCreateNotificationChannel in the plugin: "update" makes none.
        if (channels.containsKey(id) == update) channels[id] = '${how['channelName']}';
        (channels.containsKey(id) ? seen : dropped).add('${said['title']}');
    }
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => L10n.choice = LanguageChoice.phone);

  test('a phone that has just got the app shows everything, in channels named in its language',
      () async {
    final _Phone android = _Phone();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        (MethodCall c) async => android.take(c));
    final NotificationService phone = NotificationService.instance;

    // A reminder can be due before the service has started.
    L10n.choice = LanguageChoice.en;
    await phone.show((task: 't7', title: 'Call mum', at: DateTime.fromMillisecondsSinceEpoch(5000)));
    await phone.ringAt(DateTime.now().add(const Duration(minutes: 25)),
        title: 'Focus session finished', body: 'Time for a break.');
    expect(android.dropped, isEmpty);
    expect(android.seen, <String>['Reminder', 'Focus session finished']);
    expect(android.channels, <String, String>{
      'focusflow_reminders': 'Task reminders',
      'focusflow_timer': 'Focus timer',
    });

    // They are listed in the settings of the phone, also when nothing is about to ring.
    await phone.dontRing();
    L10n.choice = LanguageChoice.id;
    await phone.sayAgain();
    await phone.idle;
    expect(android.channels, <String, String>{
      'focusflow_reminders': 'Pengingat tugas',
      'focusflow_timer': 'Timer fokus',
    });
  });
}
