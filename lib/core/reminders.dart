import '../models/task.dart';
import 'date_format.dart';
import 'notifications.dart';
import 'offline/queue_op.dart';
import 'offline/task_overlay.dart';
import 'recurrence.dart';

/// Have Android ring for the reminders of the tasks that the [server] gave at [asOf], with
/// what this phone has changed and is [waiting] to be sent over them. [ids] is what the
/// server calls the tasks that were made here.
///
/// Also what the server has [refused] counts, for the app goes on showing it. But then the
/// server goes by what it has itself, so its reminders ring as well.
///
/// The open app and the check in the background both come through here, and nothing in it
/// goes by what was there before. The answer is that of [NotificationService.remindOf].
Future<DateTime?> ringFor(
  List<Task> server, {
  required List<QueuedOp> waiting,
  required List<QueuedOp> refused,
  required Map<String, String> ids,
  required DateTime? asOf,
}) =>
    NotificationService.instance.remindOf(<Reminder>[
      for (final List<QueuedOp> ops in <List<QueuedOp>>[
        <QueuedOp>[...waiting, ...refused],
        if (refused.isNotEmpty) waiting,
      ])
        if (applyQueue(server, ops, ids) case final List<Task> here) ...<Reminder>[
          ...remindersOf(here),
          ...nextRemindersOf(server, here),
        ],
    ], asOf: asOf);

/// The reminders of [tasks] that are open, also those that have rung.
List<Reminder> remindersOf(Iterable<Task> tasks) => <Reminder>[
      for (final Task t in tasks)
        if (!t.isTerminal)
          for (final ReminderSummary r in t.reminders) (task: t.id, title: t.title, at: r.triggerAt),
    ];

/// The reminders for the next time of repeating tasks that were finished [here], and are
/// not yet on the [server]. It moves them when it hears of it, which only the open app
/// tells it. Without these a task that was finished in the evening, without a signal, did
/// not ring the next morning.
List<Reminder> nextRemindersOf(List<Task> server, List<Task> here) {
  final Set<String> over = <String>{for (final Task t in server) if (t.isTerminal) t.id};
  final List<Reminder> next = <Reminder>[];
  for (final Task t in here) {
    final RecurrenceSummary? rule = t.recurrence;
    final DateTime? due = t.dueDate;
    final DateTime? done = t.completedAt?.toLocal();
    if (!t.isCompleted || over.contains(t.id) || rule == null || due == null || done == null) {
      continue;
    }
    // Counted from the day it was finished, and not from today, or it is a day later every
    // day. What is ticked off at one at night belongs to the day that is just over, as
    // `completeTask` of the web has it.
    final DateTime day = Dates.startOfDay(done.subtract(const Duration(hours: 4)));
    final DateTime? date =
        nextOccurrence(rule, rule.anchorMode == 'completion' ? day : due, today: day)?.date;
    if (date == null) continue;
    for (final ReminderSummary r in t.reminders) {
      next.add((task: t.id, title: t.title, at: r.later(Dates.daysBetween(due, date)).triggerAt));
    }
  }
  return next;
}
