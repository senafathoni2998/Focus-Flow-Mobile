import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../models/kept_focus.dart';
import '../api_client.dart';
import '../api_exception.dart';
import 'queue_op.dart';
import 'write_queue_store.dart';

/// Drains the write queue: strictly one op at a time, in `seq` order.
///
/// STRICT FIFO AND SINGLE FLIGHT are not conservatism, they are correctness. Out
/// of order, a PATCH can commit before the POST that creates its row, and two
/// edits to one task can land backwards. Concurrently, several triggers (a
/// resume, a successful GET, a fresh enqueue) would send the same head op at the
/// same time under one idempotency key and collect 409s from the server's own
/// claim check.

/// Thrown when the queue is at [kMaxPending]. Refusing at the door is the only
/// failure mode here that does not lose data.
class QueueFullException implements Exception {
  const QueueFullException();
  @override
  String toString() =>
      'Too many unsent changes are already waiting. Reconnect to send them.';
}

class TransportResult {
  const TransportResult({
    required this.status,
    required this.hadResponse,
    this.body,
    this.message,
    this.retryAfterSeconds,
    this.neverSent = false,
  });

  final int? status;
  final bool hadResponse;
  final Map<String, dynamic>? body;
  final String? message;
  final int? retryAfterSeconds;

  /// No connection could be made: the server cannot have heard of it.
  final bool neverSent;
}

abstract class QueueTransport {
  Future<TransportResult> send(ResolvedOp op);
}

/// The only network-aware code in the queue. Everything else is pure or disk.
class ApiClientTransport implements QueueTransport {
  ApiClientTransport(this._api);
  final ApiClient _api;

  @override
  Future<TransportResult> send(ResolvedOp op) async {
    try {
      final ({int? status, dynamic data}) r = await _api.sendQueued(
        method: op.method,
        path: op.path,
        body: op.body,
        idempotencyKey: op.key,
      );
      return TransportResult(
        status: r.status,
        hadResponse: true,
        body: r.data is Map ? Map<String, dynamic>.from(r.data as Map) : null,
      );
    } on ApiException catch (e) {
      return TransportResult(
        status: e.statusCode,
        hadResponse: e.hadResponse,
        message: e.message,
        retryAfterSeconds: e.retryAfterSeconds,
        neverSent: e.neverConnected,
      );
    }
  }
}

enum FlushState { idle, running, pausedOffline, pausedAuth }

/// What [QueueFlusher.submit] tells its caller.
enum SubmitOutcome {
  /// Reached the server and committed. The caller can treat it as done.
  sent,

  /// Safely persisted but not sent. The caller shows "saved offline".
  deferred,
}

int _realNow() => DateTime.now().millisecondsSinceEpoch;

class QueueFlusher {
  QueueFlusher({
    required WriteQueueStore store,
    required QueueTransport transport,
    required Future<String?> Function() currentUserId,
    required void Function(QueueDoc doc, String? inFlightOpId, FlushState state,
            bool recoveredFromCorruption)
        onChanged,
    required void Function(QueuedOp op, String id, Map<String, dynamic>? row) onSent,
    required String? Function(Map<String, dynamic> task) versionUnder,
    String? Function(Map<String, dynamic> task)? versionUnderMove,
    required void Function(Set<OpEntity> touched) onDrained,
    int Function() nowMs = _realNow,
  })  : _store = store,
        _transport = transport,
        _currentUserId = currentUserId,
        _onChanged = onChanged,
        _onSent = onSent,
        _versionUnder = versionUnder,
        _versionUnderMove = versionUnderMove ?? versionUnder,
        _onDrained = onDrained,
        _nowMs = nowMs;

  final WriteQueueStore _store;
  final QueueTransport _transport;
  final Future<String?> Function() _currentUserId;
  final void Function(QueueDoc doc, String? inFlightOpId, FlushState state,
          bool recoveredFromCorruption)
      _onChanged;
  final void Function(QueuedOp op, String id, Map<String, dynamic>? row) _onSent;

  /// The version of a task that the one the server has just answered with was made
  /// from, or null when something else about it is new as well.
  final String? Function(Map<String, dynamic> task) _versionUnder;

  /// The same for a change of date alone.
  final String? Function(Map<String, dynamic> task) _versionUnderMove;
  final void Function(Set<OpEntity> touched) _onDrained;
  final int Function() _nowMs;

  QueueDoc _doc = const QueueDoc();
  FlushState _state = FlushState.idle;
  String? _inFlightOpId;
  bool _flushing = false;
  bool _rerun = false;
  bool _rerunForce = false;
  bool _pausedAuth = false;
  Timer? _timer;
  bool _disposed = false;

  /// Consecutive sends that got no answer at all.
  ///
  /// Deliberately NOT stored on the op: transport failures must never consume a
  /// retry budget, or a fortnight offline would dead-letter perfectly valid
  /// writes. It only spaces the attempts out, so a dead network is polled at a
  /// widening interval instead of on every trigger. Reset by any success.
  int _offlineStreak = 0;

  /// Entities whose rows changed since the last drain. `onDrained` refreshes
  /// exactly these — a full refresh of everything on every drain would be four
  /// requests where one is needed, and refreshing only tasks (as it did) left a
  /// list created offline showing its local id until the user changed tabs.
  final Set<OpEntity> _touched = <OpEntity>{};

  /// Versions of a task that this device has replaced, each with the version that
  /// came of it, by `id version`.
  ///
  /// The server takes an edit only on the version it was based on, so once it has
  /// taken ours, nobody else came in between: anything else based on the old
  /// version may go out as based on the new one. Without this, the second of two
  /// edits made offline was refused as "changed somewhere else" — by the first.
  final Map<String, String> _replaced = <String, String>{};

  /// Whose queue is in [_doc]. Null while nobody is signed in, and while the
  /// file is still being read.
  String? _account;
  String? get account => _account;

  FlushState get state => _state;
  QueueDoc get doc => _doc;
  int get pendingCount => _doc.ops.length;
  int get deadCount => _doc.dead.length;
  String? get inFlightOpId => _inFlightOpId;

