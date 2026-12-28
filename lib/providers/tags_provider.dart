import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_exception.dart';
import '../models/task.dart';
import 'providers.dart';
import 'server_list_controller.dart';
import 'tasks_provider.dart';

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
