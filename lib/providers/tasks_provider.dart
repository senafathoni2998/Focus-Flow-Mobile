import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/date_format.dart';
import '../core/offline/queue_flusher.dart';
import '../core/offline/queue_op.dart';
import '../core/offline/task_overlay.dart';
import '../core/news.dart';
import '../models/task.dart';
import 'providers.dart';
import 'server_list_controller.dart';
import 'today_provider.dart';
import 'write_queue_provider.dart';

/// What became of a change that can be taken back. [canUndo] is false when the
/// server is too old to say how.
typedef Changed = ({SubmitOutcome outcome, bool recurred, bool canUndo});

/// A change under way. [undo] may be called at once, before [done].
class TaskChange {
  TaskChange(this.done, this.undo);
  final Future<Changed> done;
  final Future<void> Function() undo;
}

/// The tasks the server knows. Every task reader watches `allTasksProvider`,
/// which folds the pending writes on top.
class TasksController extends ServerListController<Task> {
  TasksController(super.ref);

  QueueFlusher get _queue => ref.read(queueFlusherProvider);

  /// When the server was asked for what is here. Null: it is from disk, and nobody knows.
  DateTime? askedAt;

  /// The same for each of its answers, for one that was overtaken is not taken.
  final Expando<DateTime> _asked = Expando<DateTime>();

  @override
  Future<List<Task>> fetch() async {
    final DateTime now = ref.read(clockProvider)();
    bool answered = false;
    final List<Task> rows =
        await ref.read(taskRepositoryProvider).list(onAnswer: () => answered = true);
    if (answered) _asked[rows] = now;
    return rows;
  }

  @override
  void took(List<Task> rows) => askedAt = _asked[rows] ?? askedAt;

  /// Put in what the check in the background has heard, now that somebody has heard more by
  /// [asOf] than this list says. False: that was this app itself, or there was nothing new.
  Future<bool> takeNews(DateTime asOf) async {
    final News? news = News.of(await ref.read(responseCacheProvider).readAgain(News.key));
    // Signed out meanwhile, or the server has answered.
    if (!mounted || askedAt?.isAfter(asOf) == true) return true;
    // Newer than that, when the check was cut off before it had set anything.
    final bool newest = news != null && !news.asOf.isBefore(asOf);
    askedAt = newest ? news.asOf : asOf;
    if (!newest || (news.tasks.isEmpty && news.deleted.isEmpty && !news.full)) return false;
    return applyServerDelta(news.tasks, news.deleted, full: news.full);
  }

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

  /// [tag] as it is now, on every task here that has it.
  Future<void> retag(Tag tag) async {
    await fold((List<Task> rows) {
      for (final (int i, Task t) in rows.indexed.toList()) {
        if (!t.tags.any((Tag had) => had.id == tag.id)) continue;
        rows[i] = Task.fromJson(<String, dynamic>{
          ...t.toJson(),
          'tags': <Map<String, dynamic>>[
            for (final Tag had in t.tags) (had.id == tag.id ? tag : had).toJson(),
          ],
        });
      }
    });
  }

  /// The version of a task that [row] was made from, if all that is new about it is
  /// whether it is done. Null when there is more: somebody else was there first, or
  /// a repeating task has moved on to its next date.
  String? versionUnder(Map<String, dynamic> row, {bool moved = false}) {
    final Task after = parse(row);
    final Task? before = held.where((Task t) => t.id == after.id).firstOrNull;
    if (before == null || _butForStatus(before, moved) != _butForStatus(after, moved)) return null;
    return before.updatedAt?.toUtc().toIso8601String();
  }

  static String _butForStatus(Task t, bool moved) {
    final Map<String, dynamic> row = t.toJson()
      ..remove('status')
      ..remove('completedAt')
      ..remove('updatedAt');
    // Moving one of a series takes its start and reminders along.
    if (moved) {
      row
        ..remove('dueDate')
        ..remove('startDate')
        ..remove('reminders')
        // The server counts a late one that is moved on.
        ..remove('postponed');
    }
    return jsonEncode(row);
  }

  /// The tasks as they are on the screen, with what is still to be sent.
  List<Task> get _shown => applyQueue(held, <QueuedOp>[..._queue.doc.ops, ..._queue.doc.dead],
      _queue.doc.idMap);

  Task? _find(String id) {
    final String mapped = _queue.doc.idMap[id] ?? id;
    return _shown.where((Task t) => t.id == id || t.id == mapped).firstOrNull;
  }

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

  /// Whether this device is still to change the task [id] in a way that leaves a
  /// version nobody can know before the server has done it. An edit made meanwhile
  /// cannot name the version it goes on top of, and naming the old one had it
  /// refused as changed somewhere else.
  bool _versionComing(String id) {
    String real(Object? v) => _queue.doc.idMap['$v'] ?? '$v';
    final Task? task = _find(id);
    final String? parent = task?.parentTaskId;
    // A step is done again with its task, and goes and comes back with it.
    final Set<String> its = <String>{real(id), if (parent != null) real(parent)};
    return _queue.doc.ops.any((QueuedOp op) => switch (op.kind) {
          OpKind.restoreTask => (op.body?['rows'] as List<dynamic>? ?? const <dynamic>[])
              .any((dynamic row) => its.contains(real((row as Map)['id']))),
          OpKind.reopenTask => its.contains(real(op.target)),
          // One that repeats, which has something to take it back with.
          OpKind.completeTask => op.assigns != null && its.contains(real(op.target)),
          OpKind.deleteList => task?.listId != null && real(op.target) == real(task!.listId),
          OpKind.deleteGoal => task?.goalId != null && real(op.target) == real(task!.goalId),
          _ => false,
        });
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
      // Then it goes without, and what somebody else changed meanwhile is written over.
      body: basedOn == null || _versionComing(id)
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

  QueuedOp _op(
    OpKind kind,
    String id, {
    Map<String, dynamic>? body,
    String? assigns,
    String? key,
  }) {
    final Object? of = body?['of'];
    return QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: kind,
      target: id,
      assigns: assigns,
      deps: <String>[..._depsFor(id, body), if (of is String) of],
      body: body,
      key: key,
      summary: summaryFor(kind, body, _titleOf(id)),
      createdAtMs: _now,
    );
  }

