import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants.dart';
import '../../core/date_format.dart';
import '../../models/habit.dart';
import '../../providers/filter_provider.dart';
import '../../providers/habits_provider.dart';
import '../../providers/today_provider.dart';
import '../../providers/write_queue_provider.dart';
import '../../widgets/common.dart';
import 'habit_amount.dart';
import 'habits_screen.dart';
import '../../core/l10n.dart';

/// One habit: its figures, and the last six weeks, where a day that was forgotten
/// can be filled in.
class HabitDetailScreen extends ConsumerStatefulWidget {
  const HabitDetailScreen({super.key, required this.habitId});
  final String habitId;

  @override
  ConsumerState<HabitDetailScreen> createState() => _HabitDetailScreenState();
}

class _HabitDetailScreenState extends ConsumerState<HabitDetailScreen> {
  /// The day whose amount is being set. Null is today, whichever day that is.
  DateTime? _chosen;

  /// A habit made offline gets another id when the server takes it in.
  Habit? _find(List<Habit> habits, Map<String, String> idMap) => habits
      .where((Habit h) => h.id == widget.habitId || h.id == idMap[widget.habitId])
      .firstOrNull;

  Future<void> _edit(Habit habit) async {
    final bool? archived = await Navigator.of(context).push(
      MaterialPageRoute<bool>(builder: (_) => HabitEditorScreen(habit: habit)),
    );
    // Deleted or archived there: nothing is left to show here.
    if (mounted &&
        (archived == true ||
            _find(ref.read(allHabitsProvider), ref.read(queueIdMapProvider)) == null)) {
      Navigator.of(context).pop();
    }
  }

  void _checkIn(Habit habit, DateTime day, int delta) => saveCheckIn(
      context,
      () => ref.read(habitsControllerProvider.notifier).checkIn(habit.id, delta: delta, day: day));

