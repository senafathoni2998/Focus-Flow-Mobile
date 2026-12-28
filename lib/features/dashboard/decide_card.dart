import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/review.dart';
import '../../models/task.dart';
import '../../providers/filter_provider.dart';
import '../../providers/tasks_provider.dart';
import '../../providers/today_provider.dart';
import '../../widgets/common.dart';
import '../tasks/task_actions.dart';
import '../tasks/task_editor_screen.dart';

/// So many at a time. A long list of what was not done is no help with any of it.
const int _atOnce = 5;

/// What was put off for too long: give it a day, break it up, or let it go. Not
/// there at all when there is nothing of the sort.
class DecideCard extends ConsumerStatefulWidget {
  const DecideCard({super.key});

  @override
  ConsumerState<DecideCard> createState() => _DecideCardState();
}

class _DecideCardState extends ConsumerState<DecideCard> {
  /// Decided here, and off the card at once, as on the web: what the phone holds
  /// may not say yet that it is settled.
  final Set<String> _decided = <String>{};

  void _decide(Task task, TaskChange change, String said) {
    setState(() => _decided.add(task.id));
    unawaited(announceChange(
      context,
      TaskChange(change.done, () async {
        if (mounted) setState(() => _decided.remove(task.id));
        await change.undo();
      }),
      said,
    ));
  }

  void _move(Task task, DateTime? to) {
    final DateTime today = ref.read(todayProvider);
    _decide(
      task,
      ref.read(tasksControllerProvider.notifier).move(task.id, to),
      to == null
          ? '"${task.title}" has no date now'
          : '"${task.title}" is for ${to == today ? 'today' : DateFormat('EEE, MMM d').format(to)}',
    );
  }

  void _open(Task task) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => TaskEditorScreen(task: task)));

  Widget _row(Undecided u) {
    final Task task = u.task;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    Widget button(String label, String saysWhich, VoidCallback onPressed) => TextButton(
          onPressed: onPressed,
          style: TextButton.styleFrom(minimumSize: const Size(48, 40)),
          child: Text(label, semanticsLabel: saysWhich),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        InkWell(
          onTap: () => _open(task),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(task.title, style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
          ),
        ),
        Text(u.why, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        Wrap(
          children: [
            button('Do it today', 'Do ${task.title} today',
                () => _move(task, ref.read(todayProvider))),
            button('Another day', 'Another day for ${task.title}', () async {
              final ({DateTime? to})? day =
                  await pickOtherDay(context, task, ref.read(todayProvider));
              if (day != null && mounted) _move(task, day.to);
            }),
            button('Break it up', 'Break up ${task.title}', () => _open(task)),
            button(
              'Let it go',
              'Let go of ${task.title}',
              () => _decide(
                  task,
                  ref.read(tasksControllerProvider.notifier).letGo(task.id),
                  'Let go of "${task.title}"'),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<Undecided> all = undecided(ref.watch(allTasksProvider), ref.watch(todayProvider))
        .where((Undecided u) => !_decided.contains(u.task.id))
        .toList();
    if (all.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: SoftCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text('Needs a decision ${all.length}',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 4),
            const Text('Another day has not helped these. Give each a day that you mean, '
                'make it smaller, or let it go.'),
            for (final Undecided u in all.take(_atOnce)) _row(u),
            if (all.length > _atOnce) Text('${all.length - _atOnce} more after these.'),
          ],
        ),
      ),
    );
  }
}
