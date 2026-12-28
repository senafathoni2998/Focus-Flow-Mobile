import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/offline/queue_flusher.dart';
import '../core/offline/queue_op.dart';
import '../models/task.dart';
import 'providers.dart';
import 'server_list_controller.dart';
import 'write_queue_provider.dart';

/// The tasks the server knows. Every task reader watches `allTasksProvider`,
/// which folds the pending writes on top.
class TasksController extends ServerListController<Task> {
  TasksController(super.ref);

  QueueFlusher get _queue => ref.read(queueFlusherProvider);

  @override
  Future<List<Task>> fetch() => ref.read(taskRepositoryProvider).list();
  @override
  Future<void> saveCopy(List<Task> rows) => ref.read(taskRepositoryProvider).saveCopy(rows);
  @override
  Task parse(Map<String, dynamic> row) => Task.fromJson(row);
  @override
  String idOf(Task row) => row.id;

  /// Subtasks go with their parent: the server deletes them in the same breath.
  @override
  bool goesWith(Task row, Set<String> deletedIds) =>
      super.goesWith(row, deletedIds) || deletedIds.contains(row.parentTaskId);

  @override
  bool isOlder(Task row, Task held) {
    final DateTime? a = row.updatedAt;
    final DateTime? b = held.updatedAt;
    return a != null && b != null && a.isBefore(b);
  }

  /// Labels, lists and goals that no longer exist, taken off every task here.
  ///
  /// The server has done the same, but not always counted it as a change to those
  /// tasks (a label deleted from a phone; up to v0.2.0 anything), so they will not
  /// come along by themselves. Left on, a label came back to life the next time one
  /// of them was saved, and a task in a deleted list was in no list at all.
  Future<bool> forget(Set<String> ids) async {
    if (ids.isEmpty) return true;
    return fold((List<Task> rows) {
      for (final (int i, Task t) in rows.indexed.toList()) {
        if (ids.contains(t.listId) ||
            ids.contains(t.goalId) ||
            t.tags.any((Tag tag) => ids.contains(tag.id))) {
          rows[i] = t.without(ids);
        }
      }
    });
  }

  /// The version of a task that [row] was made from, if all that is new about it is
  /// whether it is done. Null when there is more: somebody else was there first, or
  /// a repeating task has moved on to its next date.
  String? versionUnder(Map<String, dynamic> row) {
    final Task after = parse(row);
    final Task? before = held.where((Task t) => t.id == after.id).firstOrNull;
    if (before == null || _butForStatus(before) != _butForStatus(after)) return null;
    return before.updatedAt?.toUtc().toIso8601String();
  }

  static String _butForStatus(Task t) => jsonEncode(t.toJson()
    ..remove('status')
    ..remove('completedAt')
    ..remove('updatedAt'));

  String _titleOf(String id) {
    for (final Task t in held) {
      if (t.id == id) return t.title;
    }
    return '';
  }

  int get _now => DateTime.now().millisecondsSinceEpoch;

  /// Every local id this op references.
  ///
  /// `deps` is what BLOCKS dispatch; `kIdBearingBodyKeys` only substitutes. Both
  /// are needed and they are not the same thing: without the dep edge a task
  /// carrying `listId: 'local_…'` could be sent before its list existed, and
  /// FIFO ordering only happens to save that case — which is luck, not design.
  List<String> _depsFor(String target, Map<String, dynamic>? body) {
    final List<String> deps = <String>[];
    if (target.isNotEmpty && isLocalId(target)) deps.add(target);
    if (body != null) {
      for (final String field in kIdBearingBodyKeys) {
        final Object? v = body[field];
        if (v is String && isLocalId(v) && !deps.contains(v)) deps.add(v);
      }
    }
    return deps;
  }

  /// Create a task. Returns [SubmitOutcome.deferred] when it was safely queued
  /// rather than sent, so the caller can say so instead of implying it saved.
  Future<SubmitOutcome> create(Map<String, dynamic> body) async {
    final String localId = newLocalId();
    final QueuedOp op = QueuedOp(
      id: newOpId(),
      seq: 0, // assigned by the flusher
      kind: OpKind.createTask,
      target: '',
      assigns: localId,
      deps: _depsFor('', body),
      body: body,
      // MANDATORY here. Creating a row is the one thing that is inherently not
      // idempotent, so a send whose response is lost would otherwise create the
      // task twice on retry.
      key: newIdempotencyKey(),
      summary: summaryFor(OpKind.createTask, body, ''),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }

  /// [basedOn] is the version that was on screen when the edit STARTED. The
  /// server 409s if the row moved on since. Not the version held now: the list
  /// is brought up to date under an open form too, and an edit that claimed to
  /// know that version would silently undo it.
  ///
  /// Leave it out for a change that carries nothing but itself, like unticking.
  Future<SubmitOutcome> update(String id, Map<String, dynamic> body, {DateTime? basedOn}) async {
    final QueuedOp op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.updateTask,
      target: id,
      deps: _depsFor(id, body),
      body: basedOn == null
          ? body
          : <String, dynamic>{...body, kPreconditionKey: basedOn.toUtc().toIso8601String()},
      // No key: PATCH /tasks/:id does not opt into idempotency and does not need
      // to. Every field is an absolute assignment, tags and reminders are full
      // replacements, and completedAt is `existing ?? now` — so replaying the
      // same body converges on the same row.
      summary: summaryFor(OpKind.updateTask, body, _titleOf(id)),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }

  /// Complete (or roll a recurring task forward).
  ///
  /// `recurred` is only known when the write actually reached the server. Queued
  /// offline it is false and no "moved to its next date" notice appears — the
  /// honest answer, since the next occurrence is computed server-side from the
  /// rule's anchorMode and completedCount and cannot be guessed here.
  Future<({SubmitOutcome outcome, bool recurred})> complete(String id) async {
    final QueuedOp op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.completeTask,
      target: id,
      deps: _depsFor(id, null),
      // MANDATORY. For a recurring task the server rolls the row forward AND
      // increments completedCount, so a bare retry would skip an occurrence the
      // user never did.
      key: newIdempotencyKey(),
      summary: summaryFor(OpKind.completeTask, null, _titleOf(id)),
      createdAtMs: _now,
    );
    final ({SubmitOutcome outcome, Map<String, dynamic>? response}) r =
        await _queue.submit(op);
    final Object? recurred = r.response?['recurred'];
    return (outcome: r.outcome, recurred: recurred is bool && recurred);
  }

  Future<SubmitOutcome> delete(String id) async {
    final QueuedOp op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.deleteTask,
      target: id,
      deps: _depsFor(id, null),
      // No key. deleteTask 404s when the row is gone and the queue treats that
      // as success: ids are server cuids and are never reused, so a 404 can only
      // mean "already deleted".
      summary: summaryFor(OpKind.deleteTask, null, _titleOf(id)),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }
}

final tasksControllerProvider =
    StateNotifierProvider<TasksController, AsyncValue<List<Task>>>(
        (ref) => TasksController(ref));
