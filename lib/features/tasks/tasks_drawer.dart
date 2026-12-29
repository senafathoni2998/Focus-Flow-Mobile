import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_exception.dart';
import '../../core/offline/queue_flusher.dart';
import '../../models/saved_filter.dart';
import '../../models/task.dart';
import '../../models/task_list.dart';
import 'name_dialog.dart';
import '../../core/offline/queue_op.dart';

import '../../core/constants.dart';
import '../../core/horizons.dart';
import '../../core/saved_filter_query.dart';
import '../chat/chat_screen.dart';
import '../../providers/auth_provider.dart';
import '../../providers/filter_provider.dart';
import '../../providers/lists_provider.dart';
import '../../providers/saved_filters_provider.dart';
import '../../providers/tags_provider.dart';
import '../../widgets/common.dart';
import '../../core/l10n.dart';

class TasksDrawer extends ConsumerWidget {
  const TasksDrawer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    // By the id that the list has now, which is what a saved view has to name.
    final filter =
        ref.watch(taskFilterProvider).copyWith(listId: ref.watch(selectedListIdProvider));
    final counts = ref.watch(horizonCountsProvider);
    final lists = ref.watch(allListsProvider);
    final tags = ref.watch(tagsControllerProvider).valueOrNull ?? const [];
    final user = ref.watch(authControllerProvider).user;

    void setFilter(TaskFilter f) {
      ref.read(taskFilterProvider.notifier).state = f;
      Navigator.of(context).pop();
    }

    final smartSelected = filter.listId == null && filter.tagId == null;

