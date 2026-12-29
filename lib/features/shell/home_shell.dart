import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/dashboard_provider.dart';
import '../../providers/goals_provider.dart';
import '../../providers/habits_provider.dart';
import '../../providers/lists_provider.dart';
import '../../providers/saved_filters_provider.dart';
import '../../providers/server_pull.dart';
import '../../providers/tags_provider.dart';
import '../../providers/providers.dart';
import '../../core/offline/queue_flusher.dart';
import '../../providers/write_queue_provider.dart';
import '../../providers/share_provider.dart';
import '../../providers/tasks_provider.dart';
import '../../providers/today_provider.dart';
import '../habits/habits_screen.dart';
import '../more/more_screen.dart';
import '../settings/unsent_changes_screen.dart';
import '../tasks/task_editor_screen.dart';
import '../tasks/tasks_screen.dart';
import '../today/today_screen.dart';
import '../upcoming/upcoming_screen.dart';
import 'shell_page.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});
  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> with WidgetsBindingObserver {
  /// Whether the app has been off the screen. A permission dialog or the
  /// notification shade passing over it also ends in `resumed`, and is not that.
  bool _wasAway = false;

  /// Guards against opening the editor twice for one share: build() and the
  /// ref.listen below can both reach _consumePendingShare in the same frame,
  /// and the pending value is not cleared until the post-frame callback runs.
  bool _openingShare = false;

  final _tasks = GlobalKey<TasksScreenState>();

  /// In the order of [ShellTab].
  late final List<Widget> _screens = [
    const TodayScreen(),
    const UpcomingScreen(),
    TasksScreen(key: _tasks),
    const HabitsScreen(),
    const MoreScreen(),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden) _wasAway = true;
    if (state != AppLifecycleState.resumed) return;
    // The cheapest reliable "the network may be back" signal there is: no package,
    // no permission, no polling. The other one is any request that succeeds.
    ref.read(queueFlusherProvider).kick();
    if (!_wasAway) return;
    _wasAway = false;
    final DateTime before = ref.read(todayProvider);
    ref.invalidate(todayProvider);
    // If it is another day by now, the listener in build() has done it.
    if (ref.read(todayProvider) == before) _catchUp();
  }

  void _catchUp() {
    unawaited(ref.read(serverPullProvider).pull());
    // Settings changed on the web never show up as a change.
    ref.read(authControllerProvider.notifier).refreshUser();
    // Nor do check-ins made elsewhere, the percent of a goal counted from its
    // tasks and the figures on Overview, so what shows those loads again. The
    // pull brings the tasks.
    switch (ref.read(shellTabProvider)) {
      case ShellTab.today:
        ref.read(habitsControllerProvider.notifier).refresh();
        ref.read(dashboardControllerProvider.notifier).refresh();
      case ShellTab.upcoming:
        ref.read(dashboardControllerProvider.notifier).refresh(); // focus done today
      case ShellTab.habits:
        ref.read(habitsControllerProvider.notifier).refresh();
      case ShellTab.tasks || ShellTab.more:
        break;
    }
    // And the pages that lie over the tabs.
    ref.read(catchUpProvider.notifier).state++;
  }

  void _onSelect(ShellTab tab) {
    // The bar is not covered by it, and it would still lie over the tasks later.
    _tasks.currentState?.closeDrawer();
    ref.read(shellTabProvider.notifier).state = tab;
    _refresh(tab);
  }

  /// What is open over the tasks goes first, and then any tab goes to Today. Only from
  /// there does the back button leave the app.
  void _back() {
    if (ref.read(shellTabProvider) == ShellTab.tasks && _tasks.currentState!.back()) return;
    _onSelect(ShellTab.today);
  }

  /// Pull fresh data for a tab (cheap, keeps derived views current).
  void _refresh(ShellTab tab) {
    void tasks() {
      ref.read(tasksControllerProvider.notifier).refresh();
      // These were fetched once per process in their constructors with no
      // refresh path at all, so a tag created implicitly through the task
      // editor never showed up as a filter chip or a suggestion until the app was
      // restarted — and the user retyped it, creating case-variant duplicates.
      ref.read(tagsControllerProvider.notifier).refresh();
      ref.read(listsControllerProvider.notifier).refresh();
    }

    // Bootstrap may have opened the app optimistically without a profile
    // (backend restarting → 502, not 401). It holds the focus goal and the hours
    // of a day as well.
    void profile() => ref.read(authControllerProvider.notifier).refreshUser();

    switch (tab) {
      case ShellTab.today:
        tasks();
        ref.read(habitsControllerProvider.notifier).refresh();
        ref.read(dashboardControllerProvider.notifier).refresh();
        profile();
      case ShellTab.upcoming:
        tasks();
        ref.read(dashboardControllerProvider.notifier).refresh();
        profile();
      case ShellTab.tasks:
        tasks();
        ref.read(savedFiltersControllerProvider.notifier).refresh();
      case ShellTab.habits:
        ref.read(habitsControllerProvider.notifier).refresh();
      case ShellTab.more:
        break; // each page asks for itself
    }
  }

  /// Open the editor for a share, and only then clear it.
  ///
  /// Clearing first would lose the text if the push failed; clearing after means
  /// the worst case is the editor opening twice, which the user can simply
  /// cancel. Consumed here rather than in the provider because this is the first
  /// point at which a Navigator exists AND the user is known to be signed in.
  void _consumePendingShare() {
    if (_openingShare) return;
    final pending = ref.read(pendingSharedTaskProvider);
    if (pending == null) return;
    _openingShare = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        _openingShare = false;
        return;
      }
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => TaskEditorScreen(
          presetTitle: pending.title,
          presetDescription: pending.description,
        ),
      ));
      ref.read(pendingSharedTaskProvider.notifier).state = null;
      _openingShare = false;
    });
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
        // Android closes the app by itself unless it is told that there is a use for
        // the button here. An open drawer alone does not tell it.
        canPop: ref.watch(shellTabProvider) == ShellTab.today,
        onPopInvokedWithResult: (bool left, _) {
          if (!left) _back();
        },
        child: _shell(context),
      );

  Widget _shell(BuildContext context) {
    ref.listen(todayProvider, (_, __) => _catchUp());
    // Loaded from the start, so that search has them, and a copy is on the phone
    // for when there is no signal.
    ref.listen(goalsControllerProvider, (_, __) {});
    // Fires for a share that arrives while the app is already open...
    ref.listen(pendingSharedTaskProvider, (_, next) {
      if (next != null) _consumePendingShare();
    });
    // ...and this covers the cold start, where the share was already waiting
    // before this widget existed.
    _consumePendingShare();

    final int index = ref.watch(shellTabProvider).index;

    // Showing data read from disk because the server was unreachable. Said out
    // loud: a screen that looks completely normal while being hours stale is the
    // worst way for an offline cache to behave.
    final servingCache = ref.watch(servingCacheProvider);
    final unsent = ref.watch(unsentCountProvider);
    final failed = ref.watch(failedCountProvider);
    // Stale reads and unsent writes are different problems and get different
    // wording. Showing only the read banner while writes pile up unsent would be
    // the more dangerous silence of the two.
    final queueState = ref.watch(queueStateProvider);
    final held =
        queueState == FlushState.pausedOffline || queueState == FlushState.pausedAuth;
    final showBanner = servingCache ||
        failed > 0 ||
        unsent > 0 && (held || ref.watch(slowToSendProvider));
    // "Sending" is only true while the flusher is actually running. Switching on
    // airplane mode without changing tabs leaves servingCache false (nothing has
    // tried a cached read yet), so the old wording announced that writes were
    // going out at the exact moment nothing could.
    final waiting = queueState != FlushState.running;
    final bannerText = failed > 0
        ? tr.count(failed, "1 change couldn't be saved", "{n} changes couldn't be saved")
        : unsent > 0
            ? (queueState == FlushState.pausedAuth
                ? tr.count(unsent, '1 change waiting — sign in to send',
                    '{n} changes waiting — sign in to send')
                : waiting
                    ? tr.count(unsent, 'Offline — 1 change waiting', 'Offline — {n} changes waiting')
                    : tr.count(unsent, 'Sending 1 change…', 'Sending {n} changes…'))
            : tr('Offline — showing saved data');

    return Scaffold(
      body: Column(
        children: [
          Expanded(child: IndexedStack(index: index, children: _screens)),
          // Below the screen. It comes and goes with the signal, and above it moved
          // everything from under the finger of whoever was about to tap.
          if (showBanner)
            Material(
              color: failed > 0
                  ? Theme.of(context).colorScheme.errorContainer
                  : Theme.of(context).colorScheme.secondaryContainer,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    children: [
                      Icon(
                        failed > 0
                            ? Icons.error_outline
                            : (unsent > 0
                                ? Icons.cloud_upload_outlined
                                : Icons.cloud_off_outlined),
                        size: 16,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          bannerText,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      if (unsent > 0)
                        TextButton(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute(
                                builder: (_) => const UnsentChangesScreen()),
                          ),
                          child: Text(tr('View')),
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: MediaQuery.withClampedTextScaling(
        // A fifth of the width has room for "Upcoming" on one line and no more.
        // The labels say the same when held.
        // "Mendatang" and "Kebiasaan" are a letter longer than "Upcoming".
        maxScaleFactor:
            (MediaQuery.sizeOf(context).width / 5 / (tr.isIndonesian ? 68 : 60)).clamp(1.0, 1.3),
        child: Theme(
        // And on a narrow phone they need the letters close together.
        data: Theme.of(context).copyWith(
            textTheme: Theme.of(context).textTheme.copyWith(
                labelMedium: Theme.of(context)
                    .textTheme
                    .labelMedium
                    ?.copyWith(letterSpacing: tr.isIndonesian ? 0 : null))),
        child: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: (int i) => _onSelect(ShellTab.values[i]),
        destinations: [
          NavigationDestination(
              icon: const Icon(Icons.today_outlined),
              selectedIcon: const Icon(Icons.today),
              label: tr('Today')),
          NavigationDestination(
              icon: const Icon(Icons.date_range_outlined),
              selectedIcon: const Icon(Icons.date_range),
              label: tr('Upcoming')),
          NavigationDestination(
              icon: const Icon(Icons.check_circle_outline),
              selectedIcon: const Icon(Icons.check_circle),
              label: tr('Tasks')),
          NavigationDestination(
              icon: const Icon(Icons.local_fire_department_outlined),
              selectedIcon: const Icon(Icons.local_fire_department),
              label: tr('Habits')),
          NavigationDestination(
              icon: const Icon(Icons.more_horiz),
              selectedIcon: const Icon(Icons.more_horiz),
              label: tr('More')),
        ],
        ),
        ),
      ),
    );
  }
}
