import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/horizons.dart';
import '../../models/task.dart';
import '../../providers/filter_provider.dart';
import '../../providers/tags_provider.dart';
import '../../providers/tasks_provider.dart';
import '../../providers/write_queue_provider.dart';
import '../../widgets/common.dart';
import '../focus/focus_button.dart';
import '../search/search_screen.dart';
import 'calendar_view.dart';
import 'matrix_view.dart';
import 'quick_add_sheet.dart';
import 'task_actions.dart';
import 'task_editor_screen.dart';
import 'tasks_drawer.dart';
import '../../core/l10n.dart';

class TasksScreen extends ConsumerStatefulWidget {
  const TasksScreen({super.key});
  @override
  ConsumerState<TasksScreen> createState() => TasksScreenState();
}

enum TaskView { list, calendar, matrix }

class TasksScreenState extends ConsumerState<TasksScreen> {
  final _scaffold = GlobalKey<ScaffoldState>();

  // View choice is local: it changes how the SAME filtered set is presented,
  // so it does not belong in the shared filter state.
  TaskView _view = TaskView.list;
  bool _searching = false;
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  /// Close the drawer. Says whether it was open.
  bool closeDrawer() {
    final ScaffoldState? scaffold = _scaffold.currentState;
    if (scaffold == null || !scaffold.isDrawerOpen) return false;
    scaffold.closeDrawer();
    return true;
  }

  /// What the back button does here first. False when there is nothing.
  bool back() {
    if (closeDrawer()) return true;
    if (!_searching) return false;
    _endFilter();
    return true;
  }

  void _endFilter() {
    _searchCtrl.clear();
    ref.read(taskFilterProvider.notifier).state =
        ref.read(taskFilterProvider).copyWith(search: '');
    setState(() => _searching = false);
  }

  String _currentTitle() {
    final f = ref.watch(taskFilterProvider);
    if (f.tagId != null) {
      final tags = ref.watch(tagsControllerProvider).valueOrNull ?? const [];
      for (final t in tags) {
        if (t.id == f.tagId) return '#${t.name}';
      }
      return tr('Tag');
    }
    final listId = ref.watch(selectedListIdProvider);
    if (listId == 'inbox') return tr('Inbox');
    if (listId != null) {
      final lists = ref.watch(allListsProvider);
      for (final l in lists) {
        if (l.id == listId) return l.name;
      }
      return tr('List');
    }
    for (final h in kHorizons) {
      if (h.key == f.horizon) return tr(h.label);
    }
    return tr('Tasks');
  }

  Future<void> _toggle(Task t) => toggleTask(context, ref, t);