  /// The delta-sync cursor for the account currently in scope.
  String? get syncCursor => _doc.syncCursor;

  /// Advance the cursor, AFTER the delta it came from has been applied.
  ///
  /// Order matters and only one direction is safe: storing it first and then
  /// failing to apply would skip those changes permanently, because the next
  /// request would ask for everything since a point we never processed.
  /// Re-applying a delta is free — every merge is an upsert by id.
  Future<void> advanceSyncCursor(String serverTime) async {
    if (_store.scope == null || serverTime.isEmpty) return;
    await _commit(_doc.copyWith(syncCursor: serverTime));
  }

  /// Keep the focus session under way next to the queue, or null once it is over.
  Future<void> keepFocus(KeptFocus? focus) async {
    while (_reading != null) {
      await _reading;
    }
    if (_store.scope == null || identical(focus, _doc.focus)) return;
    await _commit(_doc.withFocus(focus));
  }

  /// Point at an account and load its queue. Passing null (signed out) leaves
  /// the file untouched — the queue is the user's own unsent work, not the
  /// server's cached data, and the two must not share a retention policy.
  Future<void> setScope(String? userId) {
    // A launch asks twice: for the stored id, and again once the server has confirmed
    // it, which can be before the file is read. One reading does for both: a second
    // brings back what was sent, or a session that was stopped, after the first.
    final Future<void>? underWay = _reading;
    if (underWay != null && userId != null && userId == _store.scope) {
      _pausedAuth = false;
      return underWay;
    }
    late final Future<void> reading;
    reading = _setScope(userId).whenComplete(() {
      if (identical(_reading, reading)) _reading = null;
    });
    return _reading = reading;
  }

  /// The queue of who is signed in, on its way from its file. Until it is here a
  /// change must wait: written on its own, it would take the place of the others.
  Future<void>? _reading;

  Future<void> _setScope(String? userId) async {
    _timer?.cancel();
    _timer = null;
    _pausedAuth = false;
    if (userId != null && userId == _account) {
      // Read already, see [setScope].
      kick();
      return;
    }
    _account = null;
    _replaced.clear();
    _deletedHere.clear();
    _store.setScope(userId);
    // At once, not when the next one has been read. What is in here goes out under
    // the token of whoever is signed in.
    _doc = const QueueDoc();
    _inFlightOpId = null;
    _state = FlushState.idle;
    _emit();
    if (userId == null) return;
    final QueueDoc doc = await _store.load();
    if (_store.scope != userId) return; // somebody else by now
    _doc = doc;
    _account = userId;
    _emit();
    // The file says how long the first one waits, up to five minutes, and not what
    // for. If the server never put it off it was for a signal, and there may be one now.
    final bool putOff = doc.ops.isNotEmpty &&
        doc.ops.first.serverAttempts + doc.ops.first.pendingAttempts > 0;
    unawaited(flush(force: !putOff));
  }

  void pauseForAuth() {
    _pausedAuth = true;
    _state = FlushState.pausedAuth;
    _timer?.cancel();
    _timer = null;
    _emit();
  }

  /// Debounced trigger. Safe to call from anywhere, as often as you like.
  void kick() {
    if (_disposed) return;
    unawaited(flush());
  }

  /// Something got through to the server. A wait that was only for want of a
  /// signal is over — it can be five minutes by now, and until then the app would
  /// say "offline" while showing fresh data. One the server asked for is not.
  void networkIsBack() {
    unawaited(flush(force: _state == FlushState.pausedOffline));
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
  }

  // --- enqueue ---------------------------------------------------------------

