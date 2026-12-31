import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants.dart';
import '../../core/date_format.dart';
import '../../core/notifications.dart';
import '../../core/recurrence.dart';
import '../../models/task.dart';
import '../../providers/filter_provider.dart';
import '../../providers/lists_provider.dart';
import '../../providers/session_provider.dart';
import '../../providers/tags_provider.dart';
import '../../providers/today_provider.dart';
import '../../core/offline/queue_flusher.dart';
import '../../core/offline/queue_op.dart';
import '../../providers/tasks_provider.dart';
import '../../providers/write_queue_provider.dart';
import '../../widgets/allow_alarms.dart';
import '../../widgets/common.dart';
import '../../widgets/unsaved_guard.dart';
import 'repeat_fields.dart';
import 'task_actions.dart';
import '../../core/l10n.dart';

/// Create or edit a task. Passing [task] switches to edit mode (adds the subtasks
/// section + a delete action).
class TaskEditorScreen extends ConsumerStatefulWidget {
  const TaskEditorScreen({
    super.key,
    this.task,
    this.preset,
    this.presetTitle,
    this.presetDescription,
  });
  final Task? task;
  /// What quick add has read of a new task, as the body that it would have sent.
  final Map<String, dynamic>? preset;
  /// Prefilled when a new task starts from somewhere else — currently the
  /// Android share sheet. Ignored when editing an existing task.
  final String? presetTitle;
  final String? presetDescription;

  @override
  ConsumerState<TaskEditorScreen> createState() => _TaskEditorScreenState();
}

class _TaskEditorScreenState extends ConsumerState<TaskEditorScreen> {
  late final TextEditingController _title;
  late final TextEditingController _desc;
  late final TextEditingController _estimate;
  final _tagInput = TextEditingController();
  // Here and not in the section itself, which is gone while it is scrolled away.
  final _stepInput = TextEditingController();

  String _priority = 'medium';
  DateTime? _dueDate;
  String? _listId; // null = Inbox
  String? _goalId;
  Repeat? _repeat; // null = none
  /// As the task had it, to send the rule only when it was changed.
  Repeat? _repeatWas;
  bool _repeatWrong = false;
  DateTime? _startDate;
  final List<String> _tags = [];
  final List<DateTime> _reminders = [];
  bool _saving = false;

  bool get _isEdit => widget.task != null;

  late final List<TextEditingController> _typed = [
    _title, _desc, _estimate, _tagInput, _stepInput, //
  ];

  /// All that is entered here, now and when the form was opened. A step that is on its
  /// way can still be read in its box, and is added whether this form is left or not.
  List<Object?> _entered() => [
        for (final TextEditingController field in _typed)
          field == _stepInput && field.text.trim() == _adding?.$1 ? '' : field.text,
        _priority, _dueDate, _startDate, _repeat, _repeatWrong, _listId, _goalId,
        _tags.length, ..._tags, ..._reminders, //
      ];
  late final List<Object?> _atFirst;

  /// The words that a new task came with, from quick add or another app, are not kept
  /// anywhere else either.
  bool _unsaved() =>
      !_saving &&
      (!listEquals(_entered(), _atFirst) ||
          !_isEdit && (_title.text.isNotEmpty || _desc.text.isNotEmpty));

