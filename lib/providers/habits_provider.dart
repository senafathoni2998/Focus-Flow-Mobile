import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/amounts.dart';
import '../core/date_format.dart';
import '../core/offline/queue_flusher.dart';
import '../core/offline/queue_op.dart';
import '../models/habit.dart';
import 'providers.dart';
import 'server_list_controller.dart';
import 'today_provider.dart';
import 'write_queue_provider.dart';

/// The habits the server knows, archived ones left out as `GET /habits` does.
/// Pending writes are folded on top in [allHabitsProvider] — every habit reader
/// watches that, never this directly.
class HabitsController extends ServerListController<Habit> {
  HabitsController(super.ref);

  QueueFlusher get _queue => ref.read(queueFlusherProvider);

  @override
  Future<List<Habit>> fetch() => ref.read(habitRepositoryProvider).list();
  @override
  Future<void> saveCopy(List<Habit> rows) => ref.read(habitRepositoryProvider).saveCopy(rows);
  @override
  Habit parse(Map<String, dynamic> row) => Habit.fromJson(row);
  @override
  String idOf(Habit row) => row.id;
  @override
  bool belongs(Habit row) => !row.archived;

  /// Most writes are answered without the streak and the rest of the stats, which
  /// the server works out for the list. Those stay as they were until the next pull.
  @override
  void upsertFromServer(Map<String, dynamic> json) {
    final Habit? before = held.where((Habit h) => h.id == json['id']).firstOrNull;
    super.upsertFromServer(<String, dynamic>{...?before?.toJson(), ...json});
  }

  String _nameOf(String id) {
    for (final h in held) {
      if (h.id == id) return h.name;
    }
    return '';
  }

  int get _now => DateTime.now().millisecondsSinceEpoch;

  Future<SubmitOutcome> create(Map<String, dynamic> body) async {
    final op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.createHabit,
      target: '',
      assigns: newLocalId(),
      body: body,
      // Mandatory: POST /habits is idempotency-wrapped and creating a row is the
      // one inherently non-idempotent act.
      key: newIdempotencyKey(),
      summary: summaryFor(OpKind.createHabit, body, ''),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }

  Future<SubmitOutcome> update(String id, Map<String, dynamic> body) async {
    final op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.updateHabit,
      target: id,
      deps: isLocalId(id) ? <String>[id] : const <String>[],
      body: body,
      // No key and none needed: habitService parses with `habitSchema.partial()`
      // and writes exactly the keys present, every one an absolute assignment —
      // no delta, no counter, no append anywhere in the habit edit path.
      summary: summaryFor(OpKind.updateHabit, body, _nameOf(id)),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }

  Future<SubmitOutcome> delete(String id) async {
    final op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.deleteHabit,
      target: id,
      deps: isLocalId(id) ? <String>[id] : const <String>[],
      summary: summaryFor(OpKind.deleteHabit, null, _nameOf(id)),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }

  Future<SubmitOutcome> archive(String id) => _setArchived(id, true);

  /// Bring an archived habit back. `archive(id, false)` was always supported by
  /// the API; there was simply no way to reach it, because nothing could list an
  /// archived habit in the first place.
  Future<SubmitOutcome> unarchive(String id) => _setArchived(id, false);

  /// One op kind for both directions, because the endpoint is one absolute SET.
  ///
  /// Replaying it is a no-op by construction, so it carries no idempotency key.
  Future<SubmitOutcome> _setArchived(String id, bool archived) async {
    final body = <String, dynamic>{'archived': archived};
    final op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.setHabitArchived,
      target: id,
      deps: isLocalId(id) ? <String>[id] : const <String>[],
      body: body,
      summary: summaryFor(OpKind.setHabitArchived, body, _nameOf(id)),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }

  /// Check in [delta] (default +1) for [day], today unless it is named. When the user
  /// said what the day comes to altogether, that is [total], and [delta] what is missing
  /// for it on the screen.
  ///
  /// QUEUED, finally. The refusal was never about the wire — the route is
  /// key-wrapped — it was that offline the tile did not move, so the user tapped
  /// again and produced two ops with two DIFFERENT keys. The overlay now moves
  /// it, and consecutive taps merge into one op, so that second tap cannot
  /// happen for the reason it used to.
  Future<SubmitOutcome> checkIn(String id, {num delta = 1, num? total, DateTime? day}) async {
    // THE DAY IS FROZEN HERE, and it is the whole reason this needed care. The
    // server defaults an absent `date` to ITS today, so a tap at 23:50 that
    // sends at 00:05 would be recorded against tomorrow — Monday goes unchecked
    // and Tuesday counts twice, quietly breaking a streak the user did earn.
    // Same defect the focus timer's frozen startTime exists to prevent.
    final body = <String, dynamic>{
      'delta': tidy(delta),
      'date': Dates.ymd(day ?? ref.read(clockProvider)()),
      if (total != null) 'amount': tidy(total),
    };
    final op = QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.checkInHabit,
      target: id,
      // A habit created in this same offline stretch is checkable in: the queue
      // blocks this op until the create resolves and then substitutes the real
      // id. That is why the card no longer disables the control.
      deps: isLocalId(id) ? <String>[id] : const <String>[],
      body: body,
      // MANDATORY. This is a delta: a replayed +1 is a check-in the user never
      // made, and it feeds streaks and the month rate from there on.
      key: newIdempotencyKey(),
      summary: summaryFor(OpKind.checkInHabit, body, _nameOf(id)),
      createdAtMs: _now,
    );
    return (await _queue.submit(op)).outcome;
  }
}

final habitsControllerProvider =
    StateNotifierProvider<HabitsController, AsyncValue<List<Habit>>>((ref) => HabitsController(ref));

/// Archived habits, fetched on demand by the Archived screen.
final archivedHabitsProvider = FutureProvider.autoDispose<List<Habit>>((ref) {
  return ref.watch(habitRepositoryProvider).archived();
});
