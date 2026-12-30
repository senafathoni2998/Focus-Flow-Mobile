import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants.dart';
import '../../core/number_input.dart';
import '../../core/offline/queue_flusher.dart';
import '../../core/date_format.dart';
import '../../models/goal.dart';
import '../../providers/filter_provider.dart';
import '../../providers/goals_provider.dart';
import '../../providers/today_provider.dart';
import '../../widgets/common.dart';
import '../../widgets/look_fields.dart';
import '../../widgets/unsaved_guard.dart';
import '../tasks/task_actions.dart';
import '../../core/l10n.dart';

class GoalsScreen extends ConsumerWidget {
  const GoalsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(goalsControllerProvider);
    // Content comes from the overlay so a goal made offline is real immediately;
    // the AsyncValue is still consulted for its loading and error states.
    final overlaid = ref.watch(allGoalsProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr('Goals'))),
      floatingActionButton: FloatingActionButton(
        heroTag: 'add goal',
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const GoalEditorScreen()),
        ),
        tooltip: tr('New goal'),
        child: const Icon(Icons.add),
      ),
      body: state.when(
        loading: () => const LoadingCenter(),
        error: (e, _) =>
            ErrorRetry(message: '$e', onRetry: () => ref.read(goalsControllerProvider.notifier).load()),
        data: (_) {
          // The overlay, not the raw response: a goal created offline must be
          // real on this screen immediately, and one whose edit is pending must
          // show the edit.
          final goals = overlaid;
          final active = goals.where((g) => g.status != 'achieved').toList();
          final achieved = goals.where((g) => g.status == 'achieved').toList();
          return RefreshIndicator(
            onRefresh: () => ref.read(goalsControllerProvider.notifier).refresh(),
            child: goals.isEmpty
                ? ListView(children: [
                    const SizedBox(height: 120),
                    EmptyState(
                      icon: Icons.flag_outlined,
                      title: tr('No goals yet'),
                      subtitle: tr('Set something to aim for — tap + to add a goal.'),
                    ),
                  ])
                : ListView(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                    children: [
                      for (final g in active) ...[
                        _GoalCard(goal: g),
                        const SizedBox(height: 8),
                      ],
                      if (achieved.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
                          child: Text(tr('Achieved'), style: const TextStyle(fontWeight: FontWeight.bold)),
                        ),
                        for (final g in achieved) ...[
                          _GoalCard(goal: g),
                          const SizedBox(height: 8),
                        ],
                      ],
                    ],
                  ),
          );
        },
      ),
    );
  }
}

class _GoalCard extends ConsumerWidget {
  const _GoalCard({required this.goal});
  final Goal goal;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final color = semanticColor(goal.color);
    final p = goal.progress;
    final GoalPace? pace = p.pace;
    final DateTime? target = goal.targetDate;
    // Of no more use once it is there, as on the web.
    final int? daysLeft = target == null || p.isAchieved || goal.status == 'achieved'
        ? null
        : Dates.daysBetween(ref.watch(todayProvider), target);
    final ctrl = ref.read(goalsControllerProvider.notifier);

    Future<void> run(Future<SubmitOutcome> Function() f) async {
      try {
        // Silent when it lands, a word when it does not. The bar moving IS the
        // feedback for a progress tap; the toast is only for "this has not gone
        // anywhere yet".
        final SubmitOutcome outcome = await f();
        if (outcome == SubmitOutcome.deferred && context.mounted) {
          showOfflineSaved(context);
        }
      } catch (e) {
        if (context.mounted) showError(context, e);
      }
    }

    String subtitle() {
      if (goal.isTasks) {
        return tr('{done}/{total} tasks',
            {'done': goal.taskCompleted ?? 0, 'total': goal.taskTotal ?? 0});
      }
      if (goal.isNumeric) {
        return '${tr.number(goal.currentValue)} / ${tr.number(goal.targetValue ?? 0)} ${goal.unit ?? ''}';
      }
      return ''; // the percentage is all there is
    }

