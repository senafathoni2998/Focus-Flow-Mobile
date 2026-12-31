import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/date_format.dart';
import '../../core/recurrence.dart';
import '../../core/theme.dart';
import '../../core/week.dart';
import '../../models/task.dart';
import '../../providers/dashboard_provider.dart';
import '../../providers/filter_provider.dart';
import '../../providers/session_provider.dart';
import '../../providers/tasks_provider.dart';
import '../../providers/today_provider.dart';
import '../../providers/write_queue_provider.dart';
import '../../widgets/common.dart';
import 'task_actions.dart';
import '../../core/l10n.dart';

/// Weeks ahead, as on the web.
const int _weeks = 4;

String _shortDay(DateTime day) => tr.day(day);

/// The next seven days as time: what is planned, what there is room for, and what
/// has no day yet. All of the tasks, whatever the list shows.
class WeekView extends ConsumerStatefulWidget {
  const WeekView({super.key, required this.onTap, required this.onToggle});
  final void Function(Task) onTap;
  final void Function(Task) onToggle;

  @override
  ConsumerState<WeekView> createState() => _WeekViewState();
}

class _WeekViewState extends ConsumerState<WeekView> {
  int _on = 0;

  /// What "Arrange" has just moved: where to, and what to say about where from.
  Map<String, (DateTime, String)> _moved = <String, (DateTime, String)>{};

  /// Today's minutes that are used up: focus, or the estimate of what was finished
  /// without it.
  int _done(List<Task> tasks, DateTime today) {
    final int focus = ref
            .watch(dashboardControllerProvider)
            .valueOrNull
            ?.focusToday(Dates.ymd(today)) ??
        0;
    return tasks
        .where((Task t) =>
            t.isCompleted &&
            t.actualMin == 0 &&
            t.completedAt != null &&
            Dates.daysBetween(today, t.completedAt!) == 0)
        .fold(focus, (int sum, Task t) => sum + (t.timeEstimateMin ?? 0));
  }

  void _arrange(Week week, DateTime today) {
    final List<Move> moves = arrange(week);
    if (moves.isEmpty) {
      // A second tap right after the first is not to take the place of its Undo.
      if (_moved.isNotEmpty) return;
      showInfo(
          context,
          tr(week.days.any((PlannedDay d) => d.minutes > d.room)
              ? 'Nothing could be moved. What is there has to stay, or fits on no other day.'
              : week.waiting.any((Task t) => timeLeft(t) == null)
                  ? 'Every day has room. A task without a day gets one once it says how long it takes.'
                  : 'Every day has room for what is on it.'));
      return;
    }
    final TasksController tasks = ref.read(tasksControllerProvider.notifier);
    final List<TaskChange> changes = <TaskChange>[
      for (final Move m in moves) tasks.move(m.task.id, m.to),
    ];
    setState(() {
      _moved = <String, (DateTime, String)>{
        for (final Move m in moves)
          m.task.id: (
            m.to!,
            switch (m.task.dueDate) {
              null => tr('had no day'),
              final DateTime was =>
                tr('was {day}', {'day': _shortDay(was.isBefore(today) ? today : was)}),
            },
          ),
      };
    });
    unawaited(announceChange(
      context,
      asOne(changes, undoing: () {
        if (mounted) setState(() => _moved = <String, (DateTime, String)>{});
      }),
      moves.length == 1
          ? tr('Moved "{title}"', {'title': named(moves.single.task.title)})
          : tr('Moved {n} tasks', {'n': moves.length}),
    ));
  }

