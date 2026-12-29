import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/offline/queue_flusher.dart';
import '../core/offline/queue_op.dart';
import '../core/offline/task_overlay.dart';
import '../core/offline/write_queue_store.dart';
import '../models/kept_focus.dart';
import 'providers.dart';
import 'goals_provider.dart';
import 'habits_provider.dart';
import 'lists_provider.dart';
import 'server_list_controller.dart';
import 'server_pull.dart';
import 'tasks_provider.dart';

/// Riverpod wiring for the offline write queue.
///
/// The flusher owns the truth; these StateProviders are a projection of it that
/// widgets can watch. They are only ever written from the flusher's `onChanged`,
/// never by the UI.

final writeQueueStoreProvider =
    Provider<WriteQueueStore>((ref) => WriteQueueStore());

final pendingOpsProvider =
    StateProvider<List<QueuedOp>>((ref) => const <QueuedOp>[]);
final deadOpsProvider = StateProvider<List<QueuedOp>>((ref) => const <QueuedOp>[]);
final queueIdMapProvider =
    StateProvider<Map<String, String>>((ref) => const <String, String>{});
final inFlightOpIdProvider = StateProvider<String?>((ref) => null);
final queueStateProvider = StateProvider<FlushState>((ref) => FlushState.idle);

/// Set when a queue file could not be parsed and was moved aside. The work in it
/// is gone from the app; saying so is the least we owe the user.
final queueCorruptedProvider = StateProvider<bool>((ref) => false);

/// The focus session that was under way when the app was closed. Its timer is in
/// session_provider.dart; this is only what the file says.
final keptFocusProvider = StateProvider<KeptFocus?>((ref) => null);

/// Failures dropped to stay under the dead-letter cap. See QueueDoc.droppedDead.
final droppedDeadProvider = StateProvider<int>((ref) => 0);

final queueFlusherProvider = Provider<QueueFlusher>((ref) {
  final ApiClient api = ref.watch(apiClientProvider);
  final QueueFlusher flusher = QueueFlusher(
    store: ref.watch(writeQueueStoreProvider),
    transport: ApiClientTransport(api),
    // Read at call time, not captured: the whole point is to notice that the
    // signed-in user CHANGED while a flush was in flight.
    currentUserId: () => ref.read(tokenStorageProvider).getUserId(),
    onChanged: (QueueDoc doc, String? inFlightOpId, FlushState state,
        bool recoveredFromCorruption) {
      ref.read(pendingOpsProvider.notifier).state = doc.ops;
      ref.read(deadOpsProvider.notifier).state = doc.dead;
      ref.read(queueIdMapProvider.notifier).state = doc.idMap;
      ref.read(inFlightOpIdProvider.notifier).state = inFlightOpId;
      ref.read(queueStateProvider.notifier).state = state;
      ref.read(queueCorruptedProvider.notifier).state = recoveredFromCorruption;
      ref.read(droppedDeadProvider.notifier).state = doc.droppedDead;
      ref.read(keptFocusProvider.notifier).state = doc.focus;
    },
    versionUnder: (Map<String, dynamic> task) =>
        ref.read(tasksControllerProvider.notifier).versionUnder(task),
    versionUnderMove: (Map<String, dynamic> task) =>
        ref.read(tasksControllerProvider.notifier).versionUnder(task, moved: true),
    // Into server truth in the same turn the op leaves the queue, so that nothing
    // blinks out, or back in, until the pull that follows. That pull can fail.
    onSent: (QueuedOp op, String id, Map<String, dynamic>? row) {
      final ServerListController<Object> list;
      switch (op.entity) {
        case OpEntity.task:
          list = ref.read(tasksControllerProvider.notifier);
        case OpEntity.list:
          list = ref.read(listsControllerProvider.notifier);
        case OpEntity.goal:
          list = ref.read(goalsControllerProvider.notifier);
        case OpEntity.habit:
          list = ref.read(habitsControllerProvider.notifier);
        case OpEntity.session:
          // Nothing to fold. The focus timer runs off local state and its
          // complete/cancel ops reference the session by its LOCAL id, which the
          // queue resolves from the id map — so the server id is never needed on
          // screen. The 7-day summary is refreshed on drain instead.
          return;
      }
      if (op.kind == OpKind.restoreTask) {
        // Answered without the rows, so the ones that were deleted go back until
        // the pull brings the server's.
        final Map<String, String> ids = ref.read(queueIdMapProvider);
        for (final Object? gone in op.body?['rows'] as List<dynamic>? ?? const <dynamic>[]) {
          final Map<String, dynamic> task = Map<String, dynamic>.from(gone as Map);
          task['id'] = ids[task['id']] ?? task['id'];
          task['parentTaskId'] = ids[task['parentTaskId']] ?? task['parentTaskId'];
          list.upsertFromServer(task);
        }
      } else if (op.removes) {
        unawaited(list.drop(id));
        if (op.kind == OpKind.deleteList || op.kind == OpKind.deleteGoal) {
          unawaited(ref.read(tasksControllerProvider.notifier).forget(<String>{id}));
        }
      } else if (row != null) {
        list.upsertFromServer(row);
      }
      // Anything else was only told that it worked. A step of progress is NOT
      // added here: when its first answer was lost, the goal held by now may have
      // it already, and nothing would ever correct the sum.
    },
    // Everything the queue guessed at locally is only knowable from the server, so
    // reconcile once it is empty rather than after each op.
    onDrained: (_) => unawaited(ref.read(serverPullProvider).pull()),
  );
  // Any 2xx from any verb means there is a network again.
  api.onNetworkOk = flusher.networkIsBack;
  ref.onDispose(flusher.dispose);
  return flusher;
});

/// Pending + failed. What the Settings row and the app-bar badge count.
final unsentCountProvider = Provider<int>((ref) =>
    ref.watch(pendingOpsProvider).length + ref.watch(deadOpsProvider).length);

/// Whether the change whose turn it is has been waiting for a while. Most are through in
/// a moment, and a line that flashes up for each of them only draws the eye.
final slowToSendProvider = Provider<bool>((ref) {
  final String? next = ref.watch(
      pendingOpsProvider.select((List<QueuedOp> ops) => ops.firstOrNull?.id));
  if (next == null) return false;
  final Timer timer = Timer(const Duration(seconds: 2), () => ref.state = true);
  ref.onDispose(timer.cancel);
  return false;
});

final failedCountProvider =
    Provider<int>((ref) => ref.watch(deadOpsProvider).length);

/// Row badges, keyed by id within ONE entity's namespace.
///
/// Separate maps per entity on purpose: tasks and lists have independent id
/// spaces, so a single flat map would put a list id somewhere a task lookup
/// could find it.
Map<String, PendingState> _badges(Ref ref, OpEntity entity) =>
    pendingStateByEntityId(
      entity,
      ref.watch(pendingOpsProvider),
      ref.watch(deadOpsProvider),
      ref.watch(inFlightOpIdProvider),
      ref.watch(queueIdMapProvider),
    );

final taskPendingStateProvider =
    Provider<Map<String, PendingState>>((ref) => _badges(ref, OpEntity.task));

final listPendingStateProvider =
    Provider<Map<String, PendingState>>((ref) => _badges(ref, OpEntity.list));

final habitPendingStateProvider =
    Provider<Map<String, PendingState>>((ref) => _badges(ref, OpEntity.habit));