  /// Persist an op, then attempt it if nothing is ahead of it.
  ///
  /// ONE CODE PATH, online and offline. The alternative — attempt inline and only
  /// queue on failure — makes the offline branch run on maybe 1% of writes, where
  /// it rots undetected, and leaves a window in which a request has been sent but
  /// never persisted. Here the op is durable before anything touches the wire.
  ///
  /// The terminal branch below is what preserves today's UX exactly: online, a
  /// 400 still throws out of `TasksController` and surfaces inline in the editor,
  /// and never becomes a dead letter. Only writes that were genuinely deferred
  /// can end up in "Unsent changes".
  Future<({SubmitOutcome outcome, Map<String, dynamic>? response})> submit(
      QueuedOp op) async {
    while (_reading != null) {
      await _reading;
    }
    if (_store.scope == null) {
      // Not scoped (signed out, or a store that never loaded). Queueing here
      // would write nothing and silently swallow the user's work, so this
      // behaves exactly as the app did before the queue existed.
      final Resolution r = resolve(op, const <String, String>{});
      if (!r.isReady) throw ApiException('This change is missing its task.');
      final TransportResult res = await _send(r.op!);
      if (classify(
            kind: op.kind,
            status: res.status,
            hadResponse: res.hadResponse,
            hasRetryAfter: res.retryAfterSeconds != null,
          ) ==
          OpOutcome.succeeded) {
        _emitSent(op, res);
        return (outcome: SubmitOutcome.sent, response: res.body);
      }
      throw ApiException(
        res.message ?? 'Could not save this change.',
        statusCode: res.status,
        hadResponse: res.hadResponse,
      );
    }

    QueuedOp? refused = _refused(op.target);
    if (refused != null && mayExist(refused)) {
      // Not refused at all: nobody ever said. Asked for again under its own key, the
      // server makes it known or makes it now, and [op] follows.
      await retryDead(refused.id);
      refused = null;
    }
    if (op.isDelete && isLocalId(op.target)) {
      // Not while its create is on the wire, nor once that has been: a row may be
      // there by now, which only the server can delete.
      final bool neverSent = _doc.ops.any((QueuedOp o) =>
          o.assigns == op.target && o.attempts == 0 && o.id != _inFlightOpId);
      if (neverSent || refused != null) {
        final List<QueuedOp> before = <QueuedOp>[..._doc.ops, ..._doc.dead];
        final Future<void> deleted = _deleteHere(op.target);
        final Map<String, QueuedOp> after = <String, QueuedOp>{
          for (final QueuedOp o in <QueuedOp>[..._doc.ops, ..._doc.dead]) o.id: o,
        };
        _deletedHere[op.id] = <(QueuedOp, QueuedOp?)>[
          for (final QueuedOp o in before)
            if (!identical(o, after[o.id])) (o, after[o.id]),
        ];
        await deleted;
        kick();
        return (outcome: SubmitOutcome.sent, response: null);
      }
    }
    if (refused != null) {
      // A PATCH is an edit of the row itself.
      if (op.method == 'PATCH') return _createAgain(refused, op);
      // None of these shows on a row that was refused, so they would be made again
      // and again, and all of them count once the row is put right.
      if (op.kind == OpKind.completeTask ||
          op.kind == OpKind.moveTask ||
          isDeltaKind(op.kind)) {
        final String? why = refused.errorMessage;
        throw ApiException(refused.reason == DeadReason.orphaned
            ? 'What this belongs to is not on the server yet. See "Unsent changes" in Settings.'
            : 'This is not on the server yet${why == null ? '' : ' ($why)'}. Open it and save it first.');
      }
    }
    // Ticked twice in a row is ticked once. A tick that was given up does not show, and
    // comes back with its row. Of a task that repeats, the second would finish the next
    // occurrence too.
    if (op.kind == OpKind.completeTask &&
        _doc.ops.where((QueuedOp o) => o.target == op.target).lastOrNull?.kind == op.kind) {
      kick();
      return (outcome: SubmitOutcome.deferred, response: null);
    }

    if (_doc.ops.length >= kMaxPending) throw const QueueFullException();

    // Not "or a timer is running": one is left behind when "Retry now" does not
    // wait for it, and the next write would be called deferred for no reason.
    final bool hadWork = _doc.ops.isNotEmpty;
    final int seq = _doc.seq + 1;
    final QueuedOp staged = _rebased(op.copyWith(seq: seq));

    final List<QueuedOp> ops = <QueuedOp>[..._doc.ops, staged];

    // Tapping + five times is one request that says +5, not five queued behind
    // each other. Only ever merges into an op that has never been on the wire
    // and is not the one in flight — see coalesceDelta for why each guard is
    // there. Reported as `deferred`, because it is: nothing was sent.
    if (isDeltaKind(staged.kind)) {
      final List<QueuedOp>? merged =
          coalesceDelta(ops, staged, inFlightOpId: _inFlightOpId);
      if (merged != null) {
        await _commit(_doc.copyWith(seq: seq, ops: merged));
        kick();
        return (outcome: SubmitOutcome.deferred, response: null);
      }
    }

    await _commit(_doc.copyWith(seq: seq, ops: ops));

    if (hadWork || _pausedAuth) {
      kick();
      return (outcome: SubmitOutcome.deferred, response: null);
    }
    return _submitInline(staged.id);
  }

  Future<({SubmitOutcome outcome, Map<String, dynamic>? response})> _submitInline(
      String opId) async {
    if (_flushing) {
      _rerun = true;
      return (outcome: SubmitOutcome.deferred, response: null);
    }
    _flushing = true;
    try {
      if (_doc.ops.isEmpty || _doc.ops.first.id != opId) {
        _rerun = true;
        return (outcome: SubmitOutcome.deferred, response: null);
      }
      final String? uid = await _currentUserId();
      if (uid == null || uid != _store.scope) {
        return (outcome: SubmitOutcome.deferred, response: null);
      }

      final QueuedOp head = _doc.ops.first;
      final Resolution r = resolve(head, _doc.idMap);
      if (!r.isReady) {
        await _dieHead(head,
            reason: DeadReason.orphaned,
            message: 'What it belongs to was not saved.');
        return (outcome: SubmitOutcome.deferred, response: null);
      }

      if (!await _onTheWire(head)) {
        return (outcome: SubmitOutcome.deferred, response: null);
      }
      final String? sentUnderScope = _store.scope;
      final TransportResult res = await _send(r.op!);
      _inFlightOpId = null;

      // RE-CHECKED AFTER THE AWAIT, not only before it. The send can straddle a
      // sign-out and a sign-in as somebody else: `setScope` replaces `_doc`
      // wholesale with the new account's queue, and applying this outcome to it
      // would delete one of THEIR ops. Abandoning the outcome is safe — the op
      // is still in its own account's file with its idempotency key intact, so
      // replaying it resolves whatever actually happened.
      // The same when this queue is closed: its file may be in other hands by now.
      if (_disposed || sentUnderScope != _store.scope) {
        _state = FlushState.idle;
        _emit();
        return (outcome: SubmitOutcome.deferred, response: null);
      }

      final OpOutcome outcome = classify(
        kind: head.kind,
        status: res.status,
        hadResponse: res.hadResponse,
        hasRetryAfter: res.retryAfterSeconds != null,
        attempts: head.attempts,
      );

      switch (outcome) {
        case OpOutcome.succeeded:
          await _succeedHead(head, res, r.op!);
          _state = FlushState.idle;
          if (_doc.ops.isEmpty && _touched.isNotEmpty) {
            final Set<OpEntity> touched = Set<OpEntity>.from(_touched);
            _touched.clear();
            _onDrained(touched);
          }
          return (outcome: SubmitOutcome.sent, response: res.body);

        case OpOutcome.terminal:
          // Remove it WITHOUT dead-lettering. The user is looking at the editor
          // and gets the server's own message inline, exactly as before.
          await _drop(head);
          _state = FlushState.idle;
          if (_finishedElsewhere(head, res)) _onDrained(<OpEntity>{head.entity});
          throw ApiException(
            res.message ?? 'Could not save this change.',
            statusCode: res.status,
            hadResponse: true,
          );

        case OpOutcome.authPaused:
          await _setAttempts(head, head.attempts); // turned away at the door
          pauseForAuth();
          return (outcome: SubmitOutcome.deferred, response: null);

        case OpOutcome.retryTransport:
          await _deferForNetwork(head, neverSent: res.neverSent);
          return (outcome: SubmitOutcome.deferred, response: null);

        case OpOutcome.retryServer:
        case OpOutcome.retryPending:
          await _penaliseHead(head, outcome, res);
          _armForHead();
          return (outcome: SubmitOutcome.deferred, response: null);
      }
    } finally {
      _inFlightOpId = null;
      _flushing = false;
      if (_rerun) {
        _rerun = false;
        kick();
      }
    }
  }