    return SoftCard(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => GoalEditorScreen(goal: goal)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(goal.icon, style: const TextStyle(fontSize: 22)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(goal.title,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
              ),
              // Driven by `status`, not the DERIVED p.isAchieved — the web GoalCard
              // does the same. goalStats defines isAchieved as
              // `status == 'achieved' || percent >= 100`, so a goal sitting at 100%
              // while still active showed "Reopen" and sent {"status":"active"},
              // writing back the value it already had. Sectioning keys off status,
              // so the card never moved; a task-derived goal could not be marked
              // achieved from the phone at all.
              Builder(builder: (_) {
                final achieved = goal.status == 'achieved';
                return IconButton(
                  tooltip: tr(achieved ? 'Reopen' : 'Mark achieved'),
                  icon: Icon(achieved ? Icons.emoji_events : Icons.emoji_events_outlined,
                      color: achieved ? color : scheme.outline),
                  onPressed: () =>
                      run(() => ctrl.setStatus(goal.id, achieved ? 'active' : 'achieved')),
                );
              }),
            ],
          ),
          const SizedBox(height: 8),
          Stack(
            clipBehavior: Clip.none,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: (p.percent / 100).clamp(0.0, 1.0),
                  minHeight: 8,
                  backgroundColor: scheme.surfaceContainerHighest,
                  valueColor: AlwaysStoppedAnimation(color),
                ),
              ),
              // Where it would be today to be in time.
              if (pace != null)
                Positioned(
                  left: 0,
                  right: 0,
                  top: -3,
                  bottom: -3,
                  child: Align(
                    alignment: Alignment(pace.expected / 50 - 1, 0),
                    child: Container(
                        key: const ValueKey<String>('expected'),
                        width: 2,
                        color: scheme.onSurface),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text('${p.percent}%',
                  style: TextStyle(fontWeight: FontWeight.bold, color: scheme.onSurface)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(subtitle(),
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              ),
              if (daysLeft != null)
                Text(
                  _deadline(daysLeft),
                  style: TextStyle(
                    fontSize: 12,
                    color: daysLeft < 0 ? scheme.error : scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          if (pace != null) ...[
            const SizedBox(height: 2),
            Text(_paceLine(pace, ref.watch(todayProvider).year),
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ],
          if (!goal.isTasks) ...[
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                IconButton.filledTonal(
                  tooltip: tr('Decrease {name}', {'name': goal.title}),
                  onPressed: () => run(() => ctrl.adjustProgress(goal.id, goal.isNumeric ? -1 : -10)),
                  icon: const Icon(Icons.remove),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: tr('Increase {name}', {'name': goal.title}),
                  onPressed: () => run(() => ctrl.adjustProgress(goal.id, goal.isNumeric ? 1 : 10)),
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _paceLine(GoalPace pace, int thisYear) {
    if (pace.behind == 0) return tr('on pace');
    final String behind = goal.isTasks
        ? tr.count(pace.behind, '1 task behind', '{n} tasks behind')
        : !goal.isNumeric
            ? tr('{n}% behind', {'n': pace.behind})
            : goal.unit == null || goal.unit!.isEmpty
                ? tr('{n} behind', {'n': pace.behind})
                : tr('{n} {unit} behind', {'n': pace.behind, 'unit': goal.unit});
    final DateTime? by = Dates.parse(pace.doneBy);
    return by == null
        ? behind
        : tr('{behind}, done by {day} at this pace', {
            'behind': behind,
            'day': by.year == thisYear ? tr.day(by) : tr.dateWithYear(by),
          });
  }

  String _deadline(int days) {
    if (days < 0) return tr('{n}d overdue', {'n': -days});
    if (days == 0) return tr('Due today');
    return tr('{n}d left', {'n': days});
  }
}

/// Create / edit a goal.
class GoalEditorScreen extends ConsumerStatefulWidget {
  const GoalEditorScreen({super.key, this.goal});
  final Goal? goal;

  @override
  ConsumerState<GoalEditorScreen> createState() => _GoalEditorScreenState();
}

class _GoalEditorScreenState extends ConsumerState<GoalEditorScreen> {
  late final TextEditingController _title;
  late final TextEditingController _desc;
  late final TextEditingController _soFar;
  late final TextEditingController _target;
  late final TextEditingController _unit;

  String _icon = '🎯';
  String _color = 'primary';
  String _progressType = 'manual';
  int _manualProgress = 0;
  DateTime? _targetDate;
  bool _saving = false;

  late final List<TextEditingController> _typed = [_title, _desc, _soFar, _target, _unit];

  /// All that is entered here, now and when the form was opened.
  List<Object?> _entered() => [
        ..._typed.map((TextEditingController field) => field.text),
        _icon, _color, _progressType, _manualProgress, _targetDate, //
      ];
  late final List<Object?> _atFirst;

  bool get _isEdit => widget.goal != null;

  @override
  void initState() {
    super.initState();
    final g = widget.goal;
    _title = TextEditingController(text: g?.title ?? '');
    _desc = TextEditingController(text: g?.description ?? '');
    _soFar = TextEditingController(text: numberToEdit(g?.currentValue ?? 0));
    _target = TextEditingController(text: g?.targetValue != null ? numberToEdit(g!.targetValue!) : '');
    _unit = TextEditingController(text: g?.unit ?? '');
    _icon = g?.icon ?? '🎯';
    _color = g?.color ?? 'primary';
    _progressType = g?.progressType ?? 'manual';
    _manualProgress = g?.manualProgress ?? 0;
    _targetDate = g?.targetDate;
    _atFirst = _entered();
  }

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    _soFar.dispose();
    _target.dispose();
    _unit.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _targetDate ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 10),
    );
    if (picked != null) setState(() => _targetDate = DateTime(picked.year, picked.month, picked.day));
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.isEmpty) {
      showError(context, tr('Title is required'));
      return;
    }
    final target = readNumber(_target.text);
    if (_progressType == 'numeric' && (target == null || target <= 0)) {
      showError(context, twoWays(_target.text) ?? tr('Enter a positive target value'));
      return;
    }
    final soFar = readNumber(_soFar.text);
    if (_progressType == 'numeric' && (soFar == null || soFar < 0)) {
      showError(context, twoWays(_soFar.text) ?? tr('Enter how far you are: 0 or more'));
      return;
    }
    final body = <String, dynamic>{
      'title': title,
      'description': _desc.text.trim().isEmpty ? null : _desc.text.trim(),
      'icon': _icon,
      'color': _color,
      'progressType': _progressType,
      'targetDate': _targetDate != null ? Dates.ymd(_targetDate!) : null,
      // How far one is, only when it was changed here: it may have gone up elsewhere in
      // the meantime.
      if (_progressType == 'numeric' && soFar != (widget.goal?.currentValue ?? 0))
        'currentValue': soFar,
      if (_progressType == 'manual' && _manualProgress != (widget.goal?.manualProgress ?? 0))
        'manualProgress': _manualProgress,
      if (_progressType == 'numeric') 'targetValue': target,
      // Send an explicit null when cleared, like `description` above. Omitting the
      // key entirely meant goalService's `if (k in v)` allowlist never wrote it, so
      // a numeric goal's unit could not be removed from the phone at all — only
      // from the web, which posts `unit: ... || null`.
      if (_progressType == 'numeric')
        'unit': _unit.text.trim().isEmpty ? null : _unit.text.trim(),
    };
    setState(() => _saving = true);
    try {
      final ctrl = ref.read(goalsControllerProvider.notifier);
      final SubmitOutcome outcome = _isEdit
          ? await ctrl.update(widget.goal!.id, body)
          : await ctrl.create(body);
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

  Future<void> _delete() async {
    final ok = await confirmDialog(context,
        title: tr('Delete goal?'), message: tr('Linked tasks are kept.'));
    if (!ok) return;
    try {
      final SubmitOutcome outcome =
          await ref.read(goalsControllerProvider.notifier).delete(widget.goal!.id);
      if (mounted) {
        if (outcome == SubmitOutcome.deferred) showOfflineSaved(context);
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  bool _unsaved() => !_saving && !listEquals(_entered(), _atFirst);

  /// No question about the archive: the snack bar can take it back, and so can the
  /// archive itself. What was typed would not come back.
  Future<void> _archive() async {
    if (_unsaved() && !await askToDiscard(context)) return;
    if (!mounted) return;
    final GoalsController goals = ref.read(goalsControllerProvider.notifier);
    final Goal goal = widget.goal!;
    announceArchived(context, goal.title, goals.setStatus(goal.id, 'archived'),
        () => goals.setStatus(goal.id, goal.status));
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => UnsavedGuard(
        typed: _typed,
        unsaved: _unsaved,
        child: _form(context),
      );

  Widget _form(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(_isEdit ? 'Edit goal' : 'New goal')),
        actions: [
          if (_isEdit) ...[
            IconButton(tooltip: tr('Archive'), onPressed: _archive, icon: const Icon(Icons.archive_outlined)),
            IconButton(tooltip: tr('Delete'), onPressed: _delete, icon: const Icon(Icons.delete_outline)),
          ],
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
        children: [
          LineField(controller: _title, decoration: InputDecoration(labelText: tr('Goal title'))),
          const SizedBox(height: 12),
          TextField(
            controller: _desc,
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(labelText: tr('Notes')),
          ),
          const SizedBox(height: 20),
          LookFields(
            icon: _icon,
            color: _color,
            onIcon: (String icon) => setState(() => _icon = icon),
            onColor: (String color) => setState(() => _color = color),
          ),
          const SizedBox(height: 20),
          _label(tr('Track progress by')),
          ChoiceField<String>(
            value: _progressType,
            items: [
              DropdownMenuItem(value: 'manual', child: Text(tr('Manual percentage'))),
              DropdownMenuItem(value: 'numeric', child: Text(tr('A number (e.g. 10 books)'))),
              DropdownMenuItem(value: 'tasks', child: Text(tr('Linked tasks'))),
            ],
            onChanged: (v) => setState(() => _progressType = v ?? 'manual'),
          ),
          if (_progressType == 'numeric') ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: _number(_soFar, tr('So far'))),
                const SizedBox(width: 12),
                Expanded(child: _number(_target, tr('Target'))),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _unit,
              decoration: InputDecoration(labelText: tr('Unit')),
            ),
          ],
          if (_progressType == 'manual') ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Text(tr('Progress: ')),
                Expanded(
                  child: Slider(
                    value: _manualProgress.toDouble(),
                    max: 100,
                    divisions: 20,
                    label: '$_manualProgress%',
                    onChanged: (v) => setState(() => _manualProgress = v.round()),
                  ),
                ),
                Text('$_manualProgress%'),
              ],
            ),
          ],
          if (_progressType == 'tasks')
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                tr('Progress is derived from tasks you assign to this goal.'),
                style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ),
          const SizedBox(height: 20),
          _label(tr('Deadline')),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _pickDate,
                  icon: const Icon(Icons.event),
                  label: Text(_targetDate != null ? Dates.dayLabel(_targetDate!) : tr('No deadline')),
                ),
              ),
              if (_targetDate != null)
                IconButton(
                  tooltip: tr('Clear deadline'),
                  onPressed: () => setState(() => _targetDate = null),
                  icon: const Icon(Icons.clear),
                ),
            ],
          ),
        ],
      ),
      bottomNavigationBar: Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 8 + MediaQuery.of(context).padding.bottom),
        child: FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(height: 22, width: 22, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(tr(_isEdit ? 'Save changes' : 'Create goal')),
        ),
      ),
    );
  }

  Widget _number(TextEditingController field, String label) => TextField(
        controller: field,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(labelText: label),
      );

  Widget _label(String t) =>
      Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(t, style: const TextStyle(fontWeight: FontWeight.w600)));
}
