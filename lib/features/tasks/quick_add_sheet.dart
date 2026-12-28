import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants.dart';
import '../../core/date_format.dart';
import '../../core/offline/queue_flusher.dart';
import '../../core/quick_add.dart';
import '../../core/recurrence.dart';
import '../../providers/filter_provider.dart';
import '../../providers/tasks_provider.dart';
import '../../providers/today_provider.dart';
import 'task_editor_screen.dart';

/// Where a task is being added from, which says what goes without saying: the
/// list being looked at among the tasks, the day on the Today page.
enum QuickAddFrom { tasks, today, elsewhere }

/// One line per task, read by [parseQuickAdd]. It stays open for the next one.
class QuickAddSheet extends ConsumerStatefulWidget {
  const QuickAddSheet({super.key, this.from = QuickAddFrom.tasks});
  final QuickAddFrom from;

  static Future<void> show(BuildContext context, {QuickAddFrom from = QuickAddFrom.tasks}) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => QuickAddSheet(from: from),
      );

  @override
  ConsumerState<QuickAddSheet> createState() => _QuickAddSheetState();
}

class _QuickAddSheetState extends ConsumerState<QuickAddSheet> {
  final _line = TextEditingController();

  /// What became of the last one. A snack bar would be hidden behind this sheet.
  String _said = '';

  @override
  void dispose() {
    _line.dispose();
    super.dispose();
  }

  /// The body of the task that the line describes, and the name of its list.
  (Map<String, dynamic>, String?) _read() {
    final DateTime now = ref.read(clockProvider)();
    final lists = ref.read(allListsProvider);
    final QuickAdd read =
        parseQuickAdd(_line.text, now, <String>[for (final l in lists) l.name]);
    // What names no day would vanish from the Today list as soon as it was added.
    final bool tasks = widget.from == QuickAddFrom.tasks;
    final bool forToday = widget.from == QuickAddFrom.today ||
        (tasks && ref.read(taskFilterProvider).horizon == 'today');
    final String? date = read.date ?? (forToday ? Dates.ymd(now) : null);
    // The list being looked at, if it is one that is still there.
    final String? shown = tasks ? ref.read(selectedListIdProvider) : null;
    final list = lists.where((l) => l.name == read.list).firstOrNull ??
        lists.where((l) => l.id == shown).firstOrNull;

    // A time is when to be told, for a task has a day and no hour. Where it is not
    // clear which day, it stays in the title, where it is seen.
    final bool remind = read.time != null &&
        date != null &&
        (read.date != null || !hasDateHint(read.title));
    final String title = read.time != null && !remind && read.title.isNotEmpty
        ? '${read.title} ${read.time}'
        : read.title;

    return (
      <String, dynamic>{
        'title': title,
        if (read.priority != null) 'priority': read.priority,
        if (date != null) 'dueDate': date,
        if (list != null) 'listId': list.id,
        if (read.tags.isNotEmpty) 'tags': read.tags,
        if (read.minutes != null) 'timeEstimateMin': read.minutes,
        if (remind)
          'reminders': <String>[Dates.utcIso(DateTime.parse('$date ${read.time}'))],
        if (read.repeat != null)
          'recurrence': wireRepeat(
              Repeat(read.repeat!,
                  interval: read.interval ?? 1, byWeekday: read.byWeekday ?? const <int>[]),
              null),
      },
      list?.name,
    );
  }

  Future<void> _add() async {
    final (Map<String, dynamic> body, _) = _read();
    final String title = body['title'] as String;
    if (title.isEmpty) return;
    final String line = _line.text;
    // At once, so that a second tap finds nothing to add.
    _line.clear();
    setState(() => _said = '');
    try {
      final SubmitOutcome outcome =
          await ref.read(tasksControllerProvider.notifier).create(body);
      if (!mounted) return;
      setState(() => _said = outcome == SubmitOutcome.deferred
          ? 'Saved "$title" offline — will sync later'
          : 'Added "$title"');
    } catch (e) {
      if (!mounted) return;
      if (_line.text.isEmpty) _line.text = line;
      setState(() => _said = '$e');
    }
  }

  void _allDetails() {
    final (Map<String, dynamic> body, _) = _read();
    final NavigatorState navigator = Navigator.of(context);
    navigator.pop();
    navigator.push(MaterialPageRoute<void>(builder: (_) => TaskEditorScreen(preset: body)));
  }

  List<Widget> _chips() {
    if (_line.text.trim().isEmpty) return const <Widget>[];
    final (Map<String, dynamic> body, String? list) = _read();
    final DateTime? day = Dates.parse(body['dueDate']);
    final DateTime? remind =
        Dates.parse((body['reminders'] as List<String>?)?.firstOrNull);
    Widget chip(IconData icon, String label) =>
        Chip(avatar: Icon(icon, size: 16), label: Text(label));
    return <Widget>[
      if (day != null) chip(Icons.event, Dates.relativeDay(day, ref.read(clockProvider)())),
      if (remind != null)
        chip(Icons.notifications_none,
            '${remind.hour.toString().padLeft(2, '0')}:${remind.minute.toString().padLeft(2, '0')}'),
      if (body['timeEstimateMin'] != null)
        chip(Icons.timer_outlined, '${body['timeEstimateMin']} min'),
      if (Repeat.of(body['recurrence']) case final Repeat r)
        chip(Icons.repeat, repeatLabel(r.freq, r.interval, r.byWeekday)),
      if (list != null) chip(Icons.folder_outlined, list),
      if (body['priority'] != null) chip(Icons.flag, kPriorityLabels[body['priority']]!),
      for (final String tag in (body['tags'] as List<String>?) ?? const <String>[])
        chip(Icons.label_outline, '#$tag'),
    ];
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(allListsProvider);
    ref.watch(taskFilterProvider);
    ref.watch(todayProvider);
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _line,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'e.g. Pay rent tomorrow 9am #home'),
            onChanged: (_) => setState(() => _said = ''),
            // Not onSubmitted, which lets the keyboard go.
            onEditingComplete: _add,
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 4, children: _chips()),
          if (_said.isNotEmpty) Semantics(liveRegion: true, child: Text(_said)),
          const SizedBox(height: 8),
          OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.end,
            children: [
              TextButton(onPressed: _allDetails, child: const Text('All details')),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(96, 48)),
                onPressed: _add,
                child: const Text('Add'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
