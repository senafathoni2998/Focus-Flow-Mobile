import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/date_format.dart';
import '../../core/theme.dart';
import '../../core/offline/queue_flusher.dart';
import '../../core/offline/task_overlay.dart' show PendingState;
import '../../models/task.dart';
import '../../providers/filter_provider.dart';
import '../../providers/tasks_provider.dart';
import '../../providers/today_provider.dart';
import '../../widgets/common.dart';
import 'task_card.dart';
import '../../core/l10n.dart';

/// At the end of a list: how many are left out because they cannot start yet.
class LaterLine extends ConsumerWidget {
  const LaterLine(this.count, {super.key});
  final int count;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool shown = ref.watch(showLaterProvider);
    return TextButton(
      onPressed: () => ref.read(showLaterProvider.notifier).state = !shown,
      child: Text(tr(shown ? "Hide {n} that can't start yet" : "Show {n} that can't start yet",
          {'n': count})),
    );
  }
}

/// Tick a task off, or open it again. A tick can be taken back for a moment.
Future<void> toggleTask(BuildContext context, WidgetRef ref, Task task) async {
  final TasksController tasks = ref.read(tasksControllerProvider.notifier);
  if (!task.isTerminal) {
    return announceChange(
        context, tasks.finish(task.id), tr('Finished "{title}"', {'title': named(task.title)}));
  }
  try {
    final SubmitOutcome outcome = await tasks.update(task.id, {'status': 'todo'});
    if (outcome == SubmitOutcome.deferred && context.mounted) showOfflineSaved(context);
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

/// Several changes as one, with one way back. [undoing] is told first.
TaskChange asOne(List<TaskChange> changes, {VoidCallback? undoing}) => TaskChange(
      Future.wait(changes.map((TaskChange c) => c.done)).then((List<Changed> done) => (
            outcome: done.any((Changed c) => c.outcome == SubmitOutcome.deferred)
                ? SubmitOutcome.deferred
                : SubmitOutcome.sent,
            recurred: false,
            canUndo: done.every((Changed c) => c.canUndo),
          )),
      () async {
        undoing?.call();
        for (final TaskChange c in changes.reversed) {
          await c.undo();
        }
      },
    );

/// Counts the snack bars, so that a late answer about one task does not take the
/// place of what is said about the next.
int _announced = 0;

/// Say what was done, with a way back for eight seconds.
///
/// Holds on to the messenger, because the screen this was called from may be gone
/// by the time the answer is here.
Future<void> announceChange(BuildContext context, TaskChange change, String said) async {
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  final Color error = Theme.of(context).colorScheme.error;
  final int mine = ++_announced;
  bool dismissed = false;

  void show(String text, {bool undo = true, Color? color}) {
    messenger.clearSnackBars();
    final bar = messenger.showSnackBar(SnackBar(
      content: Text(text),
      duration: const Duration(seconds: 8),
      // Or one with a button stays until it is pressed.
      persist: false,
      behavior: SnackBarBehavior.floating,
      // It is drawn by the Scaffold around the screen, which does not know of the
      // button to add a task in that corner.
      margin: const EdgeInsets.fromLTRB(12, 0, 84, 16),
      backgroundColor: color,
      action: !undo
          ? null
          : SnackBarAction(
              label: tr('Undo'),
              onPressed: () async {
                try {
                  await change.undo();
                } catch (e) {
                  messenger.showSnackBar(SnackBar(content: Text(tr.said('$e')), backgroundColor: error));
                }
              },
            ),
    ));
    unawaited(bar.closed.then((SnackBarClosedReason why) {
      if (why == SnackBarClosedReason.action || why == SnackBarClosedReason.swipe) {
        dismissed = true;
      }
    }));
  }

  show(said);
  try {
    final Changed done = await change.done;
    if (mine != _announced || dismissed) return;
    if (done.recurred) {
      show(tr('Recurring task moved to its next date'), undo: done.canUndo);
    } else if (!done.canUndo) {
      show(said, undo: false);
    }
  } catch (e) {
    show(tr.said('$e'), undo: false, color: error);
  }
}

/// Put a habit or a goal in the archive, and say so. [away] is under way, and [back]
/// brings it back.
void announceArchived(BuildContext context, String name, Future<SubmitOutcome> away,
        Future<SubmitOutcome> Function() back) =>
    unawaited(announceChange(
      context,
      TaskChange(
        away.then((SubmitOutcome o) => (outcome: o, recurred: false, canUndo: true)),
        back,
      ),
      tr('Archived "{name}"', {'name': named(name)}),
    ));

/// A task card that can be swiped: right to finish, left to another day. Holding it
/// offers the same and delete, as do its actions for a screen reader.
class TaskRow extends ConsumerWidget {
  const TaskRow({
    super.key,
    required this.task,
    required this.onTap,
    required this.onToggle,
    this.pending,
    this.note,
    this.subtaskDone = 0,
    this.subtaskTotal = 0,
    this.onTodayPage = false,
    this.listName,
  });

  final Task task;
  final VoidCallback onTap;

  /// Null: it cannot be ticked just now.
  final VoidCallback? onToggle;

  /// As the Today page shows it: no date on what is due today, what it takes and
  /// which list it is on, and a button for another day, as on the web.
  final bool onTodayPage;
  final String? listName;
  final PendingState? pending;
  final String? note;
  final int subtaskDone;
  final int subtaskTotal;

  void _finish(BuildContext context, WidgetRef ref) => unawaited(announceChange(context,
      ref.read(tasksControllerProvider.notifier).finish(task.id),
      tr('Finished "{title}"', {'title': named(task.title)})));

  void _delete(BuildContext context, WidgetRef ref) => unawaited(announceChange(context,
      ref.read(tasksControllerProvider.notifier).remove(task.id),
      tr('Deleted "{title}"', {'title': named(task.title)})));

  /// The days it can go to, and with [all] the rest of what can be done with it.
  Future<void> _menu(BuildContext context, WidgetRef ref, {required bool all}) async {
    final DateTime today = ref.read(todayProvider);
    final _Choice? choice = await _ask(context, task, all: all);
    if (choice == null || !context.mounted) return;
    if (choice == _Choice.finish) return _finish(context, ref);
    if (choice == _Choice.delete) return _delete(context, ref);
    final ({DateTime? to})? day = await _day(context, task, choice, today);
    if (day == null || !context.mounted) return;
    final DateTime? to = day.to;
    unawaited(announceChange(
      context,
      ref.read(tasksControllerProvider.notifier).move(task.id, to),
      to == null
          ? tr('Took the date off "{title}"', {'title': named(task.title)})
          : tr('Moved "{title}" to {day}',
              {'title': named(task.title), 'day': Dates.relativeDay(to, today, inSentence: true)}),
    ));
  }

  Widget _behind(Color color, Color ink, IconData icon, Alignment side) => Container(
        alignment: side,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(12)),
        child: Icon(icon, color: ink),
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppColors colors = AppColors.of(context);
    final DateTime today = ref.watch(todayProvider);
    return Dismissible(
      key: ValueKey<String>('swipe-${task.id}'),
      direction: task.isTerminal ? DismissDirection.endToStart : DismissDirection.horizontal,
      background: _behind(colors.success, colors.onSuccess, Icons.check, Alignment.centerLeft),
      secondaryBackground:
          _behind(colors.fill, colors.onFill, Icons.event, Alignment.centerRight),
      // Never dismissed: the card goes, or stays, as the task does.
      confirmDismiss: (DismissDirection way) async {
        if (way == DismissDirection.startToEnd) {
          _finish(context, ref);
        } else {
          unawaited(_menu(context, ref, all: false));
        }
        return false;
      },
      child: Semantics(
        customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
          if (!task.isTerminal)
            CustomSemanticsAction(label: tr('Finish')): () => _finish(context, ref),
          CustomSemanticsAction(label: tr('Move to another day')): () =>
              unawaited(_menu(context, ref, all: false)),
          CustomSemanticsAction(label: tr('Delete')): () => _delete(context, ref),
        },
        child: TaskCard(
          task: task,
          pending: pending,
          note: note,
          subtaskDone: subtaskDone,
          subtaskTotal: subtaskTotal,
          today: today,
          onTodayPage: onTodayPage,
          listName: listName,
          trailing: !onTodayPage || task.isTerminal
              ? null
              : IconButton(
                  tooltip: tr('Move "{title}"', {'title': task.title}),
                  onPressed: () => unawaited(_menu(context, ref, all: false)),
                  icon: Icon(Icons.event_outlined,
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
          onTap: onTap,
          onToggle: onToggle,
          onLongPress: () => unawaited(_menu(context, ref, all: true)),
        ),
      ),
    );
  }
}

enum _Choice { finish, tomorrow, nextWeek, pick, none, delete }

Future<_Choice?> _ask(BuildContext context, Task task, {required bool all}) =>
    showModalBottomSheet<_Choice>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext context) {
        Widget item(_Choice value, IconData icon, String label) => ListTile(
              leading: Icon(icon),
              title: Text(tr(label)),
              onTap: () => Navigator.pop(context, value),
            );
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (all && !task.isTerminal) item(_Choice.finish, Icons.check, 'Finish'),
                item(_Choice.tomorrow, Icons.wb_sunny_outlined, 'Tomorrow'),
                item(_Choice.nextWeek, Icons.date_range_outlined, 'Next week'),
                item(_Choice.pick, Icons.event, 'Pick a date'),
                // The reminders of a series would stay behind.
                if (!task.isRecurring && task.dueDate != null)
                  item(_Choice.none, Icons.event_busy_outlined, 'No date'),
                if (all) item(_Choice.delete, Icons.delete_outline, 'Delete'),
              ],
            ),
          ),
        );
      },
    );

/// The day that [choice] means. Null when none was picked after all.
Future<({DateTime? to})?> _day(
    BuildContext context, Task task, _Choice choice, DateTime today) async {
  switch (choice) {
    case _Choice.tomorrow:
      return (to: DateTime(today.year, today.month, today.day + 1));
    case _Choice.nextWeek:
      return (to: DateTime(today.year, today.month, today.day + 7));
    case _Choice.pick:
      final DateTime first = DateTime(today.year - 2);
      final DateTime due = task.dueDate ?? today;
      final DateTime? picked = await showDatePicker(
        context: context,
        initialDate: due.isBefore(first) ? first : due,
        firstDate: first,
        lastDate: DateTime(today.year + 5),
      );
      return picked == null ? null : (to: picked);
    case _Choice.none:
      return (to: null);
    case _Choice.finish || _Choice.delete:
      return null;
  }
}

/// Ask which other day [task] is to go to. Null when none was chosen.
Future<({DateTime? to})?> pickOtherDay(BuildContext context, Task task, DateTime today) async {
  final _Choice? choice = await _ask(context, task, all: false);
  if (choice == null || !context.mounted) return null;
  return _day(context, task, choice, today);
}
