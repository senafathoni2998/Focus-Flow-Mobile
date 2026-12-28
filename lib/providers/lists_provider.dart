import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/offline/queue_flusher.dart';
import '../core/offline/queue_op.dart';
import '../models/task_list.dart';
import 'providers.dart';
import 'server_list_controller.dart';
import 'write_queue_provider.dart';

/// The lists the server knows. Pending creates and deletes are folded on top in
/// [allListsProvider].
class ListsController extends ServerListController<TaskList> {
  ListsController(super.ref);

  QueueFlusher get _queue => ref.read(queueFlusherProvider);

  @override
  Future<List<TaskList>> fetch() => ref.read(listRepositoryProvider).list();
  @override
  Future<void> saveCopy(List<TaskList> rows) => ref.read(listRepositoryProvider).saveCopy(rows);
  @override
  TaskList parse(Map<String, dynamic> row) => TaskList.fromJson(row);
  @override
  String idOf(TaskList row) => row.id;

  String _nameOf(String id) {
    for (final l in held) {
      if (l.id == id) return l.name;
    }
    return '';
  }

  /// Create a list. Returns [SubmitOutcome.deferred] when it was safely queued
  /// rather than sent, so the caller can say so instead of implying it saved.
  ///
  /// The body is built HERE, at the UI layer, rather than in the repository —
  /// the repository's `create` drops a null colour entirely, and the queue's
  /// rule is that a persisted body is stored verbatim as the UI built it.
  Future<SubmitOutcome> create(String name, {String? color}) async {
    final body = <String, dynamic>{
      'name': name,
      if (color != null) 'color': color,
    };
    final op = QueuedOp(
      id: newOpId(),
      seq: 0, // assigned by the flusher
      kind: OpKind.createList,
      target: '',
      assigns: newLocalId(),
      body: body,
      // MANDATORY, same as createTask: creating a row is the one inherently
      // non-idempotent act, so a lost response would otherwise make two lists.
      key: newIdempotencyKey(),
      summary: summaryFor(OpKind.createList, body, ''),
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    return (await _queue.submit(op)).outcome;
  }

  /// ONLINE-ONLY, and it has no caller anywhere in the app — see DECISIONS.md
  /// F7. Kept because the endpoint exists; queueing it would build an offline
  /// path for something the UI cannot do online either.
  Future<void> update(String id, {String? name, String? color}) async {
    final l = await ref.read(listRepositoryProvider).update(id, name: name, color: color);
    upsertFromServer(l.toJson());
  }

  Future<SubmitOutcome> delete(String id) async {
    final op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.deleteList,
      target: id,
      deps: isLocalId(id) ? <String>[id] : const <String>[],
      // No key. The queue treats a 404 on any delete as success: ids are server
      // cuids and are never reused, so it can only mean "already deleted".
      summary: summaryFor(OpKind.deleteList, null, _nameOf(id)),
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    return (await _queue.submit(op)).outcome;
  }
}

final listsControllerProvider =
    StateNotifierProvider<ListsController, AsyncValue<List<TaskList>>>((ref) => ListsController(ref));
