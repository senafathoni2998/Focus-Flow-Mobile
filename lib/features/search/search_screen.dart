import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/search.dart';
import '../../models/task.dart';
import '../../providers/filter_provider.dart';
import '../../providers/providers.dart';
import '../../widgets/common.dart';
import '../goals/goals_screen.dart';
import '../habits/habit_detail_screen.dart';
import '../tasks/task_editor_screen.dart';
import '../../core/l10n.dart';

/// Search everything on the phone, so that nobody has to know first where a thing is.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  /// The button that leads here.
  static Widget button(BuildContext context) => IconButton(
        tooltip: tr('Search'),
        icon: const Icon(Icons.search),
        onPressed: () => Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => const SearchScreen())),
      );

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  String _query = '';

  void _push(Widget screen) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

  void _open(SearchHit hit) {
    switch (hit.kind) {
      case SearchKind.task:
        final List<Task> tasks = ref.read(allTasksProvider);
        final Task task = tasks.firstWhere((Task t) => t.id == hit.id);
        // A step opens with its task.
        _push(TaskEditorScreen(
            task: tasks.where((Task t) => t.id == task.parentTaskId).firstOrNull ?? task));
      case SearchKind.goal:
        _push(GoalEditorScreen(
            goal: ref.read(allGoalsProvider).firstWhere((g) => g.id == hit.id)));
      case SearchKind.habit:
        _push(HabitDetailScreen(habitId: hit.id));
      case SearchKind.list:
        final TaskFilter filter = ref.read(taskFilterProvider);
        ref.read(taskFilterProvider.notifier).state =
            filter.copyWith(horizon: 'all', listId: hit.id, tagId: null, search: '');
        ref.read(shellTabProvider.notifier).state = ShellTab.tasks;
        Navigator.of(context).popUntil((Route<dynamic> route) => route.isFirst);
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<SearchHit> hits = searchAll(
      _query,
      tasks: ref.watch(allTasksProvider),
      goals: ref.watch(allGoalsProvider),
      habits: ref.watch(allHabitsProvider),
      lists: ref.watch(allListsProvider),
    );
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
              hintText: tr('Tasks, goals, habits, lists'), border: InputBorder.none),
          onChanged: (String v) => setState(() => _query = v),
        ),
      ),
      body: hits.isEmpty
          ? EmptyState(
              icon: Icons.search,
              title: _query.trim().length < kMinSearch
                  ? tr('Type at least {n} characters.', {'n': kMinSearch})
                  : tr('No matches.'),
            )
          : ListView.builder(
              padding: const EdgeInsets.only(bottom: 24),
              itemCount: hits.length,
              itemBuilder: (_, int i) {
                final SearchHit hit = hits[i];
                final (IconData icon, String kind) = switch (hit.kind) {
                  SearchKind.task => (Icons.check_circle_outline, tr('Task')),
                  SearchKind.goal => (Icons.flag_outlined, tr('Goal')),
                  SearchKind.habit => (Icons.local_fire_department_outlined, tr('Habit')),
                  SearchKind.list => (Icons.list_alt, tr('List')),
                };
                return ListTile(
                  leading: hit.icon == null
                      ? Icon(icon)
                      : ExcludeSemantics(
                          child: Text(hit.icon!, style: const TextStyle(fontSize: 20))),
                  title: Text(hit.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: hit.subtitle == null ? null : Text(hit.subtitle!),
                  trailing: Text(kind, style: Theme.of(context).textTheme.labelSmall),
                  onTap: () => _open(hit),
                );
              },
            ),
    );
  }
}