  void _openEditor(Task task) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => TaskEditorScreen(task: task)));
  }

  PopupMenuItem<String> _menuItem(String value, IconData icon, String label) => PopupMenuItem(
        value: value,
        child: Row(
          children: [
            Icon(icon, size: 18),
            const SizedBox(width: 8),
            Flexible(child: Text(label)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(tasksControllerProvider);
    final filter = ref.watch(taskFilterProvider);
    final subtasksByParent = ref.watch(subtasksByParentProvider);
    final pendingStates = ref.watch(taskPendingStateProvider);

    return Scaffold(
      key: _scaffold,
      drawer: const TasksDrawer(),
      appBar: AppBar(
        title: _searching
            ? TextField(
                controller: _searchCtrl,
                autofocus: true,
                decoration: InputDecoration(
                    hintText: tr('Filter this view…'), border: InputBorder.none),
                onChanged: (v) =>
                    ref.read(taskFilterProvider.notifier).state = filter.copyWith(search: v),
              )
            : Text(_currentTitle()),
        actions: [
          if (_searching)
            IconButton(
              icon: const Icon(Icons.close),
              tooltip: tr('Stop filtering'),
              onPressed: _endFilter,
            )
          else ...[
            SearchScreen.button(context),
            // Entry point for the pomodoro timer. It lives here rather than as a
            // sixth bottom-nav destination — five is already the Material maximum
            // and six labels crowd a 360dp screen — and this is where the intent
            // starts, since a pomodoro is usually run FOR a task.
            const FocusButton(),
            // Only what is used all the time has a button of its own: with more of
            // them the title was cut off on a phone.
            PopupMenuButton<String>(
              tooltip: tr('More options'),
              onSelected: (v) {
                if (v.startsWith('view:')) {
                  setState(() => _view = TaskView.values.byName(v.substring(5)));
                  return;
                }
                if (v == 'filter') {
                  setState(() => _searching = true);
                  return;
                }
                ref.read(taskFilterProvider.notifier).state = v == 'completed'
                    ? filter.copyWith(showCompleted: !filter.showCompleted)
                    : filter.copyWith(sort: v);
              },
              itemBuilder: (_) => [
                for (final (TaskView view, String label, IconData icon) in const [
                  (TaskView.list, 'List', Icons.view_list_outlined),
                  (TaskView.calendar, 'Calendar', Icons.calendar_month_outlined),
                  (TaskView.matrix, 'Matrix', Icons.grid_view_outlined),
                ])
                  _menuItem('view:${view.name}', _view == view ? Icons.check : icon, tr(label)),
                const PopupMenuDivider(),
                // Narrows what is shown, where Search looks everywhere.
                _menuItem('filter', Icons.filter_list, tr('Filter this view')),
                _menuItem(
                  'completed',
                  filter.showCompleted ? Icons.visibility : Icons.visibility_off,
                  tr(filter.showCompleted ? 'Hide completed' : 'Show completed'),
                ),
                const PopupMenuDivider(),
                PopupMenuItem(enabled: false, child: Text(tr('Sort by'))),
                for (final e in kSortOptions.entries)
                  _menuItem(e.key, filter.sort == e.key ? Icons.check : Icons.sort, tr(e.value)),
              ],
            ),
          ],
        ],
      ),
      floatingActionButton: FloatingActionButton(
        heroTag: 'add on tasks',
        onPressed: () => QuickAddSheet.show(context),
        tooltip: tr('New task'),
        child: const Icon(Icons.add),
      ),
      body: async.when(
        loading: () => const LoadingCenter(),
        error: (e, _) => ErrorRetry(
          message: e.toString(),
          onRetry: () => ref.read(tasksControllerProvider.notifier).load(),
        ),
        data: (_) {
          final (shown: List<Task> visible, :int later) = ref.watch(listedTasksProvider);
          if (_view != TaskView.list) {
            return RefreshIndicator(
              onRefresh: () => ref.read(tasksControllerProvider.notifier).refresh(),
              child: switch (_view) {
                TaskView.calendar => CalendarView(onTap: _openEditor, onToggle: _toggle),
                _ => MatrixView(onTap: _openEditor, onToggle: _toggle),
              },
            );
          }
          return RefreshIndicator(
            onRefresh: () => ref.read(tasksControllerProvider.notifier).refresh(),
            child: visible.isEmpty && later == 0
                ? ListView(
                    children: [
                      const SizedBox(height: 120),
                      EmptyState(
                        icon: Icons.check_circle_outline,
                        title: tr('Nothing here'),
                        subtitle: tr('Add a task with the + button, or pick another list.'),
                      ),
                    ],
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
                    itemCount: visible.length + (later > 0 ? 1 : 0),
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      if (i == visible.length) return LaterLine(later);
                      final t = visible[i];
                      final subs = subtasksByParent[t.id] ?? const [];
                      final done = subs.where((s) => s.isCompleted).length;
                      return TaskRow(
                        pending: pendingStates[t.id],
                        task: t,
                        subtaskDone: done,
                        subtaskTotal: subs.length,
                        onToggle: () => _toggle(t),
                        onTap: () => _openEditor(t),
                      );
                    },
                  ),
          );
        },
      ),
    );
  }
}
