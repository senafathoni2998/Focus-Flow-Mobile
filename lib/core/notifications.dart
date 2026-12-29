import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

import 'l10n.dart';

/// The button on a reminder, and how long it puts it off.
const String _snooze = 'snooze';
const Duration _later = Duration(minutes: 10);

/// What Android runs when a button on a notification is pressed, in an isolate of
/// its own, also with the app closed.
///
/// The reminder is rung again by this phone, and the server is not told: there may
/// be no signal, and the isolate must not write the file of unsent changes beside
/// the app. The other devices have had theirs, and hear nothing more of it.
@pragma('vm:entry-point')
Future<void> onNotificationAction(NotificationResponse response) async {
  final int? id = response.id;
  if (response.actionId != _snooze || id == null) return;
  final Object? said;
  try {
    said = jsonDecode(response.payload ?? '');
  } on FormatException {
    return;
  }
  if (said is! Map) return;
  // This isolate has not read what was chosen in Settings; the reminder says.
  final Object? lang = said['lang'];
  final LanguageChoice? spoken =
      LanguageChoice.values.where((LanguageChoice c) => c.name == lang).firstOrNull;
  if (spoken != null) L10n.choice = spoken;
  await NotificationService.instance.putOff(id, '${said['title']}', '${said['body']}');
}

