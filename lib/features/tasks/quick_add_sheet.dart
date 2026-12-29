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
import '../../providers/write_queue_provider.dart';
import '../../widgets/common.dart';
import '../../widgets/unsaved_guard.dart';
import 'task_editor_screen.dart';
import '../../core/l10n.dart';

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
        enableDrag: false, // see _sheet
        builder: (_) => QuickAddSheet(from: from),
      );

  @override
  ConsumerState<QuickAddSheet> createState() => _QuickAddSheetState();
}

class _QuickAddSheetState extends ConsumerState<QuickAddSheet> {
  final _line = TextEditingController();

  /// What became of the last one. A snack bar would be hidden behind this sheet.
  String _said = '';

  static String _notAdded(String line, String why) =>
      tr('"{line}" was not added. {why}', {'line': line, 'why': tr.said(why)});

  @override
  void initState() {
    super.initState();
    // Not while the sheet is being built, which is no time to change a provider.
    WidgetsBinding.instance.addPostFrameCallback((_) => _putBack());
  }

  /// Put a line that was refused back into the field, if that is empty.
  void _putBack() {
    if (!mounted || _line.text.isNotEmpty) return;
    final List<(String, String)> refused = ref.read(refusedLinesProvider);
    if (refused.isEmpty) return;
    ref.read(refusedLinesProvider.notifier).state = refused.sublist(1);
    final (String line, String why) = refused.first;
    _line.text = line;
    setState(() => _said = _notAdded(line, why));
  }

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
    // All taken before the wait: the sheet may be closed by the time of the answer.
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final QueueFlusher queue = ref.read(queueFlusherProvider);
    final String? account = queue.account;
    final StateController<List<(String, String)>> refused =
        ref.read(refusedLinesProvider.notifier);
    // At once, so that a second tap finds nothing to add.
    _line.clear();
    setState(() => _said = '');
    try {
      final SubmitOutcome outcome =
          await ref.read(tasksControllerProvider.notifier).create(body);
      if (!mounted) return;
      setState(() => _said = outcome == SubmitOutcome.deferred
          ? tr('Saved "{title}" offline — will sync later', {'title': named(title)})
          : tr('Added "{title}"', {'title': named(title)}));
      _putBack();
    } catch (e) {
      // Signed out meanwhile, and what was typed is not for who is here now.
      if (queue.account != account) return;
      refused.state = <(String, String)>[...refused.state, (line, '$e')];
      // It is still mounted while it slides away, and nothing said there is read.
      if (mounted && (ModalRoute.of(context)?.isActive ?? false)) return _putBack();
      messenger.showSnackBar(SnackBar(content: Text(_notAdded(line, '$e'))));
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
        chip(Icons.notifications_none, tr.clock(remind.hour, remind.minute)),
      if (body['timeEstimateMin'] != null)
        chip(Icons.timer_outlined, tr('{n} min', {'n': body['timeEstimateMin']})),
      if (Repeat.of(body['recurrence']) case final Repeat r)
        chip(Icons.repeat, repeatLabel(r.freq, r.interval, r.byWeekday)),
      if (list != null) chip(Icons.folder_outlined, list),
      if (body['priority'] != null) chip(Icons.flag, tr(kPriorityLabels[body['priority']]!)),
      for (final String tag in (body['tags'] as List<String>?) ?? const <String>[])
        chip(Icons.label_outline, '#$tag'),
    ];
  }

  @override
  Widget build(BuildContext context) => UnsavedGuard(
        typed: [_line],
        unsaved: () => _line.text.trim().isNotEmpty,
        child: _sheet(context),
      );

  Widget _sheet(BuildContext context) {
    ref.watch(allListsProvider);
    ref.watch(taskFilterProvider);
    ref.watch(todayProvider);
    // Of a sheet that was closed, and heard while this one is open.
    ref.listen(refusedLinesProvider, (_, __) => _putBack());
    // Swept down, a sheet goes by itself and asks nobody. So this one is asked to go.
    return GestureDetector(
      onVerticalDragEnd: (DragEndDetails sweep) {
        if ((sweep.primaryVelocity ?? 0) > 500) Navigator.of(context).maybePop();
      },
      child: _fields(context),
    );
  }

  Widget _fields(BuildContext context) {
    final List<(String, String)> waiting = ref.watch(refusedLinesProvider);
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LineField(
            controller: _line,
            autofocus: true,
            decoration: InputDecoration(hintText: tr('e.g. Pay rent tomorrow 9am #home')),
            onChanged: (_) {
              setState(() => _said = '');
              _putBack();
            },
            // Not onSubmitted, which lets the keyboard go.
            onEditingComplete: _add,
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 4, children: _chips()),
          if (_said.isNotEmpty) Semantics(liveRegion: true, child: Text(_said)),
          for (final (String line, String why) in waiting)
            Semantics(liveRegion: true, child: Text(_notAdded(line, why))),
          const SizedBox(height: 8),
          OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.end,
            children: [
              TextButton(onPressed: _allDetails, child: Text(tr('All details'))),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(96, 48)),
                onPressed: _add,
                child: Text(tr('Add')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
