import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/notifications.dart';
import '../models/reminder.dart';
import 'auth_provider.dart';
import 'providers.dart';
import 'server_pull.dart';
import 'today_provider.dart';

/// Polls `/reminders/due` while the app is in the foreground, shows what Android could not
/// ring for, and marks them all dispatched, so that no other device shows them again.
///
/// Most have rung by then: Android does that by itself, for each that this phone knew of
/// (`reminder_alarms.dart`). What is left was set on the web just now.
///
/// This mirrors the web app's in-app dispatcher. The server already caps the
/// query at 5 rows within the last 24 hours, so a phone that has been closed for
/// a fortnight gets the recent handful rather than a wall of stale alerts.
///
/// Only runs while authenticated: polling with no session would just burn
/// battery on 401s.
class ReminderPoller {
  ReminderPoller(this._ref) {
    _ref.listen<AuthState>(
      authControllerProvider,
      (_, next) => next.isAuthenticated ? start() : stop(),
      fireImmediately: true,
    );
  }

  static const _interval = Duration(minutes: 1);

  /// How long Android has to ring by itself. Without leave to do it on the second it takes
  /// its time.
  static const _patience = Duration(seconds: 90);

  final Ref _ref;
  Timer? _timer;
  bool _inFlight = false;

  /// By its time as well: the server moves a reminder, id and all, when a repeating
  /// task is done or when it is put off on the web.
  final Set<(String, DateTime)> _shown = {};

  void start() {
    if (_timer != null) return;
    unawaited(NotificationService.instance.init());
    _timer = Timer.periodic(_interval, (_) => unawaited(_poll()));
    unawaited(_poll());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _shown.clear();
  }

  Future<void> _poll() async {
    // A slow request must not stack up behind the next tick.
    if (_inFlight) return;
    _inFlight = true;
    // Another one after signing out and in. What was found for the account before
    // is not for the eyes of this one.
    final Timer? session = _timer;
    try {
      final NotificationService phone = NotificationService.instance;
      await phone.checkHeard();
      final repo = _ref.read(reminderRepositoryProvider);
      final due = await repo.due();
      if (due.isEmpty || _timer != session) return;

      bool unheardOf = false;
      final List<DueReminder> fresh = <DueReminder>[];
      for (final DueReminder r in due) {
        if (_shown.contains((r.id, r.triggerAt))) continue;
        final (Alarm alarm, _) = await phone.alarmOf(_reminder(r));
        unheardOf |= alarm == Alarm.none;
        final Duration late = _ref.read(clockProvider)().difference(r.triggerAt);
        if (alarm != Alarm.waiting || late >= _patience) fresh.add(r);
      }
      if (fresh.isEmpty) return;
      // Claimed by a phone that keeps quiet, it would be shown nowhere. Not looked at any
      // sooner: the request above is also how the app learns that it has a signal again.
      if (!await phone.showsReminders()) return;
      if (_timer != session) return;

      // Claim them server-side FIRST. If the notification then fails to render,
      // a silent miss beats the alternative: marking after showing means a crash
      // in between replays the same alert on every future poll.
      await repo.dispatch(fresh.map((r) => r.id).toList());

      for (final DueReminder r in fresh) {
        if (_timer != session) return;
        _shown.add((r.id, r.triggerAt));
        // Asked again: Android can have rung while the server was told.
        final (Alarm alarm, int number) = await phone.alarmOf(_reminder(r));
        if (alarm == Alarm.rang) continue;
        if (alarm == Alarm.waiting) await phone.dontRemind(number);
        await phone.show(_reminder(r));
      }
      // Set on the web just now, then. This phone goes by a list that does not have it, and
      // would take it back when it is put off.
      if (unheardOf && _timer == session) await _ref.read(serverPullProvider).pull();
    } catch (e) {
      debugPrint('[reminders] poll failed: $e');
      // Transient — the next tick retries, also what it could not claim.
    } finally {
      _inFlight = false;
    }
  }

  static Reminder _reminder(DueReminder r) => (task: r.taskId, title: r.taskTitle, at: r.triggerAt);

  void dispose() => stop();
}

final reminderPollerProvider = Provider<ReminderPoller>((ref) {
  final poller = ReminderPoller(ref);
  ref.onDispose(poller.dispose);
  return poller;
});