  // --- draining --------------------------------------------------------------

  Future<void> flush({bool force = false}) async {
    if (_disposed) return;
    if (_flushing) {
      // Fold this trigger into the running pass rather than racing it. `force`
      // is carried across so an explicit "Retry now" is not silently downgraded
      // to a scheduled attempt just because a background flush was in progress.
      _rerun = true;
      _rerunForce = _rerunForce || force;
      return;
    }
    _flushing = true;
    try {
      bool nextForce = force;
      do {
        _rerun = false;
        _rerunForce = false;
        await _pass(force: nextForce);
        nextForce = _rerunForce;
      } while (_rerun && !_disposed);
    } finally {
      _flushing = false;
      _inFlightOpId = null;
    }
  }

  Future<void> _pass({required bool force}) async {
    if (_pausedAuth) {
      _state = FlushState.pausedAuth;
      _emit();
      return;
    }

    while (!_disposed) {
      // BEFORE EVERY REQUEST, not once per pass. A long flush can straddle a
      // sign-out and sign-in as somebody else, and the ops are already in
      // memory — so the filename is not the boundary, this check is. Without
      // it, user A's queued writes would go out under user B's bearer token.
      final String? uid = await _currentUserId();
      if (uid == null || uid != _store.scope) {
        _state = FlushState.idle;
        _emit();
        return;
      }

      if (_doc.ops.isEmpty) {
        _state = FlushState.idle;
        _emit();
        if (_touched.isNotEmpty) {
          final Set<OpEntity> touched = Set<OpEntity>.from(_touched);
          _touched.clear();
          _onDrained(touched);
        }
        return;
      }

      final QueuedOp head = _doc.ops.first;

      if (isExpired(head, _nowMs())) {
        await _dieHead(head,
            reason: DeadReason.expired,
            message: 'This waited more than $kExpiryDays days without a connection.');
        continue;
      }

      if (!force && !isDue(head, _nowMs())) {
        // The state is deliberately NOT reset here. Work is still pending and we
        // are only waiting out a backoff, so reporting `idle` would clear the
        // "waiting for a connection" banner while the queue is doing exactly
        // that — the user would see no explanation for why nothing is saving.
        _emit();
        _arm(Duration(milliseconds: head.nextAtMs - _nowMs()));
        return;
      }

      final Resolution r = resolve(head, _doc.idMap);
      if (!r.isReady) {
        // FAIL CLOSED. Shipping a `local_` id to the server would 404 on the
        // parent lookup or, worse, create an orphan the user can never find.
        await _dieHead(head,
            reason: DeadReason.orphaned,
            message: 'What it belongs to was not saved.');
        continue;
      }

      if (!await _onTheWire(head)) {
        _state = FlushState.idle;
        _emit();
        return;
      }
      final String? sentUnderScope = _store.scope;
      final TransportResult res = await _send(r.op!);
      _inFlightOpId = null;

      // See the note in _submitInline: the scope can change across this await.
      // The same when this queue is closed: its file may be in other hands by now.
      if (_disposed || sentUnderScope != _store.scope) {
        _state = FlushState.idle;
        _emit();
        return;
      }

      final OpOutcome outcome = classify(
        kind: head.kind,
        status: res.status,
        hadResponse: res.hadResponse,
        hasRetryAfter: res.retryAfterSeconds != null,
        attempts: head.attempts,
      );

      switch (outcome) {
        case OpOutcome.succeeded:
          await _succeedHead(head, res, r.op!);

        case OpOutcome.terminal:
          if (_finishedElsewhere(head, res)) {
            // Ticked on the day that a change before it was to put it on.
            if (_doc.dead.any((QueuedOp o) => o.target == head.target && o.seq < head.seq)) {
              await _dieHead(head,
                  status: res.status,
                  message: 'Not finished, because a change made before it was not saved.');
              break;
            }
            // Done, which is what was asked. The pull that follows says where it is.
            _touched.add(head.entity);
            await _drop(head);
            break;
          }
          // The pass CONTINUES: one rejected title must not block every other
          // write behind it forever.
          await _dieHead(head,
              reason: DeadReason.rejected,
              status: res.status,
              message: res.message);

        case OpOutcome.authPaused:
          await _setAttempts(head, head.attempts); // turned away at the door
          pauseForAuth();
          return;

        case OpOutcome.retryTransport:
          // The pass STOPS. There is no network, so burning through twenty ops
          // would collect twenty identical failures and inflate twenty counters
          // for one cause. No budget is consumed: being offline is not a fault
          // of the write.
          await _deferForNetwork(head, neverSent: res.neverSent);
          return;

        case OpOutcome.retryServer:
        case OpOutcome.retryPending:
          final bool stillPending = await _penaliseHead(head, outcome, res);
          if (stillPending) {
            _state = FlushState.idle;
            _emit();
            _armForHead();
            return;
          }
          // Budget exhausted → the head was dead-lettered; carry on.
      }
    }
  }

