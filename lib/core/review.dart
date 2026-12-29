import 'dart:math';

import '../models/task.dart';
import 'date_format.dart';
import 'l10n.dart';

/// Tasks that need a decision and not another day: put off again and again and
/// late once more, late for a week, or without a day for a month. The rules of the web's
/// `reviewService.ts`, over what the phone holds.

/// From when on a task is asked about.
const int _often = 3;
const int _lateDays = 7;
const int _oldDays = 30;

class Undecided {
  const Undecided(this.task, this.why, this._weight);
  final Task task;
  final String why;
  final double _weight;
}

/// "9 days", "3 weeks", "2 months".
String _ago(int days) => days < 14
    ? tr('{n} days', {'n': days})
    : days < 60
        ? tr('{n} weeks', {'n': days ~/ 7})
        : tr('{n} months', {'n': days ~/ 30});

/// Those that have waited the longest first.
List<Undecided> undecided(List<Task> tasks, DateTime today) {
  final DateTime old = DateTime(today.year, today.month, today.day - _oldDays);
  final List<(int, Undecided)> found = <(int, Undecided)>[];
  for (final Task t in tasks) {
    // A series gets its next day by itself.
    if (t.parentTaskId != null || t.isRecurring || t.isTerminal) continue;
    final DateTime? start = t.startDate;
    if (start != null && Dates.daysBetween(today, start) > 0) continue;

    final DateTime? due = t.dueDate;
    final int late = due == null ? 0 : max(0, Dates.daysBetween(due, today));
    final bool forgotten = due == null &&
        (t.createdAt?.isBefore(old) ?? false) &&
        (t.updatedAt?.isBefore(old) ?? false);
    final bool putOff = t.postponed >= _often;
    // Late once more. With a day to come, the decision has been made.
    if (!(putOff && late > 0) && late < _lateDays && !forgotten) continue;

    final int age = t.createdAt == null ? 0 : Dates.daysBetween(t.createdAt!, today);
    final String why = <String>[
      if (putOff) tr('Put off {n} times', {'n': t.postponed}),
      if (late >= _lateDays)
        tr(putOff ? 'late for {time}' : 'Late for {time}', {'time': _ago(late)}),
      if (due == null && !putOff) tr('Here for {time} without a day', {'time': _ago(age)}),
    ].join(', ');
    final double weight = t.postponed * _lateDays + late + (due == null ? age / 4 : 0);
    found.add((found.length, Undecided(t, why, weight)));
  }
  found.sort(((int, Undecided) a, (int, Undecided) b) {
    final int by = b.$2._weight.compareTo(a.$2._weight);
    return by != 0 ? by : a.$1.compareTo(b.$1); // sort() is not stable
  });
  return <Undecided>[for (final (_, Undecided u) in found) u];
}