  Widget _card(Task task, DateTime today) {
    final int? left = timeLeft(task);
    final (DateTime, String)? moved = _moved[task.id];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TaskRow(
        task: task,
        pending: ref.watch(taskPendingStateProvider)[task.id],
        note: <String>[
          left == null
              ? tr('No time yet')
              : left < task.timeEstimateMin!
                  ? tr('{time} left', {'time': Dates.minutes(left)})
                  : Dates.minutes(left),
          // Only while it is where it was put.
          if (moved != null && task.dueDate == moved.$1) moved.$2,
        ].join(' · '),
        onTap: () => widget.onTap(task),
        onToggle: () => widget.onToggle(task),
      ),
    );
  }

  /// A repeating task on a day on which it will be due again. There is nothing to
  /// move yet.
  Widget _again(Task task) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final int? minutes = timeLeft(task);
    final TextStyle light = TextStyle(fontSize: 13, color: scheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        type: MaterialType.transparency,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: scheme.outlineVariant),
        ),
        child: InkWell(
          onTap: () => widget.onTap(task),
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(
              children: [
                Expanded(child: Text(task.title, style: light)),
                const SizedBox(width: 8),
                Text(minutes == null || minutes == 0 ? tr('Repeats') : Dates.minutes(minutes),
                    style: light),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _head(PlannedDay d, DateTime today) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool now = d.day == today;
    final int over = d.minutes - d.room;
    final String full = over > 0
        ? tr('{time} too much', {'time': Dates.minutes(over)})
        : d.room == 0
            ? tr(now ? 'The day is over' : 'Day off')
            : d.minutes == 0
                ? tr(now ? '{time} left' : '{time} free', {'time': Dates.minutes(d.room)})
                : tr(now ? '{time} of {room} left' : '{time} of {room}',
                    {'time': Dates.minutes(d.minutes), 'room': Dates.minutes(d.room)});
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(now ? tr('Today') : tr.shortWeekday(d.day),
                    style: TextStyle(color: now ? scheme.primary : scheme.onSurfaceVariant)),
                Text(tr.date(d.day),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
          Text(full,
              style: TextStyle(
                  fontSize: 12,
                  color: over > 0 ? scheme.error : scheme.onSurfaceVariant,
                  fontWeight: over > 0 ? FontWeight.w600 : null)),
          const SizedBox(height: 4),
          ExcludeSemantics(
            child: LinearProgressIndicator(
              value: d.room > 0
                  ? (d.minutes / d.room).clamp(0.0, 1.0)
                  : (d.minutes > 0 ? 1.0 : 0.0),
              minHeight: 4,
              color: over > 0 ? scheme.error : null,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final DateTime today = ref.watch(todayProvider);
    final List<Task> all = ref.watch(allTasksProvider);
    final List<Task> open =
        all.where((Task t) => t.parentTaskId == null && !t.isTerminal).toList();
    final List<int> hours = ref.watch(focusSettingsProvider).dayMinutes;
    final DateTime until = DateTime(today.year, today.month, today.day + 7 * _weeks);
    final DateTime now = ref.watch(clockProvider)();
    final Week week = planWeek(
      from: DateTime(today.year, today.month, today.day + 7 * _on),
      today: today,
      tasks: open,
      dayMinutes: hours,
      leftToday: leftToday(hours[today.weekday % 7], now, _done(all, today)),
      later: <String, List<DateTime>>{
        for (final Task t in open)
          if (t.recurrence != null && t.dueDate != null)
            t.id: laterOccurrences(t.recurrence!, t.dueDate!, until, today: Dates.dayDone(now)),
      },
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
      children: [
        Row(
          children: [
            IconButton(
              tooltip: tr('Earlier week'),
              onPressed: _on == 0 ? null : () => setState(() => _on--),
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: Text(
                tr('{from} to {to}',
                    {'from': tr.date(week.days.first.day), 'to': tr.date(week.days.last.day)}),
                textAlign: TextAlign.center,
              ),
            ),
            IconButton(
              tooltip: tr('Later week'),
              onPressed: _on == _weeks - 1 ? null : () => setState(() => _on++),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.tonalIcon(
            style: AppTheme.tonal(context).copyWith(
                minimumSize: const WidgetStatePropertyAll<Size>(Size(0, 48))),
            onPressed: () => _arrange(week, today),
            icon: const Icon(Icons.auto_fix_high),
            label: Text(tr('Arrange')),
          ),
        ),
        for (final PlannedDay d in week.days) ...[
          _head(d, today),
          for (final Task t in d.tasks) _card(t, today),
          for (final Task t in d.again) _again(t),
        ],
        const SizedBox(height: 16),
        Semantics(
          header: true,
          child: Text('${tr('Without a day')} ${week.waiting.length}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        ),
        const SizedBox(height: 8),
        for (final Task t in week.waiting) _card(t, today),
      ],
    );
  }
}
