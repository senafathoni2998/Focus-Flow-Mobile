import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n.dart';
import '../../models/task.dart';
import '../../providers/tasks_provider.dart';
import '../../widgets/common.dart';
import '../search/search_screen.dart';
import '../settings/settings_screen.dart';
import '../shell/shell_page.dart';
import '../tasks/quick_add_sheet.dart';
import '../tasks/task_actions.dart';
import '../tasks/task_editor_screen.dart';
import '../tasks/week_view.dart';

/// The days to come, as time.
class UpcomingScreen extends ConsumerWidget {
  const UpcomingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = ref.watch(tasksControllerProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Upcoming')),
        actions: [
          SearchScreen.button(context),
          IconButton(
            tooltip: tr('Hours a day'),
            icon: const Icon(Icons.more_time),
            onPressed: () => ShellPage.open(context, MorePage.settings,
                child: const SettingsScreen(toHours: true)),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        heroTag: 'add on upcoming',
        onPressed: () => QuickAddSheet.show(context, from: QuickAddFrom.elsewhere),
        tooltip: tr('New task'),
        child: const Icon(Icons.add),
      ),
      body: tasks.when(
        skipError: tasks.hasValue,
        loading: () => const LoadingCenter(),
        error: (e, _) => ErrorRetry(
          message: e.toString(),
          onRetry: () => ref.read(tasksControllerProvider.notifier).load(),
        ),
        data: (_) => RefreshIndicator(
          onRefresh: () => ref.read(tasksControllerProvider.notifier).refresh(),
          child: WeekView(
            onTap: (Task t) => Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => TaskEditorScreen(task: t))),
            onToggle: (Task t) => toggleTask(context, ref, t),
          ),
        ),
      ),
    );
  }
}
