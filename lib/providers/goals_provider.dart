import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/goal.dart';
import '../core/offline/goal_overlay.dart';
import '../core/offline/queue_flusher.dart';
import '../core/offline/queue_op.dart';
import 'providers.dart';
import 'server_list_controller.dart';
import 'write_queue_provider.dart';

/// The goals the server knows, archived ones left out as `GET /goals` does.
/// Pending writes are folded on top in [allGoalsProvider].
class GoalsController extends ServerListController<Goal> {
  GoalsController(super.ref);

  QueueFlusher get _queue => ref.read(queueFlusherProvider);

  @override
  Future<List<Goal>> fetch() => ref.read(goalRepositoryProvider).list();
  @override
  Future<void> saveCopy(List<Goal> rows) => ref.read(goalRepositoryProvider).saveCopy(rows);
  @override
  Goal parse(Map<String, dynamic> row) => Goal.fromJson(row);
  @override
  String idOf(Goal row) => row.id;
  @override
  bool belongs(Goal row) => row.status != 'archived';

  /// A write is answered without the progress and the task counts, which the server
  /// works out for the list. As it stands, a goal would be back at 0% until the next
  /// pull.
  @override
  void upsertFromServer(Map<String, dynamic> json) {
    final Goal? before = held.where((Goal g) => g.id == json['id']).firstOrNull;
    final Map<String, dynamic>? was = before?.toJson();
    super.upsertFromServer(withRecomputedProgress(<String, dynamic>{...?was, ...json},
        from: json['progress'] is Map ? null : was));
  }

  String _titleOf(String id) {
    for (final g in held) {
      if (g.id == id) return g.title;
    }
    return '';
  }

  int get _now => DateTime.now().millisecondsSinceEpoch;

  Future<SubmitOutcome> create(Map<String, dynamic> body) async {
    final op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.createGoal,
      target: '',
      assigns: newLocalId(),
      body: body,
      // Mandatory: POST /goals is idempotency-wrapped and creating a row is the
      // one inherently non-idempotent act.
      key: newIdempotencyKey(),
      summary: summaryFor(OpKind.createGoal, body, ''),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }

  Future<SubmitOutcome> update(String id, Map<String, dynamic> body) async {
    final op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.updateGoal,
      target: id,
      deps: isLocalId(id) ? <String>[id] : const <String>[],
      body: body,
      // No key and none needed: goalService writes `patch[k] = v[k]` over a
      // fixed allowlist — every field an absolute assignment, no delta anywhere,
      // so replaying the same body converges.
      summary: summaryFor(OpKind.updateGoal, body, _titleOf(id)),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }

  Future<SubmitOutcome> delete(String id) async {
    final op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.deleteGoal,
      target: id,
      deps: isLocalId(id) ? <String>[id] : const <String>[],
      summary: summaryFor(OpKind.deleteGoal, null, _titleOf(id)),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }

  /// QUEUED, finally. See DECISIONS.md F7: the refusal was never about the wire
  /// — the route is key-wrapped — it was that offline the card did not move, so
  /// the user tapped again and produced two ops with two DIFFERENT keys. The
  /// overlay now recomputes the percent from the projected value, and
  /// consecutive taps merge into one op.
  ///
  /// No frozen date, unlike a habit check-in: this endpoint has no notion of a
  /// day, only of a running total.
  Future<SubmitOutcome> adjustProgress(String id, num delta) async {
    final body = <String, dynamic>{'delta': delta};
    final op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.adjustGoalProgress,
      target: id,
      // A goal created in this same offline stretch can be nudged: the queue
      // blocks this op until the create resolves and then substitutes the real
      // id, rather than POSTing to /goals/local_…/progress.
      deps: isLocalId(id) ? <String>[id] : const <String>[],
      body: body,
      // MANDATORY. "+20 pages" applied twice is progress the user never made.
      key: newIdempotencyKey(),
      summary: summaryFor(OpKind.adjustGoalProgress, body, _titleOf(id)),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }

  Future<SubmitOutcome> setStatus(String id, String status) async {
    final body = <String, dynamic>{'status': status};
    final op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.setGoalStatus,
      target: id,
      deps: isLocalId(id) ? <String>[id] : const <String>[],
      body: body,
      // An absolute SET against a validated allowlist — replaying it is a no-op
      // by construction, so no key is needed.
      summary: summaryFor(OpKind.setGoalStatus, null, _titleOf(id)),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }
}

final goalsControllerProvider =
    StateNotifierProvider<GoalsController, AsyncValue<List<Goal>>>((ref) => GoalsController(ref));

/// Archived goals, fetched on demand (Settings / "show archived").
final archivedGoalsProvider = FutureProvider.autoDispose<List<Goal>>((ref) {
  return ref.watch(goalRepositoryProvider).archived();
});
