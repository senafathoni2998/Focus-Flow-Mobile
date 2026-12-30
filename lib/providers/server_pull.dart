import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_exception.dart';
import '../core/date_format.dart';
import '../core/offline/queue_flusher.dart';
import '../data/sync_repository.dart';
import '../models/habit.dart';
import 'dashboard_provider.dart';
import 'filter_provider.dart';
import 'goals_provider.dart';
import 'habits_provider.dart';
import 'lists_provider.dart';
import 'providers.dart';
import 'saved_filters_provider.dart';
import 'server_list_controller.dart';
import 'session_provider.dart';
import 'tags_provider.dart';
import 'tasks_provider.dart';
import 'today_provider.dart';
import 'write_queue_provider.dart';

/// Asks the server what changed, and puts it under what the screens show.
///
/// ONE delta request, not a full GET per list. It is small enough to send every
/// time the app comes back to the front, and it returns the deletions too, which
/// no list endpoint can express. After the queue has been sent it also brings back
/// everything the queue could only guess at: order, label ids, a repeating task's
/// next date, and rows the server changed along with the ones we wrote.
class ServerPull {
  ServerPull(this._ref);

  final Ref _ref;
  Future<void>? _running;
  bool _again = false;

  /// One at a time, and once more if asked meanwhile: two answers crossing on
  /// their way back would put the older one on top.
  Future<void> pull() {
    _again = true;
    return _running ??= _pullAll().whenComplete(() => _running = null);
  }

  /// The server answers again, while the screens still show what was on disk.
  /// Nothing else would ask for the rest until the user changed tabs.
  ///
  /// Not during a pull. Where `GET /sync` is missing or broken, that asks for each
  /// list instead, and one of those failing with the next one coming through would
  /// start the whole round again, a hundred requests a second.
  void serverIsBack() {
    if (_running == null) unawaited(pull());
  }

  Future<void> _pullAll() async {
    while (_again) {
      _again = false;
      await _pullOnce();
    }
  }

  Future<void> _pullOnce() async {
    final QueueFlusher queue = _ref.read(queueFlusherProvider);
    final String? account = queue.account;
    if (account == null) return;

    final DateTime asked = _ref.read(clockProvider)();
    final SyncDelta delta;
    try {
      delta = await _ref.read(syncRepositoryProvider).since(queue.syncCursor);
    } on ApiException catch (e) {
      if (queue.account != account) return;
      if (!e.hadResponse) {
        // What is on screen may be old by now. Saying so also gets this asked
        // again once anything reaches the server: see apiClientProvider.
        _ref.read(servingCacheProvider.notifier).state = true;
      } else if (!e.isUnauthorized) {
        await Future.wait(<Future<void>>[
          for (final ServerListController<Object> list in _lists) list.refresh(),
        ]);
      }
      return;
    }
    // Signed out while it was on its way, and perhaps somebody else in. This is
    // the other account's data.
    if (queue.account != account) return;

    Set<String> gone(String type) => <String>{
          for (final ({String id, String type}) d in delta.deleted)
            if (d.type == type) d.id,
        };
    final bool full = delta.full;
    // Before it is applied: whoever watches the list wants to know how old it is.
    final TasksController tasks = _ref.read(tasksControllerProvider.notifier)..askedAt = asked;
    final List<bool> landed = await Future.wait(<Future<bool>>[
      tasks.applyServerDelta(delta.tasks, gone('task'), full: full),
      tasks.forget(<String>{...gone('tag'), ...gone('list'), ...gone('goal')}),
      _ref
          .read(listsControllerProvider.notifier)
          .applyServerDelta(delta.lists, gone('list'), full: full),
      _ref
          .read(tagsControllerProvider.notifier)
          .applyServerDelta(delta.tags, gone('tag'), full: full),
      _ref
          .read(goalsControllerProvider.notifier)
          .applyServerDelta(delta.goals, gone('goal'), full: full),
      _ref
          .read(habitsControllerProvider.notifier)
          .applyServerDelta(delta.habits, gone('habit'), full: full),
      _ref
          .read(savedFiltersControllerProvider.notifier)
          .applyServerDelta(delta.savedFilters, gone('savedFilter'), full: full),
    ]);
    if (queue.account != account) return;
    _ref.read(servingCacheProvider.notifier).state = false;

    // The list or label being looked at is gone, and an empty screen with its
    // name on it would be all that is left.
    if (gone('list').contains(_ref.read(selectedListIdProvider)) ||
        gone('tag').contains(_ref.read(taskFilterProvider).tagId)) {
      _ref.read(taskFilterProvider.notifier).state = const TaskFilter();
    }

    if (delta.sessionsChanged) {
      _ref.invalidate(recentSessionsProvider);
      unawaited(_ref.read(dashboardControllerProvider.notifier).refresh());
      if (!full) unawaited(tasks.refresh());
    }

    // A new day ends a streak or lets it go on without the habit being changed.
    final HabitsController habits = _ref.read(habitsControllerProvider.notifier);
    final String today = Dates.ymd(_ref.read(todayProvider));
    if (habits.held.any((Habit h) => h.stats.isBefore(today))) unawaited(habits.refresh());

    // Only now, and only if all of it landed: the next request asks for what came
    // after this point, so anything skipped here would never be sent again.
    if (landed.every((bool ok) => ok)) await queue.advanceSyncCursor(delta.serverTime);
  }

  List<ServerListController<Object>> get _lists => <ServerListController<Object>>[
        _ref.read(tasksControllerProvider.notifier),
        _ref.read(listsControllerProvider.notifier),
        _ref.read(tagsControllerProvider.notifier),
        _ref.read(goalsControllerProvider.notifier),
        _ref.read(habitsControllerProvider.notifier),
        _ref.read(savedFiltersControllerProvider.notifier),
      ];
}

final serverPullProvider = Provider<ServerPull>((ref) => ServerPull(ref));