  /// Push [sent] out to the next attempt without charging it anything.
  ///
  /// The delay MUST be written to the op, not just held in a Timer. Without it
  /// `isDue` stays true, so the very next trigger — a resume, another enqueue,
  /// any successful GET — re-sends immediately, and a phone with no signal
  /// hammers a dead socket on every one of them.
  Future<void> _deferForNetwork(QueuedOp sent, {required bool neverSent}) async {
    _state = FlushState.pausedOffline;
    final Duration wait = backoffFor(_offlineStreak);
    _offlineStreak++;
    final int i = _indexOfSent(sent);
    if (i >= 0) {
      final List<QueuedOp> ops = <QueuedOp>[..._doc.ops];
      // Taken back while it was still trying to connect, see [takeBack]: what was
      // to do that was put behind it, and with nothing sent both only go.
      final String? assigns = sent.assigns;
      final bool takenBack = neverSent &&
          sent.attempts == 0 &&
          assigns != null &&
          ops.any((QueuedOp o) => o.body?['of'] == assigns);
      ops[i] = ops[i].copyWith(
        // `attempts` still increments (see [_onTheWire]), unless no connection
        // could be made. It counts times this op was put ON THE WIRE, which is not
        // the same as times it was charged a budget — and the difference matters:
        // `submit` only drops a create together with its delete at attempts == 0,
        // because after even an unanswered send the server may hold a row that only
        // the delete can clean up. The two budget counters below are untouched,
        // which is what "transport failures are free" actually means.
        attempts: sent.attempts + (neverSent ? 0 : 1),
        nextAtMs: _nowMs() + wait.inMilliseconds,
      );
      if (takenBack) {
        _undone.add(sent.id);
        ops.removeWhere((QueuedOp o) => o.id == sent.id || o.body?['of'] == assigns);
      }
      await _commit(_doc.copyWith(ops: ops));
    }
    _state = FlushState.pausedOffline;
    _emit();
    _arm(wait);
  }

  void _armForHead() {
    if (_doc.ops.isEmpty) return;
    _arm(Duration(
        milliseconds: (_doc.ops.first.nextAtMs - _nowMs()).clamp(0, 1 << 30)));
  }

  /// Write down that [op] goes out now, before it does. The app can be killed while the
  /// request is on its way, and afterwards only the file can say that the server may
  /// have it. When no connection could be made, [_deferForNetwork] takes that back.
  ///
  /// False: it is not to go out, for this queue is closed or somebody else signed in.
  Future<bool> _onTheWire(QueuedOp op) async {
    _inFlightOpId = op.id;
    _state = FlushState.running;
    await _setAttempts(op, op.attempts + 1);
    // Once this is closed there is nobody left to ask.
    final String? uid = _disposed ? null : await _currentUserId();
    if (!_disposed && uid != null && uid == _store.scope && _indexOfSent(op) >= 0) return true;
    _inFlightOpId = null;
    return false;
  }

  Future<void> _setAttempts(QueuedOp op, int attempts) async {
    final int i = _indexOfSent(op);
    if (i < 0) return;
    final List<QueuedOp> ops = <QueuedOp>[..._doc.ops];
    ops[i] = ops[i].copyWith(attempts: attempts);
    await _commit(_doc.copyWith(ops: ops));
  }

  Future<TransportResult> _send(ResolvedOp op) async {
    try {
      return await _transport.send(op);
    } catch (e) {
      // A transport that throws rather than returning is still "no answer".
      return TransportResult(status: null, hadResponse: false, message: '$e');
    }
  }

  // --- outcomes --------------------------------------------------------------

  /// Where the op that was just sent sits now, or -1 if it is gone.
  ///
  /// EVERY outcome handler looks the op up by ID rather than taking
  /// `_doc.ops.first`. Between the send and its answer the queue can genuinely
  /// change underneath: `submit()` runs without the flusher's single-flight
  /// guard and can collapse a create+delete pair, and `setScope()` can replace
  /// `_doc` wholesale. Acting on "whatever is at the head now" meant a
  /// completed send deleting an UNRELATED op — including one belonging to a
  /// different account.
  int _indexOfSent(QueuedOp sent) =>
      _doc.ops.indexWhere((QueuedOp o) => o.id == sent.id);

  List<QueuedOp> _without(int i) => <QueuedOp>[
        ..._doc.ops.sublist(0, i),
        ..._doc.ops.sublist(i + 1),
      ];

  Future<void> _succeedHead(
      QueuedOp head, TransportResult res, ResolvedOp resolved) async {
    final int i = _indexOfSent(head);
    if (i < 0) {
      // The op left the queue while it was on the wire. Its work DID land, so
      // the id mapping is still worth recording; removing some other row is not.
      _offlineStreak = 0;
      return;
    }
    List<QueuedOp> remaining = _without(i);
    List<QueuedOp> lost = const <QueuedOp>[];
    Map<String, String> idMap = _doc.idMap;

    final String? assigns = head.assigns;
    final String? idPath = resolved.idPath;
    if (assigns != null) {
      final String? answer = head.kind == OpKind.completeTask
          ? _beforeOf(res.body)
          : (idPath == null ? null : _extractId(res.body, idPath));
      if (answer != null) {
        idMap = _prune(<String, String>{...idMap, assigns: answer});
      } else if (!head.isCreate) {
        // An older server: there is nothing to take it back with.
        lost = _cannotTakeBack(head, remaining);
        remaining = _notWaitingFor(head, remaining);
      }
    }

    _noteReplaced(head, res);
    _offlineStreak = 0;
    _touched.add(head.entity);
    // Shown before it is saved, and in one go: with another write still under way,
    // the end of that one would show the op gone while its list knew nothing yet,
    // and a deleted row came back for a moment. Were the app to stop right here,
    // the op is still in the file, to be sent again under the same key.
    _doc = _buried(_doc, lost).copyWith(
      // Except an older edit, tried again while this one was on its way: it was not
      // made on what this one made, and would undo it.
      ops: remaining.map((QueuedOp o) => o.seq < head.seq ? o : _rebased(o)).toList(),
      idMap: idMap,
    );
    _emit();
    _emitSent(head, res);
    // ONE write commits both "the op is gone" and "its server id is known".
    // Split across two, a crash between them would strand every dependent op
    // pointing at a local id that resolves to nothing.
    await _commit(_doc);
  }

  void _noteReplaced(QueuedOp op, TransportResult res) {
    final Object? row = _rowOf(op, res);
    if (row is! Map) return;
    // With the start, when it is a move that is taken back.
    final bool moved = op.kind == OpKind.moveTask ||
        op.kind == OpKind.updateTask &&
            (op.body?.containsKey('dueDate') ?? false) &&
            op.body!.keys.every((String k) => k == 'dueDate' || k == 'startDate');
    // An edit names the version it was made on. Ticking a task off or moving it
    // does not.
    final Object? version = op.body?[kPreconditionKey] ??
        (moved ? _versionUnderMove : _versionUnder)(Map<String, dynamic>.from(row));
    final DateTime? before = DateTime.tryParse('$version');
    final DateTime? after = DateTime.tryParse('${row['updatedAt']}');
    // Only ever forwards, so that following the chain has an end.
    if (before == null || after == null || !after.isAfter(before)) return;
    _replaced['${op.target} $version'] = after.toUtc().toIso8601String();
  }