  /// Send [op], which [opposite] takes back.
  TaskChange _change(QueuedOp op, QueuedOp opposite) {
    final QueueFlusher queue = _queue;
    return TaskChange(
      queue.submit(op).then((r) => (
            outcome: r.outcome,
            recurred: r.response?['recurred'] == true,
            canUndo: queue.canTakeBack(op),
          )),
      () => queue.takeBack(op, opposite),
    );
  }

  static String _day(DateTime? d) => d == null ? '' : Dates.ymd(d);

  /// Complete (or roll a recurring task forward).
  ///
  /// `recurred` is only known when the write actually reached the server. Queued
  /// offline it is false and no "moved to its next date" notice appears — the
  /// honest answer, since the next occurrence is computed server-side from the
  /// rule's anchorMode and completedCount and cannot be guessed here.
  TaskChange finish(String id) {
    final Task? task = _find(id);
    final String former = task?.status ?? 'todo';
    final bool repeats = task?.isRecurring ?? false;
    final String? before = repeats ? newLocalId() : null;
    return _change(
      _op(
        OpKind.completeTask,
        id,
        assigns: before,
        // The day it is shown on, so that one that was finished elsewhere since is
        // not finished once more, for a day that nobody has seen.
        body: repeats && task!.dueDate != null
            ? <String, dynamic>{'on': _day(task.dueDate)}
            : null,
        // MANDATORY. For a recurring task the server rolls the row forward AND
        // increments completedCount, so a bare retry would skip an occurrence the
        // user never did.
        key: newIdempotencyKey(),
      ),
      repeats
          ? _op(OpKind.reopenTask, id, body: <String, dynamic>{
              'of': before,
              'status': former,
              'dueDate': _day(task!.dueDate),
            })
          : _op(OpKind.updateTask, id, body: <String, dynamic>{'status': former}),
    );
  }

  Future<({SubmitOutcome outcome, bool recurred})> complete(String id) async {
    final Changed done = await finish(id).done;
    return (outcome: done.outcome, recurred: done.recurred);
  }

  /// Delete a task with its steps.
  TaskChange remove(String id) {
    final List<Task> shown = _shown;
    final List<Task> gone = <Task>[if (_find(id) case final Task task) task];
    for (int i = 0; i < gone.length; i++) {
      gone.addAll(shown.where((Task t) => t.parentTaskId == gone[i].id));
    }
    final String trash = newLocalId();
    return _change(
      // No key. deleteTask 404s when the row is gone and the queue treats that
      // as success: ids are server cuids and are never reused, so a 404 can only
      // mean "already deleted".
      _op(OpKind.deleteTask, id, assigns: trash),
      _op(OpKind.restoreTask, id, body: <String, dynamic>{
        'of': trash,
        'rows': <Map<String, dynamic>>[for (final Task t in gone) t.toJson()],
      }),
    );
  }

  /// Decide against it: it stays, as a task that will not be done.
  TaskChange letGo(String id) {
    QueuedOp to(String status) =>
        _op(OpKind.updateTask, id, body: <String, dynamic>{'status': status});
    return _change(to('wont-do'), to(_find(id)?.status ?? 'todo'));
  }

  Future<SubmitOutcome> delete(String id) async => (await remove(id).done).outcome;

  /// Put a task on another day, or on none. Of a series only this one moves, where
  /// an edit of the date moves them all.
  TaskChange move(String id, DateTime? to) {
    final Task? task = _find(id);
    QueuedOp onto(DateTime? day) => task?.isRecurring ?? false
        ? _op(OpKind.moveTask, id,
            body: <String, dynamic>{'to': day == null ? null : Dates.ymd(day)})
        : _op(OpKind.updateTask, id, body: <String, dynamic>{'dueDate': _day(day)});
    // The server does not let a task start after it is due, and takes the start
    // back with it, which the old date alone does not undo. Of a series the start
    // moves along, and back again, by itself.
    final DateTime? start = task?.startDate;
    final bool pulled = !(task?.isRecurring ?? false) &&
        start != null &&
        to != null &&
        start.isAfter(to);
    return _change(
      onto(to),
      pulled
          ? _op(OpKind.updateTask, id, body: <String, dynamic>{
              'dueDate': _day(task!.dueDate),
              'startDate': _day(start),
            })
          : onto(task?.dueDate),
    );
  }
}

final tasksControllerProvider =
    StateNotifierProvider<TasksController, AsyncValue<List<Task>>>(
        (ref) => TasksController(ref));
