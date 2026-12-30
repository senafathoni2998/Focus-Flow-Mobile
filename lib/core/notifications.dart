import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

import 'alarm_log.dart';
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
  await NotificationService.instance
      .putOff(id, '${said['title']}', '${said['body']}', setAlarmOf(said));
}

/// A reminder at [at] of the task [task], called [title].
typedef Reminder = ({String task, String title, DateTime at});

/// Android refuses an app more than 500. The rest follows as these have rung.
const int kMostAlarms = 100;

/// What became of the alarm for a reminder: none was set, Android has yet to ring, or it has.
enum Alarm { none, waiting, rang }

/// Device notifications: for due reminders, and for the end of a focus session.
///
/// Both are left to Android as soon as they are known ([remindOf], [ringAt]), so that they
/// come with the app closed as well, and after a restart of the phone. No push transport
/// (FCM) is needed for that, which a server at home could not use.
///
/// Reminders can be changed on the web, and a closed app does not hear of it. So the
/// phone asks now and then (see background.dart), and until it has, it can ring for a task
/// that was finished elsewhere. That is the price of not missing one. What was set on the
/// web and rings before the phone has heard of it, [ReminderPoller] shows in an open app.
///
/// Every failure path here is swallowed: notifications are an enhancement, and a
/// device that refuses them (permission denied, OEM restrictions) must not break
/// the rest of the app.
class NotificationService {
  NotificationService._();
  static NotificationService instance = NotificationService._();

  /// As when Android starts the app anew. For tests.
  @visibleForTesting
  static void restart() => instance = NotificationService._()
    ..log = instance.log
    ..clock = instance.clock;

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

  /// What [onNotificationAction] needs to show it again, and [remindOf] to know it by.
  static String _payload(String title, String body, SetAlarm? alarm) => jsonEncode(<String, Object>{
        'title': title,
        'body': body,
        if (tr.isIndonesian || L10n.choice != LanguageChoice.phone) 'lang': tr.code,
        if (alarm != null) ...jsonOfAlarm(alarm),
      });