  /// [op] as based on the newest version this device itself has made of what it
  /// was based on. See [_replaced].
  QueuedOp _rebased(QueuedOp op) {
    final Object? basedOn = op.body?[kPreconditionKey];
    Object? version = basedOn;
    while (_replaced.containsKey('${op.target} $version')) {
      version = _replaced['${op.target} $version'];
    }
    if (version == basedOn) return op;
    return op.copyWith(body: <String, dynamic>{...op.body!, kPreconditionKey: version});
  }

  /// The task or other row in the answer to [op].
  Object? _rowOf(QueuedOp op, TransportResult res) {
    // Moving answers with a list, of the one task that was asked about.
    if (op.kind == OpKind.moveTask) {
      final Object? rows = res.body?['tasks'];
      return rows is List ? rows.firstOrNull : null;
    }
    return res.body?[switch (op.entity) {
      OpEntity.task => 'task',
      OpEntity.list => 'list',
      OpEntity.session => 'session',
      OpEntity.goal => 'goal',
      OpEntity.habit => 'habit',
    }];
  }

  /// Say what became of [op], with the row the server answered with, if any.
  ///
  /// The envelope key differs per entity (`{task: …}`, `{list: …}`), so this
  /// reads the one belonging to the op that was sent. Reading only `task` — as
  /// it did while tasks were the only entity — silently dropped a list create's
  /// response, and the drawer never learned the row's real id from the queue.
  void _emitSent(QueuedOp op, TransportResult res) {
    if (_disposed) return;
    final Object? row = _rowOf(op, res);
    _onSent(
      op,
      _doc.idMap[op.target] ?? op.target,
      row is Map ? Map<String, dynamic>.from(row) : null,
    );
  }

  /// Charge an attempt. Returns true if the op is still pending, false if the
  /// budget ran out and it was dead-lettered.
  Future<bool> _penaliseHead(
      QueuedOp head, OpOutcome outcome, TransportResult res) async {
    final int i = _indexOfSent(head);
    if (i < 0) return false; // gone from under us; nothing to charge
    final bool pendingKind = outcome == OpOutcome.retryPending;

    final int serverAttempts =
        head.serverAttempts + (pendingKind ? 0 : 1);
    final int pendingAttempts =
        head.pendingAttempts + (pendingKind ? 1 : 0);

    final bool exhausted = pendingKind
        ? pendingAttempts >= kPendingBudget
        : serverAttempts >= kServerBudget;

    if (exhausted) {
      await _dieHead(
        head,
        reason: DeadReason.unconfirmed,
        status: res.status,
        message: pendingKind
            ? "We couldn't confirm this was saved."
            : (res.message ?? 'The server kept failing on this.'),
      );
      return false;
    }

    // A 409 carries Retry-After: the server is telling us its own claim is still
    // in flight, so honour it rather than guessing.
    final Duration wait = pendingKind
        ? Duration(seconds: res.retryAfterSeconds ?? 1)
        // Scaled by the SERVER-failure count, not the total: attempts also
        // counts unanswered sends, and a week offline must not push a real 5xx
        // retry straight to the cap.
        : backoffFor(serverAttempts - 1);

    final QueuedOp updated = head.copyWith(
      attempts: head.attempts + 1,
      serverAttempts: serverAttempts,
      pendingAttempts: pendingAttempts,
      nextAtMs: _nowMs() + wait.inMilliseconds,
    );
    final List<QueuedOp> ops = <QueuedOp>[..._doc.ops];
    ops[i] = updated;
    await _commit(_doc.copyWith(ops: ops));
    return true;
  }

  Future<void> _dieHead(QueuedOp head,
      {DeadReason reason = DeadReason.rejected, int? status, String? message}) async {
    final int i = _indexOfSent(head);
    if (i < 0) return;
    final int now = _nowMs();

    final List<QueuedOp> dying = <QueuedOp>[
      head.copyWith(
        reason: reason,
        errorStatus: status,
        errorMessage: message,
        diedAtMs: now,
      ),
    ];

    List<QueuedOp> remaining = _without(i);

    // A create that will never happen takes its dependents with it, in the SAME
    // write. Sending them would produce one 404 and one baffling dead letter per
    // dependent, all from a single cause.
    final String? assigns = head.assigns;
    if (assigns != null && head.isCreate) {
      if (!mayExist(dying.single) &&
          remaining.any((QueuedOp o) => o.isDelete && o.target == assigns)) {
        // It was deleted while it waited, so there is nobody to tell.
        await _deleteHere(assigns);
        return;
      }
      final Set<String> doomed = cascadeFrom(remaining, assigns);
      if (doomed.isNotEmpty) {
        for (final QueuedOp op in remaining) {
          if (!doomed.contains(op.id)) continue;
          dying.add(op.copyWith(
            reason: DeadReason.orphaned,
            errorMessage: 'What it belongs to was not saved.',
            diedAtMs: now,
          ));
        }
        remaining =
            remaining.where((QueuedOp o) => !doomed.contains(o.id)).toList();
      }
    }

    // What was to take back a change that never happened has nothing left to do.
    remaining = _notWaitingFor(head, remaining);

    await _commit(_buried(_doc, dying).copyWith(ops: remaining));
  }

  /// [doc] with [dying] among its dead letters.
  QueueDoc _buried(QueueDoc doc, List<QueuedOp> dying) {
    List<QueuedOp> dead = <QueuedOp>[...doc.dead, ...dying];
    int dropped = doc.droppedDead;
    if (dead.length > kMaxDead) {
      // Counted, not forgotten — see QueueDoc.droppedDead.
      dropped += dead.length - kMaxDead;
      dead = dead.sublist(dead.length - kMaxDead);
    }
    return doc.copyWith(dead: dead, droppedDead: dropped);
  }

