import 'dart:math';

import '../models/task.dart';
import 'constants.dart';
import 'horizons.dart';

/// A week as time: what is planned on each day, and what there is room for. The
/// rules of the web's `week.ts`. Days are local midnights.

class PlannedDay {
  PlannedDay(this.day, this.tasks, this.again, this.room);
  final DateTime day;
  final List<Task> tasks;

  /// Repeating tasks that will be due again on this day.
  final List<Task> again;

  /// What there is time for, in minutes.
  final int room;

  /// What all of those take, as far as anybody has said.
  int get minutes =>
      <Task>[...tasks, ...again].fold(0, (int all, Task t) => all + (timeLeft(t) ?? 0));
}

class Week {
  Week(this.days, this.waiting);
  final List<PlannedDay> days;

  /// Tasks without a day.
  final List<Task> waiting;
}

/// A task, and the day it goes to. Null: to none.
typedef Move = ({Task task, DateTime? to});

/// Minutes that it still takes. Null: nobody has said.
int? timeLeft(Task task) {
  final int? all = task.timeEstimateMin;
  if (all == null) return null;
  // The time spent on a repeating task is that of all the times before.
  return task.isRecurring ? all : max(0, all - task.actualMin);
}

/// Between these hours there is time for tasks.
const int _morning = 8;
const int _night = 22;

/// How much of the [minutes] for a day is left of today, after [done] of them. A
/// guess: whoever has four hours a day for tasks does not have them any more at
/// nine at night.
int leftToday(int minutes, DateTime now, int done) {
  final double hour = now.hour + now.minute / 60;
  final double share = ((_night - hour) / (_night - _morning)).clamp(0, 1);
  return max(0, (min((minutes - done).toDouble(), minutes * share) / 15).ceil() * 15);
}

/// By priority, and among those of one the order they were put in.
List<Task> _byWeight(List<Task> tasks) {
  int rank(Task t) => t.priorityRank ?? priorityRankOf(t.priority);
  const int last = 1 << 52;
  final List<(int, Task)> at = <(int, Task)>[
    for (int i = 0; i < tasks.length; i++) (i, tasks[i]),
  ]..sort(((int, Task) a, (int, Task) b) {
      int by = rank(b.$2).compareTo(rank(a.$2));
      if (by == 0) by = (a.$2.order ?? last).compareTo(b.$2.order ?? last);
      return by == 0 ? a.$1.compareTo(b.$1) : by; // sort() is not stable
    });
  return <Task>[for (final (_, Task t) in at) t];
}

/// The week from [from] on. [tasks] are those still to be done, [later] the days
/// after its own on which a repeating one will be due, by its id.
Week planWeek({
  required DateTime from,
  required DateTime today,
  required List<Task> tasks,
  required List<int> dayMinutes,
  required int leftToday,
  Map<String, List<DateTime>> later = const <String, List<DateTime>>{},
}) {
  final List<Task> open = _byWeight(tasks);
  // Late: it is today that it has to be done.
  DateTime dayOf(Task t) {
    final DateTime due = DateTime(t.dueDate!.year, t.dueDate!.month, t.dueDate!.day);
    return due.isBefore(today) ? today : due;
  }

  final List<Task> dated = open.where((Task t) => t.dueDate != null).toList();
  return Week(
    <PlannedDay>[
      for (int i = 0; i < 7; i++)
        if (DateTime(from.year, from.month, from.day + i) case final DateTime day)
          PlannedDay(
            day,
            dated.where((Task t) => dayOf(t) == day).toList(),
            dated
                .where((Task t) =>
                    (later[t.id]?.contains(day) ?? false) && dayOf(t).isBefore(day))
                .toList(),
            day == today ? leftToday : dayMinutes[day.weekday % 7],
          ),
    ],
    open.where((Task t) => t.dueDate == null).toList(),
  );
}

/// Somebody put it on that day for a reason, as far as can be told.
bool _stays(Task t) =>
    t.isRecurring || t.priority == 'high' || t.status == 'in-progress' || t.reminders.isNotEmpty;

/// What to move so that every day has room for what is on it: from a day that is
/// too full what matters least, to the next one where it fits. Then whatever has no
/// day gets one, what matters most first.
List<Move> arrange(Week week) {
  final List<PlannedDay> days = week.days;
  final List<int> free = <int>[for (final PlannedDay d in days) d.room - d.minutes];
  final List<Move> moves = <Move>[];

  // To the first day from `first` on that has room for it, and on which it can start.
  bool place(Task task, int first) {
    final int minutes = timeLeft(task) ?? 0;
    if (minutes == 0) return false;
    for (int i = first; i < days.length; i++) {
      if (free[i] < minutes || startsLater(task, days[i].day)) continue;
      free[i] -= minutes;
      moves.add((task: task, to: days[i].day));
      return true;
    }
    return false;
  }

  int rank(Task t) => kTaskPriorities.indexOf(t.priority);
  for (int i = 0; i < days.length; i++) {
    // Of the same priority the longest goes first, and then as they are listed.
    final List<Task> own = days[i].tasks;
    final List<Task> movable = own.where((Task t) => !_stays(t)).toList()
      ..sort((Task a, Task b) {
        int by = rank(a).compareTo(rank(b));
        if (by == 0) by = (timeLeft(b) ?? 0).compareTo(timeLeft(a) ?? 0);
        return by != 0 ? by : own.indexOf(a).compareTo(own.indexOf(b));
      });
    for (final Task task in movable) {
      if (free[i] >= 0) break;
      if (place(task, i + 1)) free[i] += timeLeft(task)!;
    }
  }
  for (final Task task in week.waiting) {
    place(task, 0);
  }
  return moves;
}
