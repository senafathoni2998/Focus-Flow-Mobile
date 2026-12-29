import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/date_format.dart';
import '../../core/l10n.dart';
import '../../core/review.dart';
import '../../core/today.dart';
import '../../models/task.dart';
import '../../providers/dashboard_provider.dart';
import '../../providers/filter_provider.dart';
import '../../providers/habits_provider.dart';
import '../../providers/providers.dart';
import '../../providers/tasks_provider.dart';
import '../../providers/today_provider.dart';
import '../../providers/write_queue_provider.dart';
import '../../widgets/common.dart';
import '../../widgets/focus_today.dart';
import '../search/search_screen.dart';
import '../shell/shell_page.dart';
import '../tasks/quick_add_sheet.dart';
import '../tasks/task_actions.dart';
import '../tasks/task_editor_screen.dart';
import 'today_habits.dart';

/// Where the app opens: what there is to do today, and nothing else.
class TodayScreen extends ConsumerStatefulWidget {
  const TodayScreen({super.key});

  @override
  ConsumerState<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends ConsumerState<TodayScreen> {
  bool _showDone = false;

  Future<void> _refresh() => Future.wait(<Future<void>>[
        ref.read(tasksControllerProvider.notifier).refresh(),
        ref.read(habitsControllerProvider.notifier).refresh(),
        ref.read(dashboardControllerProvider.notifier).refresh(),
      ]);

  void _moveToToday(List<Task> overdue, DateTime today) {
    final TasksController tasks = ref.read(tasksControllerProvider.notifier);
    unawaited(announceChange(
      context,
      asOne(<TaskChange>[for (final Task t in overdue) tasks.move(t.id, today)]),
      overdue.length == 1
          ? tr('Moved "{title}" to today', {'title': overdue.single.title})
          : tr('Moved {n} tasks to today', {'n': overdue.length}),
    ));
  }

  void _nextSevenDays() {
    ref.read(taskFilterProvider.notifier).state = const TaskFilter(horizon: 'next7days');
    ref.read(shellTabProvider.notifier).state = ShellTab.tasks;
  }

  Widget _head(String title, int count, {Color? color, Widget? action}) => Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 4),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            runAlignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Semantics(
                header: true,
                child: Text.rich(
                  TextSpan(
                    text: title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                    children: [
                      TextSpan(
                          text: ' $count',
                          style: const TextStyle(fontWeight: FontWeight.w400)),
                    ],
                  ),
                  style: TextStyle(fontSize: 16, color: color),
                ),
              ),
              if (action != null) action,
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final DateTime today = ref.watch(todayProvider);
    final tasks = ref.watch(tasksControllerProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr.day(today)),
        actions: [
          SearchScreen.button(context),
          IconButton(
            tooltip: tr('Focus timer'),
            icon: const Icon(Icons.timer_outlined),
            onPressed: () => ShellPage.open(context, MorePage.focus),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        heroTag: 'add on today',
        onPressed: () => QuickAddSheet.show(context, from: QuickAddFrom.today),
        tooltip: tr('New task'),
        child: const Icon(Icons.add),
      ),
      body: tasks.when(
        skipError: tasks.hasValue,
        loading: () => const LoadingCenter(),
        error: (e, _) => ErrorRetry(
          message: e.toString(),
          onRetry: () => ref.read(tasksControllerProvider.notifier).load(),
        ),
        data: (_) => RefreshIndicator(onRefresh: _refresh, child: _body(today)),
      ),
    );
  }

  Widget _body(DateTime today) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<Task> all = ref.watch(allTasksProvider);
    final DayPlan plan = planFor(today, all);
    final Map<String, List<Task>> steps = ref.watch(subtasksByParentProvider);
    final pending = ref.watch(taskPendingStateProvider);
    final Map<String, String> lists = <String, String>{
      for (final l in ref.watch(allListsProvider)) l.id: l.name,
    };
    final int open = plan.overdue.length + plan.today.length;
    final int toDecide = undecided(all, today).length;
    final String time = Dates.minutes(plan.minutes);

    Widget row(Task t) {
      final List<Task> own = steps[t.id] ?? const <Task>[];
      // A repeating task finished without a signal has not moved to its next
      // day yet. Opening it again would not be taking that back.
      final bool rolling = t.isTerminal && t.isRecurring && pending[t.id] != null;
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: TaskRow(
          task: t,
          pending: pending[t.id],
          onTodayPage: true,
          listName: lists[t.listId],
          subtaskDone: own.where((Task s) => s.isCompleted).length,
          subtaskTotal: own.length,
          onTap: () => Navigator.of(context)
              .push(MaterialPageRoute<void>(builder: (_) => TaskEditorScreen(task: t))),
          onToggle: rolling ? null : () => toggleTask(context, ref, t),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Text(
            open == 0
                ? tr(plan.done.isNotEmpty ? 'All done for today.' : 'Nothing is due today.')
                : plan.minutes == 0
                    ? tr.count(open, '1 task', '{n} tasks')
                    : tr.count(open, '1 task, {time} planned', '{n} tasks, {time} planned',
                        {'time': time}),
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4),
          child: FocusToday(),
        ),
        if (plan.overdue.isNotEmpty) ...[
          _head(
            tr('Overdue'),
            plan.overdue.length,
            color: scheme.error,
            action: TextButton(
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: () => _moveToToday(plan.overdue, today),
              child: Text(tr(plan.overdue.length > 1 ? 'Move all to today' : 'Move to today')),
            ),
          ),
          for (final Task t in plan.overdue) row(t),
        ],
        if (plan.today.isNotEmpty) ...[
          _head(tr('Today'), plan.today.length),
          for (final Task t in plan.today) row(t),
        ],
        if (open == 0)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 4)),
              onPressed: _nextSevenDays,
              child: Text(tr('Add something with +, or look at the next 7 days.')),
            ),
          ),
        TodayHabits(today: today),
        if (toDecide > 0)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 4)),
              onPressed: () => ShellPage.open(context, MorePage.overview),
              child: Text(tr.count(toDecide, '1 task needs a decision: put off for too long.',
                  '{n} tasks need a decision: put off for too long.')),
            ),
          ),
        if (plan.done.isNotEmpty) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: Semantics(
              expanded: _showDone,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    foregroundColor: scheme.onSurfaceVariant),
                onPressed: () => setState(() => _showDone = !_showDone),
                icon: Icon(_showDone ? Icons.expand_less : Icons.expand_more),
                label: Text(tr('{n} done today', {'n': plan.done.length})),
              ),
            ),
          ),
          if (_showDone)
            for (final Task t in plan.done) row(t),
        ],
      ],
    );
  }
}
