import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_exception.dart';
import '../data/saved_filter_repository.dart';
import '../models/saved_filter.dart';
import 'providers.dart';
import 'server_list_controller.dart';

/// The saved views the server knows.
class SavedFiltersController extends ServerListController<SavedFilter> {
  SavedFiltersController(super.ref);

  SavedFilterRepository get _repo => ref.read(savedFilterRepositoryProvider);

  @override
  Future<List<SavedFilter>> fetch() => _repo.list();
  @override
  Future<void> saveCopy(List<SavedFilter> rows) => _repo.saveCopy(rows);
  @override
  SavedFilter parse(Map<String, dynamic> row) => SavedFilter.fromJson(row);
  @override
  String idOf(SavedFilter row) => row.id;

  /// Rethrows so the caller can surface a duplicate-name 409 rather than it
  /// disappearing into the state.
  Future<SavedFilter> create({required String name, required String query}) async {
    final created = await _repo.create(name: name, query: query);
    upsertFromServer(created.toJson());
    return created;
  }

  Future<void> delete(String id) async {
    final removed = held.where((f) => f.id == id).toList();
    unawaited(drop(id));
    try {
      await _repo.delete(id);
    } on ApiException catch (e) {
      if (e.statusCode != 404) {
        // Re-insert only what was removed, so a change that landed meanwhile is
        // not discarded along with the rollback.
        unawaited(fold((rows) {
          if (!rows.any((f) => f.id == id)) rows.addAll(removed);
        }));
        rethrow;
      }
      // Already deleted somewhere else, which is what was asked for.
    }
    // Again: a list asked for before the server knew may have brought it back.
    unawaited(drop(id));
  }
}

final savedFiltersControllerProvider =
    StateNotifierProvider<SavedFiltersController, AsyncValue<List<SavedFilter>>>(
        (ref) => SavedFiltersController(ref));
