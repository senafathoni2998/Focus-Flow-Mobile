import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants.dart';
import '../../core/l10n.dart';
import '../../core/offline/task_overlay.dart' show PendingState;
import '../../core/theme.dart';
import '../../models/habit.dart';
import '../../providers/filter_provider.dart';
import '../../providers/habits_provider.dart';
import '../../providers/write_queue_provider.dart';
import '../habits/habit_amount.dart';
import '../habits/habit_detail_screen.dart';
import '../habits/habits_screen.dart';

/// The habits of the day, to be ticked off where they are.
class TodayHabits extends ConsumerWidget {
  const TodayHabits({super.key, required this.today});
  final DateTime today;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<Habit> due =
        ref.watch(allHabitsProvider).where((Habit h) => h.isScheduledOn(today)).toList();
    if (due.isEmpty) return const SizedBox.shrink();
    final pending = ref.watch(habitPendingStateProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 8),
          child: Semantics(
            header: true,
            child: Text(tr('Habits'),
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
        ),
        Material(
          color: scheme.surfaceContainerLowest,
          shape: AppTheme.card(scheme),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (final Habit h in due) ...[
                if (h != due.first) const Divider(height: 1),
                _HabitRow(habit: h, today: today, pending: pending[h.id]),
              ],
            ],
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

class _HabitRow extends ConsumerWidget {
  const _HabitRow({required this.habit, required this.today, this.pending});
  final Habit habit;
  final DateTime today;
  final PendingState? pending;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final HabitStats s = habit.stats;
    final Color color = semanticColor(habit.color);
    void checkIn(int delta) => saveCheckIn(context,
        () => ref.read(habitsControllerProvider.notifier).checkIn(habit.id, delta: delta, day: today));

    return InkWell(
      onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => HabitDetailScreen(habitId: habit.id))),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(
          children: [
            ExcludeSemantics(child: Text(habit.icon, style: const TextStyle(fontSize: 20))),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(habit.name, style: const TextStyle(fontWeight: FontWeight.w500)),
                  Wrap(
                    spacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (habit.isAmount)
                        HabitAmount(
                          '${tr.number(s.todayAmount)}/${tr.number(habit.targetAmount ?? 1)} ${habit.unit ?? ''}'
                              .trim(),
                          habit: habit,
                          amount: s.todayAmount,
                          day: today,
                        ),
                      if (habit.frequencyType == 'weekly')
                        Text(
                            tr('{done}/{target} this week',
                                {'done': s.weeklyProgress, 'target': habit.weeklyTarget}),
                            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ],
              ),
            ),
            if (pending != null)
              Icon(
                pending == PendingState.failed ? Icons.error_outline : Icons.cloud_queue,
                size: 14,
                color: pending == PendingState.failed ? scheme.error : scheme.outline,
                semanticLabel: tr(pending == PendingState.failed ? 'Not saved' : 'Not sent yet'),
              ),
            if (habit.isAmount) ...[
              // A button that is off lets the tap through to the row, which
              // would open the habit.
              GestureDetector(
                onTap: () {},
                excludeFromSemantics: true,
                child: IconButton(
                  tooltip: tr('Decrease {name}', {'name': habit.name}),
                  onPressed: s.todayAmount <= 0 ? null : () => checkIn(-1),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
              ),
              IconButton(
                tooltip: tr('Increase {name}', {'name': habit.name}),
                onPressed: () => checkIn(1),
                icon: Icon(Icons.add_circle, color: color),
              ),
            ] else
              IconButton(
                tooltip: tr(s.todayDone ? 'Undo today: {name}' : 'Mark done today: {name}',
                    {'name': habit.name}),
                iconSize: 32,
                isSelected: s.todayDone,
                // All of it, or a day with two check-ins would stay ticked.
                onPressed: () => checkIn(
                    s.todayDone ? (s.todayAmount > 0 ? -s.todayAmount.ceil() : -1) : 1),
                icon: Icon(
                  s.todayDone ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: s.todayDone ? color : scheme.outline,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