  @override
  void initState() {
    super.initState();
    final t = widget.task;
    final preset = widget.preset ?? const <String, dynamic>{};
    _title = TextEditingController(
        text: t?.title ?? preset['title'] as String? ?? widget.presetTitle ?? '');
    _desc = TextEditingController(text: t?.description ?? widget.presetDescription ?? '');
    _estimate = TextEditingController(
        text: '${t?.timeEstimateMin ?? preset['timeEstimateMin'] ?? ''}');
    _priority = t?.priority ?? preset['priority'] as String? ?? 'medium';
    _dueDate = t?.dueDate ?? Dates.parse(preset['dueDate']);
    _listId = t?.listId ?? preset['listId'] as String?;
    _goalId = t?.goalId;
    _repeatWas = t?.recurrence?.repeat;
    _repeat = _repeatWas ?? Repeat.of(preset['recurrence']);
    _startDate = t?.startDate;
    _tags.addAll(t?.tags.map((e) => e.name) ?? (preset['tags'] as List<String>? ?? const []));
    _reminders.addAll(t?.reminders.map((e) => e.triggerAt) ??
        (preset['reminders'] as List<String>? ?? const []).map((e) => Dates.parse(e)!));
    final queue = ref.read(queueFlusherProvider);
    final account = queue.account;
    _stillMine = () => queue.account == account;
    _atFirst = _entered();
  }

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    _estimate.dispose();
    _tagInput.dispose();
    _stepInput.dispose();
    super.dispose();
  }

  Future<void> _pickDueDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _dueDate ?? now,
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year + 5),
    );
    if (picked != null) setState(() => _setDue(DateTime(picked.year, picked.month, picked.day)));
  }

  /// A task that repeats on certain days is due on one of them, and no task starts
  /// after it is due.
  void _setDue(DateTime? day) {
    final DateTime? was = _dueDate;
    _dueDate = day == null ? null : firstDayOf(_repeat?.byWeekday ?? const <int>[], day);
    final DateTime? due = _dueDate;
    if (due != null && (_startDate?.isAfter(due) ?? false)) _startDate = due;
    // The reminders go along, as on the web.
    if (was == null || due == null) return;
    final int days = Dates.daysBetween(was, due);
    if (days == 0) return;
    for (int i = 0; i < _reminders.length; i++) {
      final DateTime at = _reminders[i].toLocal();
      _reminders[i] = DateTime(at.year, at.month, at.day + days, at.hour, at.minute, at.second, at.millisecond);
    }
  }

  /// What repeats has a date.
  void _setRepeat(Repeat? repeat) => setState(() {
        _repeat = repeat;
        if (repeat != null) _setDue(_dueDate ?? ref.read(todayProvider));
      });

  Future<void> _pickStartDate() async {
    final DateTime today = ref.read(todayProvider);
    final DateTime last = _dueDate ?? DateTime(today.year + 5);
    final DateTime first = DateTime(today.year - 2);
    final DateTime at = _startDate ?? today;
    final picked = await showDatePicker(
      context: context,
      initialDate: at.isAfter(last) ? last : (at.isBefore(first) ? first : at),
      firstDate: first,
      lastDate: last,
    );
    if (picked != null) {
      setState(() => _startDate = DateTime(picked.year, picked.month, picked.day));
    }
  }

  Future<void> _addReminder() async {
    final DateTime now = ref.read(clockProvider)();
    final date = await showDatePicker(
      context: context,
      initialDate: _dueDate ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5),
    );
    if (date == null || !mounted) return;
    // One that is still to come: today the next full hour, and otherwise the morning.
    final TimeOfDay soon = Dates.daysBetween(now, date) != 0
        ? const TimeOfDay(hour: 9, minute: 0)
        : now.hour < 23
            ? TimeOfDay(hour: now.hour + 1, minute: 0)
            : const TimeOfDay(hour: 23, minute: 59);
    final time = await showTimePicker(context: context, initialTime: soon);
    if (time == null) return;
    final dt = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    if (!_reminders.contains(dt)) setState(() => _reminders.add(dt));
  }

  /// False if [raw] is too long for a tag. The server refuses it as well, but without
  /// a signal it would only get to say so once this form is long closed.
  bool _addTag(String raw) {
    final name = raw.trim();
    if (name.length > 50) {
      showError(context, tr('A tag can have at most {n} characters.', {'n': 50}));
      return false;
    }
    if (name.isNotEmpty) {
      if (!_tags.contains(name)) setState(() => _tags.add(name));
      _tagInput.clear();
    }
    return true;
  }

  /// What a list or goal chosen here is called by now: one that was made without a
  /// signal gets another id once it has been sent.
  String? _current(String? id) => ref.read(queueIdMapProvider)[id] ?? id;

  /// The lists that were there while this form was open.
  final Set<String> _listsSeen = {};

  /// Where a task of the list [id] goes. A list that is gone shows as Inbox, so that
  /// is where. So does one that this phone has not heard of yet, but a task that is in
  /// it already stays there.
  String? _listFor(String? id) {
    final current = _current(id);
    if (current == null || ref.read(allListsProvider).any((l) => l.id == current)) return current;
    final gone = isLocalId(current) ||
        ref.read(listsControllerProvider).hasValue && (!_isEdit || _listsSeen.contains(current));
    return gone ? null : current;
  }

  /// The last step that is on its way, and whether it and those before it were added.
  (String, Future<bool>)? _adding;

  /// Add the step that was typed, if there is one. Says whether none is left to add.
  Future<bool> _addStep(String? listId) {
    final title = _stepInput.text.trim();
    final (String? onItsWay, Future<bool> before) = _adding ?? (null, Future.value(true));
    // What is on its way can still be read in the box.
    if (title.isEmpty || title == onItsWay) return before;
    final added = _sendStep(title, listId, before);
    setState(() => _adding = (title, added));
    return added;
  }

  /// Whether who opened this form is still signed in. It can be left, and saved all
  /// the same, while a step is on its way.
  late final bool Function() _stillMine;

  Future<bool> _sendStep(String title, String? listId, Future<bool> before) async {
    final tasks = ref.read(tasksControllerProvider.notifier); // this form may be gone by then
    final othersAdded = await before;
    if (!_stillMine()) return false;
    try {
      final outcome = await tasks.create({
        'title': title,
        'parentTaskId': widget.task!.id,
        if (listId != null) 'listId': listId,
      });
      if (mounted) {
        if (outcome == SubmitOutcome.deferred) showOfflineSaved(context);
        if (_stepInput.text.trim() == title) _stepInput.clear(); // or it is the next one
      }
      return othersAdded;
    } catch (e) {
      // By name, because the box may hold the next one already.
      if (mounted) {
        showError(context,
            tr('"{title}" was not added. {error}', {'title': title, 'error': tr.said('$e')}));
      }
      return false;
    } finally {
      if (_adding?.$1 == title) _adding = null;
      if (mounted) setState(() {});
    }
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.isEmpty) {
      showError(context, tr('Title is required'));
      return;
    }
    // A tag typed but not confirmed with the plus button is still on the screen,
    // so it is part of what is being saved.
    if (!_addTag(_tagInput.text)) return;
    if (_repeatWrong) {
      showError(context, tr('Check the numbers under Repeat.'));
      return;
    }
    final String? listId = _listFor(_listId);
    final String? goalId = _current(_goalId);
    final int minutes = int.tryParse(_estimate.text) ?? 0;
    final int? estimate = minutes > 0 ? minutes : null;
    setState(() => _saving = true);
    final ctrl = ref.read(tasksControllerProvider.notifier);
    try {
      final SubmitOutcome outcome;
      if (_isEdit) {
        // So is a step. It goes first: once the task is saved this form is closed,
        // and nobody would read that the step was refused.
        do {
          if (!await _addStep(listId) && mounted) return;
        } while (mounted && _stepInput.text.trim().isNotEmpty); // typed meanwhile
        if (!_stillMine()) return;
        outcome = await ctrl.update(widget.task!.id, {
          'title': title,
          'description': _desc.text.trim().isEmpty ? null : _desc.text.trim(),
          'priority': _priority,
          'listId': listId,
          'goalId': goalId,
          'tags': _tags,
          if (estimate != widget.task!.timeEstimateMin) 'timeEstimateMin': estimate,
          // Only when they were changed: a repeating task that was finished without a
          // signal is on another day by the time that this arrives.
          if (_dueDate != widget.task!.dueDate)
            'dueDate': _dueDate != null ? Dates.ymd(_dueDate!) : '',
          if (!listEquals(_reminders.map(Dates.utcIso).toList(),
              widget.task!.reminders.map((e) => Dates.utcIso(e.triggerAt)).toList()))
            'reminders': _reminders.map(Dates.utcIso).toList(),
          if (_startDate != widget.task!.startDate)
            'startDate': _startDate != null ? Dates.ymd(_startDate!) : '',
          if (_repeat != _repeatWas) 'recurrence': wireRepeat(_repeat, _repeatWas),
        }, basedOn: widget.task!.updatedAt);
      } else {
        outcome = await ctrl.create({
          'title': title,
          if (_desc.text.trim().isNotEmpty) 'description': _desc.text.trim(),
          'priority': _priority,
          if (_dueDate != null) 'dueDate': Dates.ymd(_dueDate!),
          if (listId != null) 'listId': listId,
          if (goalId != null) 'goalId': goalId,
          if (_tags.isNotEmpty) 'tags': _tags,
          if (_reminders.isNotEmpty) 'reminders': _reminders.map(Dates.utcIso).toList(),
          if (_startDate != null) 'startDate': Dates.ymd(_startDate!),
          if (_repeat != null) 'recurrence': wireRepeat(_repeat, null),
          if (estimate != null) 'timeEstimateMin': estimate,
        });
      }
      if (mounted) {
        // Said out loud rather than implied: the editor closing normally would
        // otherwise read as "saved on the server", which it is not yet.
        if (outcome == SubmitOutcome.deferred) showOfflineSaved(context);
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// No question first: the snack bar can take it back.
  void _deleteTask() {
    final TaskChange change =
        ref.read(tasksControllerProvider.notifier).remove(widget.task!.id);
    unawaited(announceChange(context, change, tr('Deleted "{title}"', {'title': named(widget.task!.title)})));
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) =>
      UnsavedGuard(typed: _typed, unsaved: _unsaved, child: _form(context));

  Widget _form(BuildContext context) {
    final lists = ref.watch(allListsProvider);
    _listsSeen.addAll(lists.map((l) => l.id));
    final goals = ref.watch(allGoalsProvider);
    ref.watch(queueIdMapProvider); // for _current
    final goalId = _current(_goalId);
    final knownTags = ref.watch(tagsControllerProvider).valueOrNull ?? const [];
    final suggestions = knownTags.where((t) => !_tags.contains(t.name)).take(8).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(tr(_isEdit ? 'Edit task' : 'New task')),
        actions: [
          if (_isEdit)
            IconButton(
              tooltip: tr('Delete'),
              onPressed: _deleteTask,
              icon: const Icon(Icons.delete_outline),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
        children: [
          LineField(controller: _title, decoration: InputDecoration(labelText: tr('Title'))),
          const SizedBox(height: 12),
          TextField(
            controller: _desc,
            minLines: 2,
            maxLines: 5,
            decoration: InputDecoration(labelText: tr('Description')),
          ),
          const SizedBox(height: 20),
          _label(tr('Priority')),
          Wrap(
            spacing: 8,
            children: kTaskPriorities.map((p) {
              final selected = _priority == p;
              return ChoiceChip(
                label: Text(tr(kPriorityLabels[p]!)),
                selected: selected,
                // The tick would lie over the flag.
                showCheckmark: false,
                avatar: Icon(Icons.flag, size: 16, color: priorityColor(p)),
                onSelected: (_) => setState(() => _priority = p),
              );
            }).toList(),
          ),
          const SizedBox(height: 20),
          _label(tr('Due date')),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _pickDueDate,
                  icon: const Icon(Icons.event),
                  label: Text(_dueDate != null ? Dates.dayLabel(_dueDate!) : tr('No date')),
                ),
              ),
              if (_dueDate != null && _repeat == null)
                IconButton(
                  tooltip: tr('Clear due date'),
                  onPressed: () => setState(() => _dueDate = null),
                  icon: const Icon(Icons.clear),
                ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _estimate,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(4),
            ],
            decoration: InputDecoration(labelText: tr('Time estimate (min)')),
          ),
          const SizedBox(height: 20),
          _label(tr('Not before')),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _pickStartDate,
                  icon: const Icon(Icons.hourglass_empty),
                  label: Text(_startDate != null ? Dates.dayLabel(_startDate!) : tr('Any day')),
                ),
              ),
              if (_startDate != null)
                IconButton(
                  tooltip: tr('Clear not before'),
                  onPressed: () => setState(() => _startDate = null),
                  icon: const Icon(Icons.clear),
                ),
            ],
          ),
          const SizedBox(height: 20),
          _label(tr('Repeat')),
          RepeatFields(
            value: _repeat,
            day: _dueDate ?? ref.watch(todayProvider),
            onChanged: _setRepeat,
            onWrong: (bool wrong) => setState(() => _repeatWrong = wrong),
          ),
          const SizedBox(height: 20),
          _label(tr('List')),
          ChoiceField<String?>(
            // Guard against a stale/deleted list id (e.g. the list was removed, or
            // `lists` hasn't loaded yet): DropdownButton asserts the value matches
            // exactly one item, so fall back to Inbox (null) when it's absent.
            value: lists.any((l) => l.id == _current(_listId)) ? _current(_listId) : null,
            items: [
              DropdownMenuItem(value: null, child: Text(tr('Inbox'))),
              ...lists.map((l) => DropdownMenuItem(value: l.id, child: _oneLine(l.name))),
            ],
            onChanged: (v) => setState(() => _listId = v),
          ),
          const SizedBox(height: 20),
          _label(tr('Goal')),
          ChoiceField<String?>(
            // Guard against a goal id that's absent from the active-goals list
            // (e.g. the linked goal was archived), which would trip the dropdown's
            // single-matching-item assertion. Fall back to "None".
            value: goals.any((g) => g.id == goalId) ? goalId : null,
            items: [
              DropdownMenuItem(value: null, child: Text(tr('None'))),
              ...goals.map((g) => DropdownMenuItem(value: g.id, child: _oneLine('${g.icon} ${g.title}'))),
            ],
            onChanged: (v) => setState(() => _goalId = v),
          ),
          const SizedBox(height: 20),
          _label(tr('Tags')),
          if (_tags.isNotEmpty)
            Wrap(
              spacing: 8,
              children: _tags
                  .map((t) => Chip(
                        label: Text(t),
                        onDeleted: () => setState(() => _tags.remove(t)),
                      ))
                  .toList(),
            ),
          if (_tags.isNotEmpty) const SizedBox(height: 8),
          TextField(
            controller: _tagInput,
            decoration: InputDecoration(
              hintText: tr('Add a tag'),
              suffixIcon: IconButton(
                tooltip: tr('Add a tag'),
                icon: const Icon(Icons.add),
                onPressed: () => _addTag(_tagInput.text),
              ),
            ),
            onSubmitted: _addTag,
          ),
          if (suggestions.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: suggestions
                  .map((t) => ActionChip(label: Text(t.name), onPressed: () => _addTag(t.name)))
                  .toList(),
            ),
          ],
          const SizedBox(height: 20),
          _label(tr('Reminders')),
          ..._reminders.asMap().entries.map((e) => ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.notifications_none),
                title: Text(Dates.dateTimeLabel(e.value)),
                trailing: IconButton(
                  tooltip: tr('Remove reminder {when}', {'when': Dates.dateTimeLabel(e.value)}),
                  icon: const Icon(Icons.clear),
                  onPressed: () => setState(() => _reminders.removeAt(e.key)),
                ),
              )),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _addReminder,
              icon: const Icon(Icons.add_alarm),
              label: Text(tr('Add reminder')),
            ),
          ),
          if (_reminders.isNotEmpty)
            AllowAlarms(
              tr('With the screen off, Android can be minutes late with a reminder.'),
              ask: () async {
                await NotificationService.instance.askToRingOnTime();
                if (mounted) ref.invalidate(ringsOnTimeProvider);
              },
            ),
          if (_isEdit) ...[
            const SizedBox(height: 24),
            _SubtasksSection(
              parent: widget.task!,
              input: _stepInput,
              onAdd: () => _addStep(_listFor(widget.task!.listId)),
            ),
          ],
        ],
      ),
      bottomNavigationBar: Padding(
        padding: EdgeInsets.fromLTRB(
            16, 8, 16, 8 + MediaQuery.of(context).viewInsets.bottom + MediaQuery.of(context).padding.bottom),
        child: FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(height: 22, width: 22, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(tr(_isEdit ? 'Save changes' : 'Create task')),
        ),
      ),
    );
  }

  Widget _oneLine(String name) => Text(name, maxLines: 1, overflow: TextOverflow.ellipsis);

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(text, style: const TextStyle(fontWeight: FontWeight.w600)),
      );
}