  /// What among [ops] was to take back [op], as a dead letter that says why it
  /// cannot: it needs an answer that there is none of.
  List<QueuedOp> _cannotTakeBack(QueuedOp op, List<QueuedOp> ops) => <QueuedOp>[
        for (final QueuedOp o in ops)
          if (!op.isCreate && o.deps.contains(op.assigns))
            o.copyWith(
              reason: DeadReason.rejected,
              errorMessage: o.kind == OpKind.restoreTask
                  ? "The task was deleted, and this server can't bring it back."
                  : 'Could not take back that this task was finished.',
              diedAtMs: _nowMs(),
            ),
      ];

  /// A repeating task that is not on the day it was shown on any more.
  static bool _finishedElsewhere(QueuedOp op, TransportResult res) =>
      op.kind == OpKind.completeTask && op.body?['on'] != null && res.status == 409;

  /// Take [op] out without a word, with what was waiting for its answer.
  Future<void> _drop(QueuedOp op) async {
    final int i = _indexOfSent(op);
    if (i >= 0) await _commit(_doc.copyWith(ops: _notWaitingFor(op, _without(i))));
  }

  /// [ops] without those that need the answer to [op].
  List<QueuedOp> _notWaitingFor(QueuedOp op, List<QueuedOp> ops) {
    final String? answer = op.isCreate ? null : op.assigns;
    if (answer == null) return ops;
    return ops.where((QueuedOp o) => !o.deps.contains(answer)).toList();
  }

  static String? _beforeOf(Map<String, dynamic>? body) {
    // Empty: that was the last of the series, and there is no rolling back.
    if (body?['recurred'] == false) return '';
    final Object? before = body?['before'];
    return before is Map ? jsonEncode(before) : null;
  }

  // --- taking back -----------------------------------------------------------

  /// What a delete took out of the queue without sending anything, by the id of
  /// the delete: what each row was, and what was left of it.
  final Map<String, List<(QueuedOp, QueuedOp?)>> _deletedHere =
      <String, List<(QueuedOp, QueuedOp?)>>{};

  /// The ops that were taken back while they were trying to connect.
  final Set<String> _undone = <String>{};

  /// Whether [takeBack] can still do something about [op], or has done it.
  bool canTakeBack(QueuedOp op) =>
      _undone.contains(op.id) ||
      _deletedHere.containsKey(op.id) ||
      op.assigns == null ||
      _doc.idMap.containsKey(op.assigns) ||
      _doc.ops.any((QueuedOp o) => o.id == op.id);

  /// Take back the change that [op] made. If the server cannot have heard of it, it
  /// only leaves the queue. Otherwise [opposite] goes in line behind it.
  Future<void> takeBack(QueuedOp op, QueuedOp opposite) async {
    final List<(QueuedOp, QueuedOp?)>? deleted = _deletedHere.remove(op.id);
    if (deleted != null) return _putBack(deleted);

    bool unheard(QueuedOp o) =>
        o.id == op.id &&
        (o.reason == DeadReason.rejected ||
            o.reason == null && o.attempts == 0 && o.id != _inFlightOpId);
    if (_doc.ops.any(unheard) || _doc.dead.any(unheard)) {
      await _commit(_doc.copyWith(
        ops: _doc.ops.where((QueuedOp o) => o.id != op.id).toList(),
        dead: _doc.dead.where((QueuedOp o) => o.id != op.id).toList(),
      ));
      kick();
      return;
    }
    if (canTakeBack(op)) await submit(opposite);
  }

  Future<void> _putBack(List<(QueuedOp, QueuedOp?)> deleted) async {
    final List<QueuedOp> ops = <QueuedOp>[..._doc.ops];
    final List<QueuedOp> dead = <QueuedOp>[..._doc.dead];
    for (final (QueuedOp was, QueuedOp? left) in deleted) {
      if (left != null) {
        // Only if nothing has happened to what was left of it since.
        final bool untouched = left.id != _inFlightOpId &&
            (ops.any((QueuedOp o) => identical(o, left)) ||
                dead.any((QueuedOp o) => identical(o, left)));
        if (!untouched) continue;
        ops.remove(left);
        dead.remove(left);
      }
      (was.reason == null ? ops : dead).add(was);
    }
    await _commit(_doc.copyWith(ops: inOrder(ops), dead: dead));
    kick();
  }

  // --- rows that the server refused ------------------------------------------

  /// The create of the row [localId], if that is what the server refused.
  QueuedOp? _refused(String localId) =>
      _doc.dead.where((QueuedOp o) => o.assigns == localId).firstOrNull;

  /// Delete a row that the server does not have. See [withoutRow] for what stays.
  Future<void> _deleteHere(String localId) async {
    final Set<String> waiting = cascadeFrom(_doc.dead, localId);
    final List<QueuedOp> left =
        withoutRow(<QueuedOp>[..._doc.dead, ..._doc.ops], localId);
    await _commit(_inLineAgain(
      _doc.copyWith(
        ops: left.where((QueuedOp o) => o.reason == null).toList(),
        dead: left.where((QueuedOp o) => o.reason != null).toList(),
      ),
      waiting,
    ));
  }

  /// Offer the server a row that it refused, now with [edit] taken in.
  Future<({SubmitOutcome outcome, Map<String, dynamic>? response})> _createAgain(
      QueuedOp refused, QueuedOp edit) async {
    bool isEdit(QueuedOp o) => o.method == 'PATCH' && o.target == edit.target;
    final Set<String> waiting = _waitingFor(edit.target);
    await _commit(_inLineAgain(
      _doc.copyWith(
        ops: <QueuedOp>[
          ..._doc.ops,
          createAgain(refused, <QueuedOp>[..._doc.dead.where(isEdit), edit]),
        ],
        dead: _doc.dead
            .where((QueuedOp o) => o.id != refused.id && !isEdit(o))
            .toList(),
      ),
      waiting,
    ));
    await flush();
    final QueuedOp? again = _refused(edit.target);
    if (again != null) {
      throw ApiException(
        again.errorMessage ?? 'Could not save this change.',
        statusCode: again.errorStatus,
        hadResponse: true,
      );
    }
    return (
      outcome: _doc.ops.any((QueuedOp o) => o.id == refused.id)
          ? SubmitOutcome.deferred
          : SubmitOutcome.sent,
      response: null,
    );
  }