  @override
  Widget build(BuildContext context) {
    final Habit? habit = _find(ref.watch(allHabitsProvider), ref.watch(queueIdMapProvider));
    final DateTime today = ref.watch(todayProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Habit')),
        actions: [
          if (habit != null)
            IconButton(
              tooltip: tr('Edit habit'),
              onPressed: () => _edit(habit),
              icon: const Icon(Icons.edit_outlined),
            ),
        ],
      ),
      body: habit == null
          ? EmptyState(icon: Icons.local_fire_department_outlined, title: tr('Habit not found'))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: semanticColor(habit.color).withAlpha(38),
                      child: Text(habit.icon, style: const TextStyle(fontSize: 20)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(habit.name, style: Theme.of(context).textTheme.titleLarge),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                ..._figures(habit.stats),
                if (habit.recent != null) ..._history(habit, today),
              ],
            ),
    );
  }

  List<Widget> _figures(HabitStats s) {
    String streak(int n) =>
        tr(s.streakUnit == 'week' ? '{n}w' : '{n}d', <String, Object?>{'n': n});
    Widget figure(String label, String value) => Expanded(
          child: MergeSemantics(
            child: SoftCard(
              padding: const EdgeInsets.all(10),
              child: Column(
                children: [
                  Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
                ],
              ),
            ),
          ),
        );
    return [
      Row(children: [
        figure(tr('Streak'), streak(s.currentStreak)),
        const SizedBox(width: 8),
        figure(tr('Best'), streak(s.bestStreak)),
      ]),
      const SizedBox(height: 8),
      Row(children: [
        figure(tr('Total days'), '${s.totalDays}'),
        const SizedBox(width: 8),
        figure(tr('This month'), '${s.monthlyRate}%'),
      ]),
    ];
  }

  List<Widget> _history(Habit habit, DateTime today) {
    // Six whole weeks from a Sunday, as on the web. That is at most 42 days back,
    // which is what the server sends. Built from the date's parts, because not
    // every day has 24 hours.
    final DateTime start =
        DateTime(today.year, today.month, today.day - today.weekday % 7 - 35);
    DateTime at(int i) => DateTime(start.year, start.month, start.day + i);
    final DateTime chosen = _chosen ?? today;
    return [
      const SizedBox(height: 24),
      Text('${tr.date(start)} – ${tr.date(at(41))}',
          style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),
      // Each day says its weekday itself.
      ExcludeSemantics(
        child: Row(children: [
          for (int d = 0; d < 7; d++)
            Expanded(child: FittedBox(fit: BoxFit.scaleDown, child: Text(tr.weekdayChip(d)))),
        ]),
      ),
      for (int week = 0; week < 6; week++)
        Row(children: [
          for (int i = week * 7; i < week * 7 + 7; i++)
            Expanded(child: _day(habit, at(i), today, chosen: at(i) == chosen)),
        ]),
      if (habit.isAmount) ..._amountOf(habit, chosen),
    ];
  }

  Widget _day(Habit habit, DateTime day, DateTime today, {required bool chosen}) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final String key = Dates.ymd(day);
    final bool future = day.isAfter(today);
    final double amount = habit.recent![key] ?? 0;
    final double target = habit.isAmount ? habit.targetAmount ?? 1 : 1;
    final bool done = amount >= target;
    final bool scheduled = habit.isScheduledOn(day);

    final Color color = semanticColor(habit.color);
    final Color? fill = done
        ? color
        : amount > 0
            ? color.withAlpha(80)
            : scheduled && !future
                ? scheme.surfaceContainerHighest
                : null;
    final Color text = done
        ? (ThemeData.estimateBrightnessForColor(color) == Brightness.dark
            ? Colors.white
            : Colors.black)
        : future
            ? scheme.outlineVariant
            : scheduled
                ? scheme.onSurface
                : scheme.outline;

    final String label = <String>[
      tr.longDay(day),
      if (future)
        tr('not yet')
      else ...[
        tr(done ? 'done' : 'not done'),
        if (habit.isAmount)
          tr('{amount} of {target} {unit}', {
            'amount': tr.number(amount),
            'target': tr.number(target),
            'unit': habit.unit ?? '',
          }).trim(),
        if (!scheduled) tr('not scheduled'),
      ],
    ].join(', ');

    final VoidCallback? tap = future
        ? null
        : habit.isAmount
            ? () => setState(() => _chosen = day)
            // All of it, or a day with two check-ins would stay ticked.
            : () => _checkIn(habit, day, done ? -amount.ceil() : 1);

    return Semantics(
      label: label,
      button: !future,
      selected: habit.isAmount && chosen,
      onTap: tap,
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey<String>(key),
        onTap: tap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: Container(
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(8),
              border: habit.isAmount && chosen
                  ? Border.all(color: scheme.onSurface, width: 2)
                  : day == today
                      ? Border.all(color: scheme.primary, width: 2)
                      : null,
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('${day.day}', style: TextStyle(color: text)),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _amountOf(Habit habit, DateTime day) {
    final double amount = habit.recent![Dates.ymd(day)] ?? 0;
    return [
      const SizedBox(height: 16),
      Text(tr.longDay(day), textAlign: TextAlign.center),
      const SizedBox(height: 8),
      Row(
        children: [
          IconButton.filledTonal(
            tooltip: tr('Less'),
            onPressed: amount > 0 ? () => _checkIn(habit, day, -1) : null,
            icon: const Icon(Icons.remove),
          ),
          Expanded(
            child: Center(
              child: HabitAmount(
                '${tr.number(amount)} / ${tr.number(habit.targetAmount ?? 1)} ${habit.unit ?? ''}'
                    .trim(),
                habit: habit,
                amount: amount,
                day: day,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ),
          IconButton.filledTonal(
            tooltip: tr('More|amount'),
            onPressed: () => _checkIn(habit, day, 1),
            icon: const Icon(Icons.add),
          ),
        ],
      ),
    ];
  }
}
