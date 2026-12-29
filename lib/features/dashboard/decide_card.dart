import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/review.dart';
import '../../models/task.dart';
import '../../providers/filter_provider.dart';
import '../../providers/tasks_provider.dart';
import '../../providers/today_provider.dart';
import '../../widgets/common.dart';
import '../tasks/task_actions.dart';
import '../tasks/task_editor_screen.dart';
import '../../core/l10n.dart';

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
          ? tr('"{title}" has no date now', {'title': task.title})
          : to == today
              ? tr('"{title}" is for today', {'title': task.title})
              : tr('"{title}" is for {day}', {'title': task.title, 'day': tr.day(to)}),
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
            button(tr('Do it today'), tr('Do {title} today', {'title': task.title}),
                () => _move(task, ref.read(todayProvider))),
            button(tr('Another day'), tr('Another day for {title}', {'title': task.title}),
                () async {
              final ({DateTime? to})? day =
                  await pickOtherDay(context, task, ref.read(todayProvider));
              if (day != null && mounted) _move(task, day.to);
            }),
            button(tr('Break it up'), tr('Break up {title}', {'title': task.title}),
                () => _open(task)),
            button(
              tr('Let it go'),
              tr('Let go of {title}', {'title': task.title}),
              () => _decide(
                  task,
                  ref.read(tasksControllerProvider.notifier).letGo(task.id),
                  tr('Let go of "{title}"', {'title': task.title})),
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
              child: Text('${tr('Needs a decision')} ${all.length}',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 4),
            Text(tr('Another day has not helped these. Give each a day that you mean, '
                'make it smaller, or let it go.')),
            for (final Undecided u in all.take(_atOnce)) _row(u),
            if (all.length > _atOnce)
              Text(tr('{n} more after these.', {'n': all.length - _atOnce})),
          ],
        ),
      ),
    );
  }
}