    return Drawer(
      child: SafeArea(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('FocusFlow', style: Theme.of(context).textTheme.titleLarge),
                  if (user != null)
                    Text(user.displayName, style: TextStyle(color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
            _sectionLabel(context, tr('Smart Lists')),
            for (final h in kHorizons)
              ListTile(
                dense: true,
                leading: Icon(h.icon),
                title: Text(tr(h.label)),
                trailing: (counts[h.key] ?? 0) > 0
                    ? _Badge(count: counts[h.key]!)
                    : null,
                selected: smartSelected && filter.horizon == h.key,
                selectedTileColor: scheme.secondaryContainer,
                onTap: () => setFilter(filter.copyWith(horizon: h.key, listId: null, tagId: null)),
              ),
            const Divider(),
            _sectionLabel(context, tr('Lists')),
            ListTile(
              dense: true,
              leading: const Icon(Icons.inbox_outlined),
              title: Text(tr('Inbox')),
              selected: filter.listId == 'inbox',
              selectedTileColor: scheme.secondaryContainer,
              onTap: () => setFilter(filter.copyWith(horizon: 'all', listId: 'inbox', tagId: null)),
            ),
            for (final l in lists)
              ListTile(
                dense: true,
                leading: Icon(Icons.list_alt, color: semanticColor(l.color)),
                title: Text(l.name),
                selected: filter.listId == l.id,
                selectedTileColor: scheme.secondaryContainer,
                onTap: () => setFilter(filter.copyWith(horizon: 'all', listId: l.id, tagId: null)),
                trailing: IconButton(
                  tooltip: tr('Edit list {name}', {'name': l.name}),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  onPressed: () => _editList(context, ref, l),
                ),
                onLongPress: () => _editList(context, ref, l),
              ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.add),
              title: Text(tr('New list')),
              onTap: () => _createList(context, ref),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.auto_awesome_outlined),
              title: Text(tr('Assistant')),
              onTap: () {
                Navigator.pop(context);
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ChatScreen()),
                );
              },
            ),
            const Divider(),
            _sectionLabel(context, tr('Saved views')),
            ...ref.watch(savedFiltersControllerProvider).when(
              loading: () => const [
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: LinearProgressIndicator(),
                ),
              ],
              error: (e, _) => [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Text(tr('Could not load saved views.'),
                      style: TextStyle(color: Theme.of(context).colorScheme.outline)),
                ),
              ],
              data: (views) => [
                for (final v in views)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.bookmark_outline),
                    title: Text(v.name),
                    // Highlights the view you are actually looking at, which is
                    // the whole reason the query is canonicalised server-side.
                    selected: filterMatchesQuery(filter, v.query),
                    onTap: () => setFilter(decodeFilter(v.query, base: filter)),
                    trailing: IconButton(
                      tooltip: tr('Delete saved view {name}', {'name': v.name}),
                      icon: const Icon(Icons.delete_outline, size: 18),
                      onPressed: () => _deleteView(context, ref, v),
                    ),
                    onLongPress: () => _deleteView(context, ref, v),
                  ),
              ],
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.bookmark_add_outlined),
              title: Text(tr('Save current view')),
              onTap: () => _saveCurrentView(context, ref, filter),
            ),
            if (tags.isNotEmpty) ...[
              const Divider(),
              _sectionLabel(context, tr('Tags')),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final tag in tags)
                      GestureDetector(
                        onLongPress: () => _editTag(context, ref, tag),
                        child: FilterChip(
                          avatar: tag.color == null
                              ? null
                              : CircleAvatar(backgroundColor: semanticColor(tag.color)),
                          label: Text('#${tag.name}'),
                          selected: filter.tagId == tag.id,
                          onSelected: (_) => setFilter(
                              filter.copyWith(horizon: 'all', listId: null, tagId: tag.id)),
                          // The pencil that lists have. A chip's one button beside
                          // itself is called the delete button.
                          deleteIcon: const Icon(Icons.edit_outlined, size: 18),
                          deleteButtonTooltipMessage: tr('Edit tag {name}', {'name': tag.name}),
                          onDeleted: () => _editTag(context, ref, tag),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _editList(BuildContext context, WidgetRef ref, TaskList l) async {
    final lists = ref.read(listsControllerProvider.notifier);
    final bool delete = await showNameDialog(
      context,
      what: 'list',
      name: l.name,
      color: l.color,
      save: (String? name, String? color) async {
        if (isLocalId(l.id)) {
          throw ApiException(tr('This list has not been sent yet, so it cannot be changed.'),
              hadResponse: true);
        }
        await lists.update(l.id, name: name, color: color);
      },
    );
    if (!delete || !context.mounted) return;
    final ok = await confirmDialog(context,
        title: tr('Delete list'),
        message: tr('Delete "{name}"? Its tasks move to the Inbox.', {'name': l.name}));
    if (!ok) return;
    try {
      final outcome = await lists.delete(l.id);
      if (outcome == SubmitOutcome.deferred && context.mounted) showOfflineSaved(context);
      if (ref.read(taskFilterProvider).listId == l.id) {
        ref.read(taskFilterProvider.notifier).state = const TaskFilter();
      }
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  Future<void> _editTag(BuildContext context, WidgetRef ref, Tag tag) async {
    final tags = ref.read(tagsControllerProvider.notifier);
    final bool delete = await showNameDialog(
      context,
      what: 'tag',
      name: tag.name,
      color: tag.color,
      save: (String? name, String? color) => tags.rename(tag.id, name: name, color: color),
    );
    if (!delete || !context.mounted) return;
    final ok = await confirmDialog(context,
        title: tr('Delete tag'),
        message: tr('Delete #{name}? It will be removed from all tasks.', {'name': tag.name}));
    if (!ok) return;
    try {
      await tags.delete(tag.id);
      if (ref.read(taskFilterProvider).tagId == tag.id) {
        ref.read(taskFilterProvider.notifier).state = const TaskFilter();
      }
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  Future<void> _deleteView(BuildContext context, WidgetRef ref, SavedFilter v) async {
    final ok = await confirmDialog(context,
        title: tr('Delete saved view'),
        message: tr('Delete "{name}"? Your tasks are not affected.', {'name': v.name}));
    if (!ok) return;
    try {
      await ref.read(savedFiltersControllerProvider.notifier).delete(v.id);
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  Future<void> _createList(BuildContext context, WidgetRef ref) async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('New list')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(hintText: tr('List name')),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: Text(tr('Create'))),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    try {
      final outcome = await ref.read(listsControllerProvider.notifier).create(name);
      if (outcome == SubmitOutcome.deferred && context.mounted) showOfflineSaved(context);
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  Widget _sectionLabel(BuildContext context, String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text(text,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );
}

class _Badge extends StatelessWidget {
  const _Badge({required this.count});
  final int count;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text('$count', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
    );
  }
}

/// Name and store the current filter as a saved view.
///
/// The name is required and must be unique per user; the server enforces that
/// with a unique index and answers 409, which is surfaced verbatim rather than
/// being flattened into a generic failure — "you already have a view called
/// Today" is actionable, "could not save" is not.
Future<void> _saveCurrentView(BuildContext context, WidgetRef ref, TaskFilter filter) async {
  if (isLocalId(filter.listId ?? '')) {
    showError(context, tr('This list has not been sent yet, so a view of it cannot be saved.'));
    return;
  }
  final controller = TextEditingController();
  final name = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Save current view')),
      content: TextField(
        controller: controller,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
            labelText: tr('Name'), hintText: tr('e.g. This month, high priority')),
        onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, controller.text.trim()),
          child: Text(tr('Save')),
        ),
      ],
    ),
  );
  if (name == null || name.isEmpty) return;

  try {
    await ref.read(savedFiltersControllerProvider.notifier).create(
          name: name,
          query: encodeFilter(filter),
        );
    if (context.mounted) showInfo(context, tr('Saved "{name}"', {'name': name}));
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}
