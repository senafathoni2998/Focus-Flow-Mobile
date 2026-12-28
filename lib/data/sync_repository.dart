import '../core/api_client.dart';
import '../core/json.dart';

/// One delta from `GET /api/v1/sync`.
///
/// Every collection here arrives in the SAME shape its list endpoint returns —
/// that is what makes merging it into what the controllers already hold safe.
/// It was not always true: the endpoint used to emit raw database rows, which
/// blanked a task's actualMin, shifted its all-day date by a timezone, zeroed a
/// habit's streak and showed every goal at 0%.
class SyncDelta {
  const SyncDelta({
    required this.serverTime,
    required this.full,
    required this.tasks,
    required this.lists,
    required this.tags,
    required this.habits,
    required this.goals,
    required this.savedFilters,
    required this.sessionsChanged,
    required this.deleted,
  });

  /// The cursor to send next time. A SERVER clock, never the device's — a phone
  /// running a few minutes fast would otherwise skip every change in that
  /// window, permanently and with no error to show for it.
  final String serverTime;

  /// True when there was no cursor: replace rather than merge.
  final bool full;

  final List<Map<String, dynamic>> tasks;
  final List<Map<String, dynamic>> lists;
  final List<Map<String, dynamic>> tags;

  /// Carries the server-computed `stats`, same as `GET /habits`.
  ///
  /// One caveat the server documents and this cannot work around: a CHECK-IN
  /// does not bump the habit's own `updatedAt`, so a habit whose streak changed
  /// on another device will not appear in a delta at all. What is returned is
  /// correct; what changed is not guaranteed to be returned. Pull-to-refresh on
  /// the Habits tab is still the way to see another device's check-ins.
  final List<Map<String, dynamic>> habits;

  final List<Map<String, dynamic>> goals;
  final List<Map<String, dynamic>> savedFilters;

  /// Whether a focus session was started or ended. The rows themselves are not
  /// needed here; what the server works out from them (a task's `actualMin`, the
  /// figures on Stats) is, and that never shows up as a change of its own.
  final bool sessionsChanged;

  /// `(entityType, entityId)` pairs from the server's tombstones — the only way
  /// a delta can tell a client that something is gone, since a deleted row
  /// simply stops appearing.
  final List<({String type, String id})> deleted;

  static SyncDelta fromJson(Map<String, dynamic> j) {
    final Map<String, dynamic> changed = asMap(j['changed']);
    final List<({String type, String id})> deleted = <({String type, String id})>[];
    for (final Map<String, dynamic> d in asMapList(j['deleted'])) {
      final String type = asString(d['entityType']);
      final String id = asString(d['entityId']);
      if (type.isNotEmpty && id.isNotEmpty) deleted.add((type: type, id: id));
    }
    return SyncDelta(
      serverTime: asString(j['serverTime']),
      full: asBool(j['full']),
      tasks: asMapList(changed['tasks']),
      lists: asMapList(changed['lists']),
      tags: asMapList(changed['tags']),
      habits: asMapList(changed['habits']),
      goals: asMapList(changed['goals']),
      savedFilters: asMapList(changed['savedFilters']),
      sessionsChanged: asMapList(changed['focusSessions']).isNotEmpty,
      deleted: deleted,
    );
  }
}

class SyncRepository {
  SyncRepository(this._api);
  final ApiClient _api;

  /// Pass null on a first sync to get everything.
  Future<SyncDelta> since(String? cursor) async {
    final data = await _api.getJson(
      '/sync',
      query: cursor == null ? null : <String, dynamic>{'since': cursor},
      // The cursor is part of the address, so every answer would be a file of
      // its own that nothing ever asks for again.
      keepCopy: false,
    );
    return SyncDelta.fromJson(asMap(data));
  }
}
