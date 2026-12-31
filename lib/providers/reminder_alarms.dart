import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../background.dart';
import '../core/notifications.dart';
import '../core/offline/queue_op.dart';
import '../core/reminders.dart';
import '../models/task.dart';
import 'auth_provider.dart';
import 'session_provider.dart';
import 'tasks_provider.dart';
import 'write_queue_provider.dart';

/// Has Android ring for the reminders that are to come, as far as this phone knows them,
/// so that they come with the app closed as well.
///
/// Watches what the home-screen widget watches, waiting changes included: a task that was
/// finished without a signal must not ring, and one that was made without one must.
final reminderAlarmsProvider = Provider<void>((ref) {
  if (ref.watch(_statusProvider) != AuthStatus.authenticated) return;
  // Real data or nothing: a list that failed to load has no reminders either.
  final List<Task>? server = ref.watch(tasksControllerProvider).valueOrNull;
  if (server == null) return;
  // With leave to ring on the second, which can be given later, all are set again.
  ref.watch(ringsOnTimeProvider);
  final List<QueuedOp> waiting = ref.watch(pendingOpsProvider);
  final List<QueuedOp> refused = ref.watch(deadOpsProvider);
  final Map<String, String> ids = ref.watch(queueIdMapProvider);
  final TasksController tasks = ref.read(tasksControllerProvider.notifier);
  Future<DateTime?> ring() =>
      ringFor(server, waiting: waiting, refused: refused, ids: ids, asOf: tasks.askedAt);
  bool over = false;
  ref.onDispose(() => over = true);
  unawaited(ring().then((DateTime? since) async {
    // The check in the background has heard more than this list says. With that in it, all
    // of this runs again. So it does after any change, and then this one is out of date.
    if (since != null && !await tasks.takeNews(since) && !over) await ring();
  }));
});

/// Who is signed in is known here, and so whether the closed app has anything to ask for.
final _statusProvider = Provider<AuthStatus>((ref) {
  final AuthStatus status = ref.watch(authControllerProvider.select((s) => s.status));
  if (status != AuthStatus.unknown) askNowAndThen(status == AuthStatus.authenticated);
  // Also when that was done from the web. Whoever signs out here takes more along.
  if (status == AuthStatus.unauthenticated) NotificationService.instance.stopReminding();
  return status;
});
