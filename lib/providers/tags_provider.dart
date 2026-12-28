import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_exception.dart';
import '../core/offline/queue_op.dart';
import '../models/task.dart';
import 'providers.dart';
import 'server_list_controller.dart';
import 'server_pull.dart';
import 'tasks_provider.dart';
import 'write_queue_provider.dart';

/// The labels the server knows.
///
/// They are created as a SIDE EFFECT of writing a task's `tags`, so sending the
/// queue can make labels the drawer has never seen; the overlay knows them only by
/// name until the real rows arrive with the next `GET /sync`.
class TagsController extends ServerListController<Tag> {
  TagsController(super.ref);

  @override
  Future<List<Tag>> fetch() => ref.read(tagRepositoryProvider).list();
  @override
  Future<void> saveCopy(List<Tag> rows) => ref.read(tagRepositoryProvider).saveCopy(rows);
  @override
  Tag parse(Map<String, dynamic> row) => Tag.fromJson(row);
  @override
  String idOf(Tag row) => row.id;

  /// Needs a connection, and throws without one.
  Future<void> rename(String id, {String? name, String? color}) async {
    final Tag? before = held.where((Tag t) => t.id == id).firstOrNull;
    // Tasks name their tags, so sending one of these later would make the old one
    // again.
    if (name != null && before != null && _unsentNames(before.name)) {
      throw ApiException('There are unsent changes with this tag. Rename it once they are sent.',
          hadResponse: true);
    }
    final Tag tag = await ref.read(tagRepositoryProvider).update(id, name: name, color: color);
    upsertFromServer(tag.toJson());
    // The server does not always count this as a change to the tasks.
    await ref.read(tasksControllerProvider.notifier).retag(tag);
    // A new name does count as one, and an edit of the version held would be
    // refused as changed somewhere else.
    if (name != null && name != before?.name) unawaited(ref.read(serverPullProvider).pull());
  }

  bool _unsentNames(String name) => <QueuedOp>[
        ...ref.read(pendingOpsProvider),
        ...ref.read(deadOpsProvider),
      ].any((QueuedOp op) {
        final Object? tags = op.body?['tags'];
        return tags is List && tags.contains(name);
      });

  Future<void> delete(String id) async {
    try {
      await ref.read(tagRepositoryProvider).delete(id);
    } on ApiException catch (e) {
      // Already deleted somewhere else, which is what was asked for.
      if (e.statusCode != 404) rethrow;
    }
    unawaited(drop(id));
    unawaited(ref.read(tasksControllerProvider.notifier).forget(<String>{id}));
  }
}

final tagsControllerProvider =
    StateNotifierProvider<TagsController, AsyncValue<List<Tag>>>((ref) => TagsController(ref));