/// Subtask checklist shown inside the editor (edit mode only).
class _SubtasksSection extends ConsumerWidget {
  const _SubtasksSection({required this.parent, required this.input, required this.onAdd});
  final Task parent;
  final TextEditingController input;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> change(Future<void> Function(TasksController tasks) how) async {
      try {
        await how(ref.read(tasksControllerProvider.notifier));
      } catch (e) {
        if (context.mounted) showError(context, e);
      }
    }

    final subs = ref.watch(subtasksByParentProvider)[parent.id] ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('Subtasks'), style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        ...subs.map((s) => ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: IconButton(
                tooltip: tr(s.isCompleted ? 'Reopen {title}' : 'Finish {title}', {'title': s.title}),
                icon: Icon(s.isCompleted ? Icons.check_circle : Icons.radio_button_unchecked),
                color: s.isCompleted ? Theme.of(context).colorScheme.primary : null,
                onPressed: () => change((tasks) =>
                    s.isCompleted ? tasks.update(s.id, {'status': 'todo'}) : tasks.complete(s.id)),
              ),
              title: Text(
                s.title,
                style: TextStyle(
                  decoration: s.isCompleted ? TextDecoration.lineThrough : null,
                ),
              ),
              trailing: IconButton(
                tooltip: tr('Delete {x}', {'x': s.title}),
                icon: const Icon(Icons.clear, size: 18),
                onPressed: () => unawaited(announceChange(
                    context,
                    ref.read(tasksControllerProvider.notifier).remove(s.id),
                    tr('Deleted "{title}"', {'title': named(s.title)}))),
              ),
            )),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: input,
                decoration: InputDecoration(hintText: tr('Add a subtask'), isDense: true),
                onSubmitted: (_) => onAdd(),
              ),
            ),
            IconButton(
                tooltip: tr('Add a subtask'), onPressed: onAdd, icon: const Icon(Icons.add)),
          ],
        ),
      ],
    );
  }
}