  /// Which alarms were set. Tests have a folder of their own, and a time.
  AlarmLog log = AlarmLog();
  DateTime Function() clock = DateTime.now;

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
      if (await _android?.requestNotificationsPermission() == true) await checkHeard();
    } catch (e) {
      debugPrint('[notifications] permission failed: $e');
    }
  }

  Future<void> show(Reminder r) async {
    await init();
    if (!_ready) return;
    final SetAlarm as = _alarmFor(r, exact: false);
    final String title = tr('Reminder');
    try {
      await _plugin.show(_numberOf(as), title, r.title, _reminder,
          payload: _payload(title, r.title, as));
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

  /// Have Android ring for [reminders], so that they come with the app closed as well: for the
  /// soonest [kMostAlarms] of those that are still to come. Whatever else was set is taken
  /// back. One that was put off stays for as long as its reminder is among these.
  ///
  /// The app does this, and the check in the background (background.dart). [asOf] is when
  /// the server was asked for what [reminders] are from; null: nobody knows. When somebody
  /// has heard from it since, nothing happens, and the answer is when that was.
  Future<DateTime?> remindOf(Iterable<Reminder> reminders, {required DateTime? asOf}) async {
    DateTime? since;
    await _inTurn('remindOf', () async {
      await init();
      if (!_ready) return;
      final int now = clock().millisecondsSinceEpoch;
      final (asOf: DateTime? last, set: List<SetAlarm> before) = await log.read();
      // Not one in the future: somebody has turned the clock back.
      if (last != null &&
          last.millisecondsSinceEpoch <= now &&
          (asOf == null || asOf.isBefore(last))) {
        since = last;
        return;
      }

      final AndroidScheduleMode mode = await _mode();
      final bool exact = mode == AndroidScheduleMode.exactAllowWhileIdle;
      final Map<int, SetAlarm> all = <int, SetAlarm>{};
      for (final Reminder r in reminders) {
        final SetAlarm a = _alarmFor(r, exact: exact);
        all.putIfAbsent(_numberOf(a), () => a);
      }
      SetAlarm? asked(SetAlarm a) => all.values
          .where((SetAlarm r) => r.of == a.of && (r.task == a.task || r.title == a.title))
          .firstOrNull;

      final Map<int, SetAlarm> wanted = <int, SetAlarm>{};
      final Set<(String, int)> said = <(String, int)>{};
      for (final SetAlarm a in all.values.toList()..sort(_byTime)) {
        if (wanted.length == kMostAlarms) break;
        // Once, when the server has a task already that this phone thinks is still to be
        // sent: it never got the answer.
        if (a.at > now && said.add((a.title, a.at))) wanted[_numberOf(a)] = a;
      }
      final Map<int, _Held> held = await _alarms();
      final List<SetAlarm> putOff = <SetAlarm>[
        for (final SetAlarm a in <SetAlarm>{
          ...before,
          for (final _Held h in held.values)
            if (h.alarm case final SetAlarm it) it,
        })
          if (a.at != a.of && a.at > now) a,
      ];
      for (final SetAlarm a in putOff) {
        if (asked(a) case final SetAlarm its) {
          wanted[_numberOf(a)] = (task: a.task, of: a.of, at: a.at, title: its.title, exact: exact);
        }
      }

      final Set<int> cancelled = <int>{};
      for (final _Held h in held.values) {
        final SetAlarm? a = h.alarm;
        if (a == null || wanted.containsKey(h.number)) continue;
        // Its time has come. Either it rings any moment, or Android holds it up, and then
        // whoever looks for due reminders shows it.
        if (a.at <= now && a.at > now - _stale && asked(a) != null) continue;
        await _plugin.cancel(h.number);
        cancelled.add(h.number);
      }
      for (final MapEntry<int, SetAlarm>(key: number, value: a) in wanted.entries) {
        final String title = tr('Reminder');
        final String payload = _payload(title, a.title, a);
        // Somebody who stops the app in the settings of Android takes its alarms along, and
        // Android does not say so. All of them once, then.
        if (!_handedOver || held[number]?.payload != payload) {
          await _schedule(number, title, a.title, a.at, mode, payload);
        }
      }
      _handedOver = true;
      await _writeDown(asOf, cancelled: cancelled, putOff: putOff);
    });
    return since;
  }

  static int _byTime(SetAlarm a, SetAlarm b) {
    final int by = a.at.compareTo(b.at);
    return by != 0 ? by : a.task.compareTo(b.task);
  }

  static SetAlarm _alarmFor(Reminder r, {required bool exact}) {
    final int at = r.at.millisecondsSinceEpoch;
    return (task: r.task, of: at, at: at, title: r.title, exact: exact);
  }

  /// The alarms that Android has, by number, but for the timer.
  Future<Map<int, _Held>> _alarms() async => <int, _Held>{
        for (final PendingNotificationRequest p in await _plugin.pendingNotificationRequests())
          if (p.id != _timerId) p.id: _Held(p),
      };

  /// Write down which alarms Android has, by what it says itself, and last of all: one that
  /// is written down and was never set would count as rung, and be lost.
  ///
  /// Those that have rung since yesterday stay. While Android keeps quiet they ring and
  /// nobody hears it, so then only those stay that were put off, which somebody must have
  /// heard. They stay also when they are not to ring any more, because their task was
  /// finished: that can be taken back.
  Future<void> _writeDown(
    DateTime? asOf, {
    Set<int> cancelled = const <int>{},
    List<SetAlarm> putOff = const <SetAlarm>[],
  }) async {
    final (asOf: DateTime? last, set: List<SetAlarm> before) = await log.read();
    final int now = clock().millisecondsSinceEpoch;
    final Map<int, _Held> held = await _alarms();
    final bool heard = await showsReminders();
    final Set<SetAlarm> set = <SetAlarm>{
      for (final _Held h in held.values)
        if (h.alarm case final SetAlarm a when heard || a.at != a.of) a,
      for (final SetAlarm a in <SetAlarm>{...before, ...putOff})
        if (!held.containsKey(_numberOf(a)) &&
            (a.at > now
                ? a.at != a.of
                : heard && a.at > now - _stale && !cancelled.contains(_numberOf(a))))
          a,
    };
    if (asOf?.millisecondsSinceEpoch != last?.millisecondsSinceEpoch ||
        !setEquals(set, before.toSet())) {
      await log.write(asOf: asOf, set: set);
    }
  }

  /// Look again whether the alarms will be heard. That can be allowed, or forbidden, long
  /// after they were set.
  Future<void> checkHeard() => _inTurn('checkHeard', () async {
        await init();
        if (_ready) await _writeDown((await log.read()).asOf);
      });

  /// The session is over: take back what is still to ring. Nothing here would hear of it
  /// when one of those tasks is finished. What was put off stays, and so does the timer.
  Future<void> stopReminding() => _inTurn('stopReminding', () async {
        for (final _Held h in (await _alarms()).values) {
          if (h.alarm case final SetAlarm a when a.at == a.of) await _plugin.cancel(h.number);
        }
        await _forgetAlarms();
      });

  Future<void> _forgetAlarms() async {
    _handedOver = false;
    final (asOf: DateTime? asOf, set: List<SetAlarm> set) = await log.read();
    if (asOf != null || set.isNotEmpty) await log.write(asOf: null, set: const <SetAlarm>[]);
  }

  /// Whether all alarms were set by this run of the app.
  bool _handedOver = false;

  /// After this the server does not count a reminder as due any more. In milliseconds.
  static const int _stale = 24 * 60 * 60 * 1000;

  /// Android refuses a time that is over, for instance. The others are not to suffer from
  /// that.
  Future<void> _schedule(int number, String title, String body, int at, AndroidScheduleMode mode,
      String payload) async {
    try {
      await _plugin.zonedSchedule(
        number,
        title,
        body,
        _notBefore(DateTime.fromMillisecondsSinceEpoch(at)),
        _reminder,
        payload: payload,
        androidScheduleMode: mode,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
      );
    } catch (e) {
      debugPrint('[notifications] no alarm at $at: $e');
    }
  }

  /// What became of the alarm for [r], and its number.
  ///
  /// A task that was made without a signal had another name then. It is known by its title.
  Future<(Alarm, int)> alarmOf(Reminder r) async {
    final SetAlarm asked = _alarmFor(r, exact: false);
    for (final SetAlarm a in (await log.read()).set) {
      if (a.of != asked.of || (a.task != asked.task && a.title != asked.title)) continue;
      final int number = _numberOf(a);
      try {
        final SetAlarm? held = (await _alarms())[number]?.alarm;
        // Put off after it had rung: that is another alarm. It can be too new for the log.
        if (a.at != a.of || (held != null && held.at != held.of)) return (Alarm.rang, number);
        if (held != null) return (Alarm.waiting, number);
        // With the leave to ring on the second Android takes the alarms back that need it.
        return (a.exact && !await ringsOnTime() ? Alarm.none : Alarm.rang, number);
      } catch (e) {
        debugPrint('[notifications] asking for alarms failed: $e');
        return (Alarm.none, number); // rather twice than never
      }
    }
    return (Alarm.none, _numberOf(asked));
  }

  /// Take back alarm [number].
  Future<void> dontRemind(int number) => _inTurn('dontRemind', () => _plugin.cancel(number));

  /// Ring notification [number] again in ten minutes, by Android itself. [was] is the alarm
  /// for it. Null: it is from an older version.
  Future<void> putOff(int number, String title, String body, SetAlarm? was) =>
      _inTurn('putOff', () async {
        await init();
        if (!_ready) return;
        final int at = clock().add(_later).millisecondsSinceEpoch;
        final AndroidScheduleMode mode = await _mode();
        final bool exact = mode == AndroidScheduleMode.exactAllowWhileIdle;
        final SetAlarm? now = was == null
            ? null
            : (task: was.task, of: was.of, at: at, title: was.title, exact: exact);
        await _schedule(number, title, body, at, mode, _payload(title, body, now));
      });

  /// Take back what is still in the shade, for it names the tasks of whoever
  /// has just signed out.
  Future<void> clear() {
    _set = null;
    return _inTurn('clear', () async {
      await _plugin.cancelAll();
      await _forgetAlarms();
    });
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
          _notBefore(end),
          _timer,
          androidScheduleMode: await _mode(),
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

  /// The plugin leaves out what is less than a second. Not before the time, then.
  static tz.TZDateTime _notBefore(DateTime time) => tz.TZDateTime.fromMillisecondsSinceEpoch(
      tz.UTC, (time.microsecondsSinceEpoch + 999999) ~/ 1000000 * 1000);

  Future<AndroidScheduleMode> _mode() async => await ringsOnTime()
      ? AndroidScheduleMode.exactAllowWhileIdle
      : AndroidScheduleMode.inexactAllowWhileIdle;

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

/// An alarm as Android has it.
class _Held {
  _Held(PendingNotificationRequest p)
      : number = p.id,
        payload = p.payload ?? '',
        alarm = _read(p.payload);

  final int number;
  final String payload;

  /// Null when an older version put it off, and did not say for what.
  final SetAlarm? alarm;

  static SetAlarm? _read(String? payload) {
    try {
      return setAlarmOf(jsonDecode(payload ?? ''));
    } on FormatException {
      return null;
    }
  }
}

int _numberOf(SetAlarm a) => notificationIdFor(a.task, a.of);

/// Stable, non-colliding notification id for the reminder of [task] at [of], in milliseconds.
/// By its time, and not by the id of the reminder: that stays the same when a repeating task
/// goes on to its next day.
int notificationIdFor(String task, int of) => '$task $of'.hashCode & 0x7fffffff;