/// Device notifications: for due reminders, and for the end of a focus session.
///
/// Reminders are FOREGROUND-ONLY by design: [ReminderPoller] asks the server which
/// reminders have fired while the app is running and raises them locally. Waking
/// a closed app needs a push transport (FCM) plus a server that can reach Google,
/// which is a different feature with a different threat model for a self-hosted
/// backend. Scheduling them locally instead was rejected too — reminders are
/// edited from the web, so a phone holding a week of pre-scheduled alarms would
/// happily fire ones the user had already deleted.
///
/// The end of a focus session is known when it starts, and nobody else can move it,
/// so that one IS left to Android ([ringAt]) and comes with the app closed as well.
///
/// Every failure path here is swallowed: notifications are an enhancement, and a
/// device that refuses them (permission denied, OEM restrictions) must not break
/// the rest of the app.
class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  static const _channelId = 'focusflow_reminders';

  /// Below every id that [notificationIdFor] makes.
  static const _timerId = -1;
  // Made each time, for their words are in the language of the moment.
  static NotificationDetails get _timer => NotificationDetails(
    android: AndroidNotificationDetails(
      'focusflow_timer',
      tr('Focus timer'),
      channelDescription: tr('Tells you when a focus session or a break is over.'),
      importance: Importance.high,
      priority: Priority.high,
      // "Do not disturb" lets alarms through unless told otherwise, and people turn
      // it on in order to focus.
      category: AndroidNotificationCategory.alarm,
      // Android and the open app can both be there on the second.
      onlyAlertOnce: true,
    ),
  );

  static NotificationDetails get _reminder => NotificationDetails(
    android: AndroidNotificationDetails(
      _channelId,
      tr('Task reminders'),
      channelDescription: tr('Alerts for tasks whose reminder time has arrived.'),
      importance: Importance.high,
      priority: Priority.high,
      actions: <AndroidNotificationAction>[
        AndroidNotificationAction(_snooze, tr('In 10 minutes')),
      ],
    ),
  );

  /// What [onNotificationAction] needs to show it again.
  static String _payload(String title, String body) =>
      jsonEncode(<String, String>{
        'title': title,
        'body': body,
        if (tr.isIndonesian || L10n.choice != LanguageChoice.phone) 'lang': tr.code,
      });

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  Future<void>? _starting;

  /// Once, however many ask.
  Future<void> init() => _starting ??= _init().whenComplete(() {
        if (!_ready) _starting = null; // so that it can be tried again
      });

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  Future<void> _init() async {
    try {
      // Uses the launcher icon, so no extra drawable has to be added to the
      // generated android/ project.
      const android = AndroidInitializationSettings('@mipmap/ic_launcher');
      await _plugin.initialize(
        const InitializationSettings(android: android),
        onDidReceiveBackgroundNotificationResponse: onNotificationAction,
      );
      await _nameChannels();
      _ready = true;
      unawaited(_askPermission());
    } catch (e) {
      debugPrint('[notifications] init failed: $e');
    }
  }

  /// Make the channels, or give those that are there their names in the language of the
  /// moment. A notification makes its own if it has to, but never names it again. Its
  /// `channelAction: update` does the opposite: without a channel, Android drops what
  /// comes, and tells nobody.
  Future<void> _nameChannels() async {
    for (final NotificationDetails details in <NotificationDetails>[_timer, _reminder]) {
      final AndroidNotificationDetails its = details.android!;
      await _android?.createNotificationChannel(AndroidNotificationChannel(
        its.channelId,
        its.channelName,
        description: its.channelDescription,
        importance: its.importance,
      ));
    }
  }

  /// Android 13+ requires an explicit runtime grant. Nothing waits for the answer: it
  /// counts when something is shown, and a timer can be set meanwhile.
  Future<void> _askPermission() async {
    try {
      await _android?.requestNotificationsPermission();
    } catch (e) {
      debugPrint('[notifications] permission failed: $e');
    }
  }

  Future<void> show({
    required int id,
    required String title,
    required String body,
  }) async {
    await init();
    if (!_ready) return;
    // The title is the app's own. The body is the task, as somebody typed it.
    final String heading = tr.said(title);
    try {
      await _plugin.show(id, heading, body, _reminder, payload: _payload(heading, body));
    } catch (e) {
      debugPrint('[notifications] show failed: $e');
    }
  }

  /// Whether a reminder would be seen on this phone. Android can have been told to keep
  /// the app quiet, or only its reminders.
  Future<bool> showsReminders() async {
    await init();
    if (!_ready) return false;
    try {
      if (await _android?.areNotificationsEnabled() == false) return false;
      final List<AndroidNotificationChannel>? channels = await _android?.getNotificationChannels();
      return channels == null ||
          !channels.any((AndroidNotificationChannel c) =>
              c.id == _channelId && c.importance == Importance.none);
    } catch (e) {
      debugPrint('[notifications] asking failed: $e');
      return true; // that is not a no
    }
  }

  /// Ring reminder [id] again in ten minutes, by Android itself.
  Future<void> putOff(int id, String title, String body) => _inTurn('putOff', () async {
        await init();
        if (!_ready) return;
        await _plugin.zonedSchedule(
          id,
          title,
          body,
          tz.TZDateTime.from(DateTime.now().add(_later), tz.UTC),
          _reminder,
          payload: _payload(title, body),
          androidScheduleMode: await ringsOnTime()
              ? AndroidScheduleMode.exactAllowWhileIdle
              : AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
        );
      });

  /// Take back what is still in the shade, for it names the tasks of whoever
  /// has just signed out.
  Future<void> clear() {
    _set = null;
    return _inTurn('clear', _plugin.cancelAll);
  }

  /// Say that the timer is over at [end], by Android itself, so also when the app is
  /// closed by then. There is one timer: this takes the place of the one before, and
  /// takes back what that one said.
  Future<void> ringAt(DateTime end, {required String title, required String body}) {
    _set = (end, title, body);
    return _inTurn('ringAt', () async {
        await init();
        if (!_ready) return;
        await _plugin.cancel(_timerId);
        _refused = true;
        await _plugin.zonedSchedule(
          _timerId,
          tr.said(title),
          tr.said(body),
          // The plugin leaves out what is less than a second. Not before the end, then.
          tz.TZDateTime.fromMillisecondsSinceEpoch(
              tz.UTC, (end.microsecondsSinceEpoch + 999999) ~/ 1000000 * 1000),
          _timer,
          androidScheduleMode: await ringsOnTime()
              ? AndroidScheduleMode.exactAllowWhileIdle
              : AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
        );
        _refused = false;
      });
  }

  /// What [ringAt] was last asked to say, in English.
  (DateTime, String, String)? _set;

  /// The language has changed: hand Android the words again.
  Future<void> sayAgain() {
    final Future<void> named = _inTurn('sayAgain', () async {
      await _starting;
      if (_ready) await _nameChannels();
    });
    final (DateTime, String, String)? set = _set;
    if (set == null || !set.$1.isAfter(DateTime.now())) return named;
    return ringAt(set.$1, title: set.$2, body: set.$3);
  }

  /// Say it now, unless Android has: without leave for exact alarms it can be
  /// minutes late, while the app, if it is open, sees the time.
  Future<void> ringNow({required String title, required String body}) {
    _set = null;
    return _inTurn('ringNow', () async {
        await init();
        if (!_ready) return;
        final List<PendingNotificationRequest> waiting =
            await _plugin.pendingNotificationRequests();
        if (!_refused && !waiting.any((PendingNotificationRequest p) => p.id == _timerId)) return;
        await _plugin.cancel(_timerId);
        await _plugin.show(_timerId, tr.said(title), tr.said(body), _timer);
      });
  }

  /// Paused or stopped.
  Future<void> dontRing() {
    _set = null;
    return _inTurn('dontRing', () => _plugin.cancel(_timerId));
  }

  /// Whether Android would not take the last [ringAt].
  bool _refused = false;

  /// Whether Android lets this app ring on the second. From version 14 it asks the
  /// user first, on a page of its own settings.
  Future<bool> ringsOnTime() async {
    try {
      return await _android?.canScheduleExactNotifications() ?? true;
    } catch (_) {
      return true; // nothing to ask for
    }
  }

  /// Open that page. True when it was allowed.
  Future<bool> askToRingOnTime() async {
    try {
      return await _android?.requestExactAlarmsPermission() ?? false;
    } catch (e) {
      debugPrint('[notifications] ask failed: $e');
      return false;
    }
  }

  /// In the order they were asked for. A timer that is stopped at once is not to be
  /// set after it was taken back.
  Future<void> _inTurn(String what, Future<void> Function() tell) => _told = _told
      .then((_) => tell())
      .catchError((Object e) => debugPrint('[notifications] $what failed: $e'));

  Future<void> _told = Future<void>.value();

  /// Completes when Android has been told everything so far. For tests.
  Future<void> get idle => _told;
}

/// Stable, non-colliding notification id derived from the reminder id.
int notificationIdFor(String reminderId) => reminderId.hashCode & 0x7fffffff;
