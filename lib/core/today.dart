import '../models/task.dart';
import 'constants.dart';

/// What the Today page is made of. The rules of the web's `today.ts`.

class DayPlan {
  DayPlan(this.overdue, this.today, this.done);
  final List<Task> overdue;
  final List<Task> today;

  /// Finished on this day, the last one first.
  final List<Task> done;

  /// The estimates of all that is still to be done.
  int get minutes => <Task>[...overdue, ...today]
      .fold(0, (int sum, Task t) => sum + (t.timeEstimateMin ?? 0));
}

/// sort() of a list does not keep those that are equal as they were.
List<Task> _sorted(List<Task> tasks, int Function(Task a, Task b) by) {
  final List<(int, Task)> at = <(int, Task)>[
    for (int i = 0; i < tasks.length; i++) (i, tasks[i]),
  ]..sort(((int, Task) a, (int, Task) b) {
      final int c = by(a.$2, b.$2);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return <Task>[for (final (_, Task t) in at) t];
}

/// [day] is a local midnight.
DayPlan planFor(DateTime day, List<Task> tasks) {
  final DateTime end = DateTime(day.year, day.month, day.day + 1);
  bool that(DateTime at) => !at.isBefore(day) && at.isBefore(end);

  final List<Task> top = tasks.where((Task t) => t.parentTaskId == null).toList();
  // In the order they were put in, and the urgent ones first.
  const int last = 1 << 52;
  int rank(Task t) => t.priorityRank ?? priorityRankOf(t.priority);
  final List<Task> open = _sorted(
    _sorted(top.where((Task t) => t.dueDate != null && !t.isTerminal).toList(),
        (Task a, Task b) => (a.order ?? last).compareTo(b.order ?? last)),
    (Task a, Task b) => rank(b).compareTo(rank(a)),
  );

  return DayPlan(
    _sorted(open.where((Task t) => t.dueDate!.isBefore(day)).toList(),
        (Task a, Task b) => a.dueDate!.compareTo(b.dueDate!)),
    open.where((Task t) => that(t.dueDate!)).toList(),
    _sorted(
        top
            .where((Task t) => t.isCompleted && t.completedAt != null && that(t.completedAt!))
            .toList(),
        (Task a, Task b) => b.completedAt!.compareTo(a.completedAt!)),
  );
}
