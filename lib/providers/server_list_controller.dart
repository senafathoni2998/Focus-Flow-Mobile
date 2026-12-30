import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One collection as the server last described it — SERVER TRUTH, nothing else.
///
/// Pending writes are folded on top downstream (`allTasksProvider` and the ones
/// next to it). Keeping them out of here is what makes a refresh landing
/// mid-write harmless: it replaces the layer UNDER the overlay, so it cannot
/// erase an optimistic row. It also makes rollback free — a failed op leaves the
/// queue, the overlay is recomputed, and nothing has to remember a snapshot.
///
/// The whole list and a change to one row of it can cross on their way here.
/// Both count, in whichever order they arrive; see [fold].
abstract class ServerListController<T extends Object> extends StateNotifier<AsyncValue<List<T>>> {
  ServerListController(this.ref) : super(const AsyncValue.loading()) {
    load();
  }

  final Ref ref;

  /// Ask the server for all of it. Without a signal: the copy on disk.
  Future<List<T>> fetch();

  /// Replace that copy.
  Future<void> saveCopy(List<T> rows);

  /// [rows] are what [fetch] came back with, and the list from now on.
  void took(List<T> rows) {}

  T parse(Map<String, dynamic> row);

  String idOf(T row);

  /// False for a row that exists but has no place in this list: one that was
  /// archived gets no tombstone, and `GET /sync` sends it like any other.
  bool belongs(T row) => true;

  /// Whether [row] goes when the rows in [deletedIds] do.
  bool goesWith(T row, Set<String> deletedIds) => deletedIds.contains(idOf(row));

  /// Whether [row] is an earlier version of [held], from an answer that was slow.
  bool isOlder(T row, T held) => false;

  List<T> get held => state.valueOrNull ?? <T>[];

  /// Numbers the requests, so that an answer overtaken by a newer one is dropped.
  int _request = 0;
  bool _waiting = false;

  /// What changed since the request now under way was sent. Its answer may be from
  /// before that — ticking a task off just after opening the tab used to be undone
  /// by the list arriving, and ticking it again skipped a date of a repeating task.
  final List<void Function(List<T> rows)> _since = <void Function(List<T> rows)>[];

  Future<void> load() async {
    state = const AsyncValue.loading();
    await refresh();
  }

  Future<void> refresh() async {
    final int request = ++_request;
    _waiting = true;
    // The server knew of these before it told us, so its next answer has them.
    // Without a list they were never applied to anything, so they stay.
    if (state.hasValue) _since.clear();
    try {
      final List<T> rows = await fetch();
      if (!mounted) return;
      if (request != _request) {
        // It went to disk as it came in, over what a newer answer had put there.
        if (state.hasValue) unawaited(saveCopy(held));
        return;
      }
      _waiting = false;
      took(rows);
      final bool changed = _since.isNotEmpty;
      for (final void Function(List<T> rows) change in _since) {
        change(rows);
      }
      _since.clear();
      state = AsyncValue.data(rows);
      if (changed) unawaited(saveCopy(rows));
    } catch (e, st) {
      if (request != _request || !mounted) return;
      _waiting = false;
      // Keep whatever list we already had: a bare error state collapsed it to [],
      // and one failed refresh looked like it had wiped everything.
      state = state.hasValue
          ? AsyncValue<List<T>>.error(e, st).copyWithPrevious(state)
          : AsyncValue.error(e, st);
    }
  }

  /// Apply [change] now, and once more to an answer that was asked for before it.
  ///
  /// With no list yet it waits for the first one: an app opened with unsent
  /// changes sends them while its lists are still on the way, and one row shown as
  /// if it were the list hides all the others.
  ///
  /// Completes when the copy on disk has it too; false if it is still waiting.
  Future<bool> fold(void Function(List<T> rows) change) async {
    // Signed out meanwhile. The rows held here are not for whoever is in now.
    if (!mounted) return false;
    if (_waiting || !state.hasValue) _since.add(change);
    if (!state.hasValue) return false;
    final List<T> rows = <T>[...held];
    change(rows);
    state = AsyncValue.data(rows);
    await saveCopy(rows);
    return true;
  }

  /// Take one row out, and what goes with it.
  Future<bool> drop(String id) =>
      fold((List<T> rows) => rows.removeWhere((T r) => goesWith(r, <String>{id})));

  /// Fold in one row the server has just confirmed.
  ///
  /// Called in the same turn its op leaves the queue, so the row is never missing
  /// from both layers at once.
  void upsertFromServer(Map<String, dynamic> json) {
    final T row = parse(json);
    if (idOf(row).isEmpty) return;
    unawaited(fold((List<T> rows) => _merge(rows, <T>[row])));
  }

  /// Fold in one answer of `GET /sync`.
  ///
  /// [full] means it holds everything, because no cursor was sent: what it does
  /// not mention is gone. Returns false while there is no list to apply it to.
  Future<bool> applyServerDelta(
    List<Map<String, dynamic>> rows,
    Set<String> deletedIds, {
    required bool full,
  }) async {
    final List<T> incoming = rows.map(parse).toList();
    if (full) {
      final Set<String> ids = incoming.map(idOf).toSet();
      final List<T> all = held.where((T r) => ids.contains(idOf(r))).toList();
      _merge(all, incoming);
      // Everything includes whatever waited, and beats an answer asked for before.
      _request++;
      _waiting = false;
      _since.clear();
      state = AsyncValue.data(all);
      await saveCopy(all);
      return true;
    }
    // The server is answering again, so ask for the list that never came.
    if (!state.hasValue && !_waiting) unawaited(refresh());
    if (incoming.isEmpty && deletedIds.isEmpty) return true;
    return fold((List<T> rows) {
      _merge(rows, incoming);
      rows.removeWhere((T r) => goesWith(r, deletedIds));
    });
  }

  void _merge(List<T> rows, List<T> incoming) {
    // Keeps the order it was filled in: a changed row stays where it was.
    final Map<String, T> byId = <String, T>{for (final T r in rows) idOf(r): r};
    for (final T row in incoming) {
      final T? before = byId[idOf(row)];
      if (before != null && isOlder(row, before)) continue;
      if (belongs(row)) {
        byId[idOf(row)] = row;
      } else {
        byId.remove(idOf(row));
      }
    }
    rows
      ..clear()
      ..addAll(byId.values);
  }
}