  /// What cannot go out before the row [localId] is there: given up already, or in
  /// line and about to be.
  Set<String> _waitingFor(String localId) =>
      cascadeFrom(<QueuedOp>[..._doc.dead, ..._doc.ops], localId);

  /// [doc] with those of [ids] that were given up back in line.
  QueueDoc _inLineAgain(QueueDoc doc, Set<String> ids) {
    bool comesBack(QueuedOp o) => ids.contains(o.id);
    final Iterable<QueuedOp> back = doc.dead.where(comesBack);
    // An edit that goes out in spite of a conflict makes a version that nobody knows
    // yet, so what was done to the same row later has to go out in spite of it, too.
    bool follows(QueuedOp o) =>
        back.any((QueuedOp b) => b.errorStatus == 409 && b.target == o.target);
    return doc.copyWith(
      ops: inOrder(<QueuedOp>[
        for (final QueuedOp o in doc.ops)
          follows(o) ? o.copyWith(body: withoutPrecondition(o.body)) : o,
        ...back.map(_revived),
      ]),
      dead: doc.dead.where((QueuedOp o) => !comesBack(o)).toList(),
    );
  }

  // --- dead-letter actions ---------------------------------------------------

  /// Put a failed write back in the queue, with what was only waiting for it.
  Future<void> retryDead(String opId) async {
    final QueuedOp? dead = _doc.dead.where((QueuedOp o) => o.id == opId).firstOrNull;
    if (dead == null) return;
    await _commit(_inLineAgain(_doc, <String>{opId, ..._waitingFor(dead.assigns ?? '')}));
    kick();
  }

  /// [dead] as a write that has yet to go out.
  ///
  /// THE KEY RULE. For 400/403/404 the server already released the key when the
  /// handler returned non-2xx, so reusing it is both legal and desirable — it
  /// keeps the lost-response protection. A 422 is different: it is thrown BEFORE
  /// the handler runs, so nothing was released and the key is still bound to the
  /// other body hash. Retrying with it would 422 forever.
  QueuedOp _revived(QueuedOp dead) => QueuedOp(
      id: dead.id,
      seq: dead.seq, // its place in line, see inOrder
      kind: dead.kind,
      target: dead.target,
      assigns: dead.assigns,
      deps: dead.deps,
      // A 409 here is "somebody else changed this row after you edited it", and
      // the version this edit named will never be current again. Retrying with
      // it would conflict forever, so Retry means "send it anyway".
      body: dead.errorStatus == 409 ? withoutPrecondition(dead.body) : dead.body,
      key: dead.errorStatus == 422 && dead.key != null
          ? newIdempotencyKey()
          : dead.key,
      summary: dead.summary,
      createdAtMs: _nowMs(),
      // CARRIED OVER, not reset. `attempts` means "times this reached the
      // wire", and `submit` relies on it: a create that was sent and merely lost
      // its answer may already exist on the server, so only the delete can clean
      // it up. Resetting it to 0 had both dropped without being sent, and
      // would have leaked that row. The two BUDGET counters do start fresh —
      // that is the point of retrying.
      attempts: dead.attempts,
      );

  Future<void> discardDead(String opId) async {
    final List<QueuedOp> deadList =
        _doc.dead.where((QueuedOp o) => o.id != opId).toList();
    if (deadList.length == _doc.dead.length) return;
    await _commit(_doc.copyWith(dead: deadList));
  }

  /// Only ever called for an explicit "discard and sign out". Never as cleanup.
  Future<void> discardAllForSignOut() async {
    await _store.clearScope();
    _doc = const QueueDoc();
    _inFlightOpId = null;
    _emit();
  }

  // --- plumbing --------------------------------------------------------------

  Future<void> _commit(QueueDoc doc) async {
    _doc = doc;
    try {
      await _store.save(doc);
    } catch (e) {
      // The in-memory state is already correct; a failed write means it will not
      // survive a restart. Loud, because that IS data loss on a kill.
      debugPrint('[queue] FAILED to persist the queue: $e');
    }
    _emit();
  }

    /// True once a load found a queue file it could not parse and moved it aside.
  ///
  /// It has to reach the UI. Without a reader, an account whose unsent work was
  /// just set aside opened Settings -> Unsent changes and read "Everything is
  /// saved" — the one message that is certainly false in that moment.
  bool get recoveredFromCorruption => _store.corruptDetected;

  void _emit() {
    // Replaced by one for another server while an answer was on its way. The
    // screens follow that one now.
    if (_disposed) return;
    _onChanged(_doc, _inFlightOpId, _state, _store.corruptDetected);
  }

  void _arm(Duration d) {
    if (_disposed) return;
    _timer?.cancel();
    final Duration wait = d < Duration.zero ? Duration.zero : d;
    _timer = Timer(wait, () {
      _timer = null;
      kick();
    });
  }

  static String? _extractId(Map<String, dynamic>? body, String path) {
    if (body == null) return null;
    Object? cur = body;
    for (final String segment in path.split('.')) {
      if (cur is Map && cur.containsKey(segment)) {
        cur = cur[segment];
      } else {
        return null;
      }
    }
    return cur is String && cur.isNotEmpty ? cur : null;
  }

  /// The map outlives the ops that made it: a local id can still be held by a
  /// Task row on screen, or by a cached response, long after the queue drained.
  static Map<String, String> _prune(Map<String, String> m) {
    const int keep = 300;
    if (m.length <= keep) return m;
    final List<String> keys = m.keys.toList();
    final Map<String, String> out = <String, String>{};
    for (final String k in keys.sublist(keys.length - keep)) {
      out[k] = m[k]!;
    }
    return out;
  }
}
