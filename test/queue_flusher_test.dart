import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/core/offline/write_queue_store.dart';

/// Every case here is a specific way a user's write could be duplicated, lost,
/// or retried until the battery dies. The transport is scripted and the clock is
/// injected, so none of it touches a network or waits on real time.

class FakeTransport implements QueueTransport {
  FakeTransport(this.script);

  /// One entry per send, in order. The last entry repeats once exhausted, which
  /// is what makes "always 500" and "always 409" easy to express.
  final List<TransportResult> script;
  final List<ResolvedOp> sent = <ResolvedOp>[];

  @override
  Future<TransportResult> send(ResolvedOp op) async {
    sent.add(op);
    final int i = sent.length - 1;
    return script[i < script.length ? i : script.length - 1];
  }
}

/// Holds a send open until the test releases it, so the window between "on the
/// wire" and "answered" can be attacked directly.
class GatedTransport implements QueueTransport {
  GatedTransport(this.result);
  final TransportResult result;
  final List<ResolvedOp> sent = <ResolvedOp>[];
  final Completer<void> gate = Completer<void>();

  /// Only the FIRST send is held and succeeds. Everything after it fails as a
  /// transport error, so the queue stops instead of draining away the state the
  /// test is about to assert on.
  @override
  Future<TransportResult> send(ResolvedOp op) async {
    sent.add(op);
    if (sent.length > 1) return offline();
    await gate.future;
    return result;
  }
}

/// Every request waits for its [answer], which come in the order of the requests.
class HeldTransport implements QueueTransport {
  final List<ResolvedOp> sent = <ResolvedOp>[];
  final List<Completer<TransportResult>> _waiting = <Completer<TransportResult>>[];

  @override
  Future<TransportResult> send(ResolvedOp op) {
    sent.add(op);
    _waiting.add(Completer<TransportResult>());
    return _waiting.last.future;
  }

  void answer(TransportResult result) => _waiting.removeAt(0).complete(result);
}

/// Keeps a row for every key it is sent a create under, as the real server does,
/// whatever becomes of its answer.
class KeepsRows implements QueueTransport {
  final Map<String, String> rows = <String, String>{}; // key -> id
  final List<String> asked = <String>[];

  /// What arrives instead of the answer, while set.
  TransportResult? instead;

  @override
  Future<TransportResult> send(ResolvedOp op) async {
    asked.add('${op.method} ${op.path}');
    if (op.path == '/tasks') rows.putIfAbsent(op.key!, () => 'srv${rows.length + 1}');
    if (op.method == 'DELETE') rows.removeWhere((_, String id) => op.path.endsWith(id));
    return instead ?? ok(id: rows[op.key] ?? 'srv1');
  }
}

TransportResult ok({int status = 201, String id = 'srv1'}) => TransportResult(
      status: status,
      hadResponse: true,
      body: <String, dynamic>{
        'task': <String, dynamic>{'id': id, 'title': 'x', 'status': 'todo'}
      },
    );

TransportResult offline() =>
    const TransportResult(status: null, hadResponse: false, message: 'no network');

TransportResult http(int status, {String? message, int? retryAfter}) => TransportResult(
      status: status,
      hadResponse: true,
      message: message ?? 'status $status',
      retryAfterSeconds: retryAfter,
    );

QueuedOp mkOp(
  String id, {
  OpKind kind = OpKind.createTask,
  String target = '',
  String? assigns,
  List<String> deps = const <String>[],
  Map<String, dynamic>? body,
  String? key,
  int createdAtMs = 0,
}) =>
    QueuedOp(
      id: id,
      seq: 0,
      kind: kind,
      target: target,
      assigns: assigns,
      deps: deps,
      body: body ?? (kind == OpKind.createTask ? <String, dynamic>{'title': id} : null),
      key: key ??
          (kind == OpKind.createTask || kind == OpKind.completeTask
              ? 'key_$id${'0' * 8}'
              : null),
      summary: '$kind $id',
      createdAtMs: createdAtMs,
    );

/// Let every already-scheduled microtask and zero-duration future run.
Future<void> pump() async {
  for (int i = 0; i < 30; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Reads the file at once, and hands it over when the test says so.
class _SlowStore extends WriteQueueStore {
  _SlowStore({super.directory});

  Completer<void>? gate;

  @override
  Future<QueueDoc> load() async {
    final QueueDoc doc = await super.load();
    await gate?.future;
    return doc;
  }
}

/// Without a file, for a test that lets the time go by: real file access never
/// completes inside testWidgets.
class _InMemory extends WriteQueueStore {
  /// Holds up every write from when it is set.
  Completer<void>? gate;

  @override
  Future<void> save(QueueDoc doc) async => gate?.future;

  /// Made when it is asked for: one from inside testWidgets never completes outside.
  @override
  Future<void> get idle async {}
}

/// Takes as long over each write as the test wants.
class _SlowDisk extends WriteQueueStore {
  final List<Completer<void>> writes = <Completer<void>>[];

  @override
  Future<void> save(QueueDoc doc) {
    writes.add(Completer<void>());
    return writes.last.future;
  }
}

void main() {
  late Directory dir;
  late WriteQueueStore store;
  late FakeTransport transport;
  late QueueFlusher flusher;
  late List<Map<String, dynamic>> serverTasks;
  late int drained;
  int now = 1000000;
  String? uid = 'u1';

  QueueFlusher build(List<TransportResult> script, {QueueTransport? via}) {
    transport = FakeTransport(script);
    serverTasks = <Map<String, dynamic>>[];
    drained = 0;
    return QueueFlusher(
      store: store,
      transport: via ?? transport,
      currentUserId: () async => uid,
      onChanged: (QueueDoc _, String? __, FlushState ___, bool ____) {},
      onSent: (QueuedOp _, String __, Map<String, dynamic>? row) {
        if (row != null) serverTasks.add(row);
      },
      versionUnder: (Map<String, dynamic> _) => null,
      onDrained: (Set<OpEntity> _) => drained++,
      nowMs: () => now,
    );
  }

  /// Like [pump] but yields REAL time, and waits for the store's disk writes.
  ///
  /// Needed only where a submit() is deliberately NOT awaited — the queue persists
  /// before it sends, and zero-duration ticks do not let file IO complete. How long a
  /// write takes is not to be guessed: 40 ms were too short for a busy disk.
  Future<void> settle() async {
    for (int i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await store.idle;
    }
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('focusflow_flusher_test');
    store = WriteQueueStore(directory: dir)..setScope('u1');
    now = 1000000;
    uid = 'u1';
  });

  tearDown(() async {
    flusher.dispose();
    await pump();
    // dispose() neither awaits nor cancels a commit already in flight, so the
    // last flush can still be writing into `dir` here. Deleting under it raced
    // roughly one run in twenty into PathNotFoundException — a red CI run with
    // no code change behind it. Wait for the chain, then once more for anything
    // its completion queued.
    await store.idle;
    await pump();
    await store.idle;
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('what was sent leaves the queue and lands in its list in one go', () async {
    final _SlowDisk disk = _SlowDisk()..setScope('u1');
    bool landed = false;
    bool? landedByThen;
    transport = FakeTransport(<TransportResult>[ok()]);
    flusher = QueueFlusher(
      store: disk,
      transport: transport,
      currentUserId: () async => uid,
      onChanged: (QueueDoc doc, String? _, FlushState __, bool ___) {
        // Whatever is drawn from here on goes without the pending change.
        if (transport.sent.isNotEmpty && doc.ops.isEmpty) {
          scheduleMicrotask(() => landedByThen ??= landed);
        }
      },
      onSent: (QueuedOp _, String __, Map<String, dynamic>? ___) => landed = true,
      versionUnder: (Map<String, dynamic> _) => null,
      onDrained: (Set<OpEntity> _) {},
      nowMs: () => now,
    );
    // Sent and answered while the file that says it is waiting is still being
    // written, so the end of that write is the first the screens hear of it.
    unawaited(flusher.submit(mkOp('a', assigns: 'local_a')));
    unawaited(flusher.flush());
    await pump();
    expect(disk.writes, hasLength(2));
    expect(transport.sent, isEmpty); // not before it is written down that it goes out
    disk.writes[1].complete();
    await pump();
    expect(disk.writes, hasLength(3));
    disk.writes.first.complete();
    await pump();

    expect(landedByThen, isTrue);
    disk.writes.last.complete();
  });

  test('ops go out in seq order and the queue ends empty', () async {
    flusher = build(<TransportResult>[ok(id: 'a'), ok(id: 'b'), ok(id: 'c')]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    await flusher.submit(mkOp('b', assigns: 'local_b'));
    await flusher.submit(mkOp('c', assigns: 'local_c'));
    await settle();
    await flusher.flush(force: true);
    await settle();

    expect(transport.sent.map((ResolvedOp o) => o.key),
        <String>['key_a00000000', 'key_b00000000', 'key_c00000000']);
    expect(flusher.pendingCount, 0);
    expect(flusher.deadCount, 0);
    expect(drained, greaterThan(0));
  });

  test('a lost response replays the SAME key and creates one task', () async {
    // The request left the socket, the answer never came back. Retrying without
    // a stable key is how you get two identical tasks.
    flusher = build(<TransportResult>[offline(), ok()]);
    final SubmitOutcome first =
        (await flusher.submit(mkOp('a', assigns: 'local_a'))).outcome;
    expect(first, SubmitOutcome.deferred);
    expect(flusher.pendingCount, 1);

    await settle();
    await flusher.flush(force: true);
    await settle();

    expect(transport.sent.length, 2);
    expect(transport.sent[0].key, transport.sent[1].key);
    expect(flusher.pendingCount, 0);
    expect(flusher.deadCount, 0);
  });

  test('a transport failure consumes no budget and stops the pass', () async {
    flusher = build(<TransportResult>[offline()]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    await flusher.submit(mkOp('b', assigns: 'local_b'));
    await settle();

    // Only the head was tried: there is no network, so burning through the rest
    // would collect identical failures and inflate every counter for one cause.
    expect(transport.sent.length, 1);
    expect(flusher.state, FlushState.pausedOffline);
    expect(flusher.deadCount, 0);
  });

  test('being offline for a long time never dead-letters a valid write', () async {
    // The whole point of the no-budget rule. Far more attempts than either
    // budget would allow, and the write is still there waiting.
    flusher = build(<TransportResult>[offline()]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    for (int i = 0; i < kServerBudget + kPendingBudget + 5; i++) {
      await settle();
    await flusher.flush(force: true);
      await settle();
    }

    expect(flusher.deadCount, 0);
    expect(flusher.pendingCount, 1);
    final QueuedOp head = flusher.doc.ops.first;
    expect(head.serverAttempts, 0);
    expect(head.pendingAttempts, 0);
    // ...but it does record that it reached the wire, which is what stops a
    // create+delete pair from being annihilated after a lost response.
    expect(head.attempts, greaterThan(0));
  });

  test('a defer pushes nextAt out, so a trigger storm cannot hammer a dead socket',
      () async {
    flusher = build(<TransportResult>[offline()]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    expect(transport.sent.length, 1);
    expect(flusher.doc.ops.first.nextAtMs, greaterThan(now));

    // Three more triggers, none of them due yet.
    flusher.kick();
    flusher.kick();
    await flusher.flush();
    await settle();
    expect(transport.sent.length, 1);
  });

  test('repeated 5xx exhausts the budget and dead-letters as unconfirmed', () async {
    flusher = build(<TransportResult>[http(500)]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    for (int i = 0; i < kServerBudget + 2; i++) {
      await settle();
    await flusher.flush(force: true);
      await settle();
    }

    expect(transport.sent.length, kServerBudget);
    expect(flusher.pendingCount, 0);
    expect(flusher.deadCount, 1);
    expect(flusher.doc.dead.single.reason, DeadReason.unconfirmed);
  });

  test('409 has its own budget and reuses the key every time', () async {
    // A server from before the two-minute takeover never releases a key stranded
    // in `pending`, so without a bound this would 409 until the phone died.
    flusher = build(<TransportResult>[http(409, retryAfter: 1)]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    for (int i = 0; i < kPendingBudget + 2; i++) {
      await settle();
    await flusher.flush(force: true);
      await settle();
    }

    expect(transport.sent.length, kPendingBudget);
    expect(transport.sent.map((ResolvedOp o) => o.key).toSet().length, 1);
    expect(flusher.doc.dead.single.reason, DeadReason.unconfirmed);
    expect(flusher.doc.dead.single.errorMessage, contains("couldn't confirm"));
  });

  test('a terminal failure does not block the ops behind it', () async {
    // The leading offline() is what gets all three ops queued: submit() attempts
    // inline whenever the queue is empty, and a terminal result there THROWS to
    // the editor instead of dead-lettering (see the submit group below).
    flusher = build(<TransportResult>[
      offline(),
      ok(id: 'srvA'),
      http(400, message: 'Invalid status'),
      ok(id: 'srvC'),
    ]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    await flusher.submit(mkOp('b', kind: OpKind.updateTask, target: 'srv9', body: <String, dynamic>{'status': 'nope'}));
    await flusher.submit(mkOp('c', assigns: 'local_c'));
    await settle();
    await flusher.flush(force: true);
    await settle();

    expect(transport.sent.length, 4);
    expect(flusher.deadCount, 1);
    expect(flusher.doc.dead.single.reason, DeadReason.rejected);
    expect(flusher.doc.dead.single.errorStatus, 400);
    expect(flusher.pendingCount, 0);
  });

  test('a dead create takes its dependents with it, unsent', () async {
    flusher = build(<TransportResult>[
      offline(),
      http(400, message: 'Title is required'),
      ok(id: 'srvZ'),
    ]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    await flusher.submit(mkOp('b',
        kind: OpKind.updateTask,
        target: 'local_a',
        deps: <String>['local_a'],
        body: <String, dynamic>{'title': 'edited'}));
    await flusher.submit(mkOp('c',
        assigns: 'local_c',
        deps: <String>['local_a'],
        body: <String, dynamic>{'title': 'sub', 'parentTaskId': 'local_a'}));
    await flusher.submit(mkOp('z', assigns: 'local_z'));

    await settle();
    await flusher.flush(force: true);
    await settle();

    // The create (twice — the offline attempt, then the 400) and the unrelated
    // op. The two dependents never went at all: three 404s and three baffling
    // dead letters for one cause helps nobody.
    expect(transport.sent.length, 3);
    expect(flusher.deadCount, 3);
    expect(
      flusher.doc.dead.map((QueuedOp o) => o.reason).toList(),
      <DeadReason>[DeadReason.rejected, DeadReason.orphaned, DeadReason.orphaned],
    );
    expect(flusher.pendingCount, 0);
  });

  test('a create\'s server id resolves everything queued behind it', () async {
    flusher = build(<TransportResult>[
      offline(),
      ok(id: 'srv1'),
      ok(status: 200, id: 'srv1'),
      ok(id: 'srv2'),
    ]);
    final Map<String, dynamic> patchBody = <String, dynamic>{'title': 'edited'};
    final Map<String, dynamic> subBody = <String, dynamic>{'title': 'sub', 'parentTaskId': 'local_a'};

    await flusher.submit(mkOp('a', assigns: 'local_a'));
    await flusher.submit(mkOp('b',
        kind: OpKind.updateTask, target: 'local_a', deps: <String>['local_a'], body: patchBody));
    await flusher.submit(mkOp('c',
        assigns: 'local_c', deps: <String>['local_a'], body: subBody));

    await settle();
    await flusher.flush(force: true);
    await settle();

    expect(transport.sent[2].path, '/tasks/srv1');
    expect(transport.sent[3].body!['parentTaskId'], 'srv1');
    // And the PERSISTED bodies were never touched — that is what keeps the
    // idempotency body hash stable across retries.
    expect(subBody['parentTaskId'], 'local_a');
    expect(flusher.doc.idMap['local_a'], 'srv1');
  });

  test('404 is success on a delete and terminal on anything else', () async {
    flusher = build(<TransportResult>[http(404)]);
    await flusher.submit(mkOp('d', kind: OpKind.deleteTask, target: 'srv1'));
    await settle();
    await flusher.flush(force: true);
    await settle();
    expect(flusher.pendingCount, 0);
    expect(flusher.deadCount, 0);

    flusher.dispose();
    flusher = build(<TransportResult>[offline(), http(404)]);
    await flusher.submit(mkOp('p',
        kind: OpKind.updateTask, target: 'srv1', body: <String, dynamic>{'title': 'x'}));
    await settle();
    await flusher.flush(force: true);
    await settle();
    expect(flusher.deadCount, 1);
    expect(flusher.doc.dead.single.reason, DeadReason.rejected);
  });

  test('a 401 pauses without charging the op, and resumes on the same key', () async {
    flusher = build(<TransportResult>[http(401), ok()]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    await settle();

    expect(flusher.state, FlushState.pausedAuth);
    expect(flusher.pendingCount, 1);
    expect(flusher.doc.ops.single.attempts, 0);

    await flusher.submit(mkOp('b', assigns: 'local_b'));
    await settle();
    // Still paused: nothing more goes out until the session is back.
    expect(transport.sent.length, 1);

    await flusher.setScope('u1'); // signed in again
    await settle();
    expect(transport.sent.length, greaterThanOrEqualTo(2));
    expect(transport.sent[0].key, transport.sent[1].key);
  });

  test('the user id is re-checked before every send, not once per pass', () async {
    // Namespacing a file is not a security boundary — the ops are already in
    // memory. Without this check, user A's writes go out on user B's token.
    int calls = 0;
    transport = FakeTransport(<TransportResult>[ok(id: 'srv1')]);
    flusher = QueueFlusher(
      store: store,
      transport: transport,
      currentUserId: () async {
        calls++;
        return calls <= 1 ? 'u1' : 'u2';
      },
      onChanged: (QueueDoc _, String? __, FlushState ___, bool ____) {},
      onSent: (QueuedOp _, String __, Map<String, dynamic>? ___) {},
      versionUnder: (Map<String, dynamic> _) => null,
      onDrained: (Set<OpEntity> _) {},
      nowMs: () => now,
    );

    await flusher.submit(mkOp('a', assigns: 'local_a'));
    await flusher.submit(mkOp('b', assigns: 'local_b'));
    await settle();
    await flusher.flush(force: true);
    await settle();

    expect(transport.sent.length, lessThanOrEqualTo(1));
  });

  test('an op that outlived the expiry window is dead-lettered', () async {
    flusher = build(<TransportResult>[ok()]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    await settle();
    expect(flusher.pendingCount, 0);

    // A second op, then jump the clock past the window before it can go.
    flusher.dispose();
    flusher = build(<TransportResult>[offline()]);
    await flusher.submit(mkOp('b', assigns: 'local_b'));
    await settle();
    expect(flusher.pendingCount, 1);

    now += const Duration(days: kExpiryDays + 1).inMilliseconds;
    await settle();
    await flusher.flush(force: true);
    await settle();

    expect(flusher.deadCount, 1);
    expect(flusher.doc.dead.single.reason, DeadReason.expired);
  });

  group('submit', () {
    test('returns sent on an immediate success', () async {
      flusher = build(<TransportResult>[ok()]);
      expect((await flusher.submit(mkOp('a', assigns: 'local_a'))).outcome,
          SubmitOutcome.sent);
      expect(serverTasks.single['id'], 'srv1');
    });

    test('THROWS on an immediate rejection and never dead-letters it', () async {
      // Online, a 400 must still surface inline in the editor exactly as it did
      // before the queue existed. Only genuinely deferred writes can become
      // "Unsent changes".
      flusher = build(<TransportResult>[http(400, message: 'Title is required')]);
      await expectLater(
        flusher.submit(mkOp('a', assigns: 'local_a')),
        throwsA(isA<ApiException>()
            .having((ApiException e) => e.message, 'message', 'Title is required')),
      );
      expect(flusher.deadCount, 0);
      expect(flusher.pendingCount, 0);
    });

    test('returns deferred and keeps the op when there is no network', () async {
      flusher = build(<TransportResult>[offline()]);
      expect((await flusher.submit(mkOp('a', assigns: 'local_a'))).outcome,
          SubmitOutcome.deferred);
      expect(flusher.pendingCount, 1);
    });

    test('defers without sending when something is already queued', () async {
      flusher = build(<TransportResult>[offline()]);
      await flusher.submit(mkOp('a', assigns: 'local_a'));
      expect(transport.sent.length, 1);

      expect((await flusher.submit(mkOp('b', assigns: 'local_b'))).outcome,
          SubmitOutcome.deferred);
      await settle();
      // Strict FIFO: b cannot jump ahead of a, and a is in backoff.
      expect(transport.sent.length, 1);
      expect(flusher.pendingCount, 2);
    });

    test('a task typed then deleted before anything was sent is annihilated', () async {
      // 'first' occupies the head and fails offline, so 'a' is queued behind it
      // and never reaches the wire. Deleting it then costs nothing at all.
      flusher = build(<TransportResult>[offline()]);
      await flusher.submit(mkOp('first', assigns: 'local_first'));
      await flusher.submit(mkOp('a', assigns: 'local_a'));
      await settle();
      expect(flusher.pendingCount, 2);
      expect(transport.sent.length, 1);

      await flusher.submit(mkOp('d',
          kind: OpKind.deleteTask, target: 'local_a', deps: <String>['local_a']));
      await settle();

      expect(flusher.pendingCount, 1);
      expect(flusher.doc.ops.single.assigns, 'local_first');
      expect(transport.sent.length, 1);
    });

    test('after an unanswered send, the delete must still run', () async {
      // The create reached the wire and the answer was lost, so a row may exist
      // that only the delete can clean up. Annihilating both would leak it.
      flusher = build(<TransportResult>[offline()]);
      await flusher.submit(mkOp('a', assigns: 'local_a'));
      await settle();
      expect(flusher.doc.ops.single.attempts, greaterThan(0));

      await flusher.submit(mkOp('d',
          kind: OpKind.deleteTask, target: 'local_a', deps: <String>['local_a']));
      await settle();
      expect(flusher.pendingCount, 2);
    });

    test('the queue refuses new work at its cap rather than growing forever', () async {
      flusher = build(<TransportResult>[offline()]);
      for (int i = 0; i < kMaxPending; i++) {
        await flusher.submit(mkOp('op$i', assigns: 'local_$i'));
      }
      expect(flusher.pendingCount, kMaxPending);
      await expectLater(flusher.submit(mkOp('over', assigns: 'local_over')),
          throwsA(isA<QueueFullException>()));
      expect(flusher.pendingCount, kMaxPending);
    });
  });

  // Whoever saves something hears what became of it. "Saved offline" is for when there is
  // no signal, not for when something else is still on its way.
  group('a change made while another is on its way', () {
    late HeldTransport server;
    setUp(() => flusher = build(const <TransportResult>[], via: server = HeldTransport()));

    Matcher refusedWith(String message) => throwsA(isA<ApiException>()
        .having((ApiException e) => e.message, 'message', message));

    test('is sent after it, and says so', () async {
      final first = flusher.submit(mkOp('a', assigns: 'local_a'));
      await settle();
      final second = flusher.submit(mkOp('b', assigns: 'local_b'));
      await settle();
      expect(server.sent, hasLength(1)); // one at a time

      server.answer(ok(id: 'srv_a'));
      await settle();
      server.answer(ok(id: 'srv_b'));
      expect((await first).outcome, SubmitOutcome.sent);
      expect((await second).outcome, SubmitOutcome.sent);
      expect(((await second).response!['task'] as Map<String, dynamic>)['id'], 'srv_b');
    });

    test('says so as well when several taps went out as one', () async {
      QueuedOp tap(String id) => mkOp(id,
          kind: OpKind.checkInHabit,
          target: 'h1',
          body: <String, dynamic>{'delta': 1, 'date': '2026-12-29'},
          key: 'key_$id${'0' * 8}');
      final taps = <Future<({SubmitOutcome outcome, Map<String, dynamic>? response})>>[
        flusher.submit(tap('a')),
      ];
      await settle();
      taps
        ..add(flusher.submit(tap('b')))
        ..add(flusher.submit(tap('c')));
      await settle();
      server.answer(ok(status: 200));
      await settle();
      server.answer(ok(status: 200));

      expect(<SubmitOutcome>[for (final tap in taps) (await tap).outcome],
          everyElement(SubmitOutcome.sent));
      expect(server.sent.map((ResolvedOp o) => o.body!['delta']), <int>[1, 2]);
    });

    test('and so does a second tick on the same task, which goes nowhere', () async {
      final first = flusher.submit(mkOp('a', kind: OpKind.completeTask, target: 't1'));
      await settle();
      final second = flusher.submit(mkOp('b', kind: OpKind.completeTask, target: 't1'));
      await settle();
      server.answer(ok(status: 200));

      expect((await first).outcome, SubmitOutcome.sent);
      expect((await second).outcome, SubmitOutcome.sent);
      expect(server.sent, hasLength(1));
    });

    test('is refused to whoever made it, and kept: they may be somewhere else by then', () async {
      final first = flusher.submit(mkOp('a', assigns: 'local_a'));
      await settle();
      final Future<void> heard = Future.wait(<Future<void>>[
        for (final String id in <String>['b', 'c', 'd'])
          expectLater(flusher.submit(mkOp(id, assigns: 'local_$id')), refusedWith('Not $id')),
      ]);
      await settle();
      server.answer(ok());
      for (final String id in <String>['b', 'c', 'd']) {
        await settle();
        server.answer(http(400, message: 'Not $id'));
      }

      await heard;
      expect((await first).outcome, SubmitOutcome.sent);
      expect(flusher.doc.dead.map((QueuedOp o) => o.id), <String>['b', 'c', 'd']);
      expect(flusher.pendingCount, 0);
    });

    test('takes what was done to it along when it is refused, and can be tried again', () async {
      unawaited(flusher.submit(mkOp('x', assigns: 'local_x')));
      await settle();
      final task = flusher.submit(mkOp('a', assigns: 'local_a'));
      await settle();
      final tick = flusher.submit(mkOp('t',
          kind: OpKind.completeTask, target: 'local_a', deps: <String>['local_a']));
      await settle();
      final Future<void> heard = Future.wait(<Future<void>>[
        expectLater(task, refusedWith('No')),
        expectLater(tick, refusedWith('What it belongs to was not saved.')),
      ]);
      server.answer(ok());
      await settle();
      server.answer(http(400, message: 'No'));
      await heard;
      expect(flusher.doc.dead.map((QueuedOp o) => o.id), <String>['a', 't']);

      await flusher.retryDead('a');
      await settle();
      server.answer(ok(id: 'srv_a'));
      await settle();
      server.answer(ok(status: 200));
      await settle();
      expect(server.sent.last.path, '/tasks/srv_a/complete');
      expect(flusher.deadCount, 0);
    });

    test('is as good as sent when somebody else has finished the task already', () async {
      unawaited(flusher.submit(mkOp('x', assigns: 'local_x')));
      await settle();
      final tick = flusher.submit(mkOp('t',
          kind: OpKind.completeTask, target: 't1', body: <String, dynamic>{'on': '2026-12-29'}));
      await settle();
      server.answer(ok());
      await settle();
      server.answer(http(409));
      expect((await tick).outcome, SubmitOutcome.sent);
      expect(flusher.deadCount, 0);
    });

    test('says so too when it puts right what was refused', () async {
      unawaited(flusher.submit(mkOp('x', assigns: 'local_x')));
      await settle();
      final Future<void> heard =
          expectLater(flusher.submit(mkOp('a', assigns: 'local_a')), refusedWith('No'));
      await settle();
      server.answer(ok());
      await settle();
      server.answer(http(400, message: 'No'));
      await heard;

      unawaited(flusher.submit(mkOp('y', assigns: 'local_y')));
      await settle();
      final Future<Submitted> again = flusher.submit(mkOp('e',
          kind: OpKind.updateTask,
          target: 'local_a',
          deps: <String>['local_a'],
          body: <String, dynamic>{'title': 'Better'}));
      await settle();
      server.answer(ok());
      await settle();
      server.answer(ok());
      expect((await again).outcome, SubmitOutcome.sent);
      expect(flusher.deadCount, 0);
    });

    test('hears why it is given up, when what it belongs to was refused', () async {
      final task = flusher.submit(mkOp('a', assigns: 'local_a'));
      await settle();
      final step = flusher.submit(mkOp('b',
          kind: OpKind.updateTask,
          target: 'local_a',
          deps: <String>['local_a'],
          body: <String, dynamic>{'title': 'x'}));
      await settle();
      final heard = Future.wait(<Future<void>>[
        expectLater(task, throwsA(isA<ApiException>())),
        expectLater(
            step,
            throwsA(isA<ApiException>().having((ApiException e) => e.message, 'message',
                'What it belongs to was not saved.'))),
      ]);
      server.answer(http(400));

      await heard;
      expect(flusher.doc.dead.single.id, 'b'); // what was typed is still there
    });

    test('waits like the other one when that finds no signal', () async {
      final first = flusher.submit(mkOp('a', assigns: 'local_a'));
      await settle();
      final second = flusher.submit(mkOp('b', assigns: 'local_b'));
      await settle();
      server.answer(offline());

      expect((await first).outcome, SubmitOutcome.deferred);
      expect((await second).outcome, SubmitOutcome.deferred);
      expect(server.sent, hasLength(1));
      expect(flusher.pendingCount, 2);
    });

    test('leaves nobody waiting when somebody signs out', () async {
      unawaited(flusher.submit(mkOp('a', assigns: 'local_a')));
      await settle();
      final second = flusher.submit(mkOp('b', assigns: 'local_b'));
      await settle();
      uid = null;
      await flusher.setScope(null);
      server.answer(ok());
      expect((await second).outcome, SubmitOutcome.deferred);
    });

    test('nor when the app goes over to another server', () async {
      unawaited(flusher.submit(mkOp('a', assigns: 'local_a')));
      await settle();
      final second = flusher.submit(mkOp('b', assigns: 'local_b'));
      await settle();
      flusher.dispose();
      expect((await second.timeout(const Duration(seconds: 1))).outcome, SubmitOutcome.deferred);
    });

    testWidgets('does not wait long for those ahead of it', (WidgetTester tester) async {
      store = _InMemory()..setScope('u1');
      flusher = build(const <TransportResult>[], via: server);
      SubmitOutcome? second;
      unawaited(flusher.submit(mkOp('a', assigns: 'local_a')));
      await tester.pump();
      unawaited(flusher.submit(mkOp('b', assigns: 'local_b')).then((r) => second = r.outcome));
      await tester.pump(const Duration(seconds: 4));
      expect(second, isNull);
      await tester.pump(const Duration(seconds: 2));
      expect(second, SubmitOutcome.deferred);

      // Nobody is there any more to hear that it was refused.
      server.answer(ok());
      await tester.pump();
      server.answer(http(400));
      await tester.pump();
      expect(flusher.deadCount, 1);
    });

    testWidgets('and hears at once that there is no signal', (WidgetTester tester) async {
      store = _InMemory()..setScope('u1');
      flusher = build(const <TransportResult>[], via: server);
      final List<SubmitOutcome> heard = <SubmitOutcome>[];
      for (final String id in <String>['a', 'b', 'c']) {
        unawaited(flusher.submit(mkOp(id, assigns: 'local_$id')).then((r) => heard.add(r.outcome)));
        await tester.pump();
      }
      server.answer(offline());
      await tester.pump();
      expect(heard, List<SubmitOutcome>.filled(3, SubmitOutcome.deferred));
      flusher.dispose(); // it would try again in a moment
    });

    testWidgets('nor does it give up while its own answer is written down',
        (WidgetTester tester) async {
      final _InMemory disk = _InMemory()..setScope('u1');
      store = disk;
      flusher = build(const <TransportResult>[], via: server);
      SubmitOutcome? heard;
      unawaited(flusher.submit(mkOp('a', assigns: 'local_a')).then((r) => heard = r.outcome));
      await tester.pump(const Duration(milliseconds: 4990));
      disk.gate = Completer<void>();
      server.answer(ok());
      await tester.pump(const Duration(milliseconds: 20));
      expect(heard, isNull);
      disk.gate!.complete();
      await tester.pump();
      expect(heard, SubmitOutcome.sent);
    });

    testWidgets('but does wait for its own answer', (WidgetTester tester) async {
      store = _InMemory()..setScope('u1');
      flusher = build(const <TransportResult>[], via: server);
      SubmitOutcome? second;
      unawaited(flusher.submit(mkOp('a', assigns: 'local_a')));
      await tester.pump();
      unawaited(flusher.submit(mkOp('b', assigns: 'local_b')).then((r) => second = r.outcome));
      await tester.pump(const Duration(seconds: 4));
      server.answer(ok());
      await tester.pump(const Duration(seconds: 10));
      expect(second, isNull);
      server.answer(ok(id: 'srv_b'));
      await tester.pump();
      expect(second, SubmitOutcome.sent);
    });
  });

  for (final (String what, TransportResult answer, Matcher heard)
      in <(String, TransportResult, Matcher)>[
    (
      'sent',
      ok(),
      completion(isA<Submitted>()
          .having((Submitted r) => r.outcome, 'outcome', SubmitOutcome.sent))
    ),
    ('refused', http(400), throwsA(isA<ApiException>())),
  ]) {
    test('a change is said to be $what also when that is quicker than writing it down', () async {
      store = _SlowDisk()..setScope('u1');
      final List<Completer<void>> writes = (store as _SlowDisk).writes;
      flusher = build(<TransportResult>[answer]);
      final Future<Submitted> saved = flusher.submit(mkOp('a', assigns: 'local_a'));
      await pump();
      writes[1].complete(); // that it goes out
      await pump();
      expect(transport.sent, hasLength(1));
      writes[2].complete(); // that it is gone
      await pump();
      writes[0].complete();
      await expectLater(saved, heard);
    });
  }

  // Promised is promised: "saved offline" was said of the first.
  for (final (String what, QueuedOp Function(String id) same) in <(String, QueuedOp Function(String))>[
    (
      'tap',
      (String id) => mkOp(id,
          kind: OpKind.checkInHabit,
          target: 'h1',
          body: <String, dynamic>{'delta': 1, 'date': '2026-12-29'},
          key: 'key_$id${'0' * 8}')
    ),
    ('tick', (String id) => mkOp(id, kind: OpKind.completeTask, target: 't1')),
  ]) {
    test('a $what kept for later is not lost when the next one goes with it and is refused',
        () async {
      flusher = build(<TransportResult>[
        const TransportResult(status: null, hadResponse: false, neverSent: true),
        http(400),
      ]);
      expect((await flusher.submit(same('a'))).outcome, SubmitOutcome.deferred);
      now += const Duration(minutes: 10).inMilliseconds;
      await expectLater(flusher.submit(same('b')), throwsA(isA<ApiException>()));
      expect(flusher.doc.dead.single.id, 'a');
    });
  }

  test('a change waits when the keystore cannot say who is signed in', () async {
    final List<Object> unhandled = <Object>[];
    await runZonedGuarded(() async {
      bool broken = true;
      transport = FakeTransport(<TransportResult>[ok()]);
      flusher = QueueFlusher(
        store: store,
        transport: transport,
        currentUserId: () async => broken ? throw StateError('keystore') : uid,
        onChanged: (QueueDoc _, String? __, FlushState ___, bool ____) {},
        onSent: (QueuedOp _, String __, Map<String, dynamic>? ___) {},
        versionUnder: (Map<String, dynamic> _) => null,
        onDrained: (Set<OpEntity> _) {},
        nowMs: () => now,
      );
      expect((await flusher.submit(mkOp('a', assigns: 'local_a'))).outcome, SubmitOutcome.deferred);
      broken = false;
      await flusher.flush();
      expect(transport.sent, hasLength(1));
    }, (Object e, StackTrace _) => unhandled.add(e));
    expect(unhandled, isEmpty);
  });

  test('a change made while the queue was only looked at is sent, and says so', () async {
    // Every answer of the server has the queue looked at, and asking the keystore who is
    // signed in takes a moment.
    final Completer<void> keystore = Completer<void>();
    transport = FakeTransport(<TransportResult>[ok()]);
    flusher = QueueFlusher(
      store: store,
      transport: transport,
      currentUserId: () async {
        await keystore.future;
        return uid;
      },
      onChanged: (QueueDoc _, String? __, FlushState ___, bool ____) {},
      onSent: (QueuedOp _, String __, Map<String, dynamic>? ___) {},
      versionUnder: (Map<String, dynamic> _) => null,
      onDrained: (Set<OpEntity> _) {},
      nowMs: () => now,
    );
    unawaited(flusher.flush());
    final saved = flusher.submit(mkOp('a', assigns: 'local_a'));
    await settle();
    keystore.complete();
    expect((await saved).outcome, SubmitOutcome.sent);
  });

  group('dead letter', () {
    test('retry reuses the key when the server released it', () async {
      // A handler returning non-2xx makes withIdempotency delete the key row, so
      // it is free again — and reusing it keeps the lost-response protection for
      // the retry, which a fresh key would throw away for nothing.
      flusher = build(<TransportResult>[offline(), http(400), offline()]);
      await flusher.submit(mkOp('a', assigns: 'local_a'));
      await settle();
    await flusher.flush(force: true);
      await settle();

      expect(flusher.deadCount, 1);
      final QueuedOp dead = flusher.doc.dead.single;
      expect(dead.errorStatus, 400);

      await flusher.retryDead(dead.id);
      expect(flusher.doc.ops.single.key, dead.key);
      expect(flusher.deadCount, 0);
    });

    test('retry after a 422 mints a FRESH key', () async {
      // A 422 is thrown before the handler runs, so the key was never released
      // and is still bound to the other body hash. The same key would 422 forever.
      flusher = build(<TransportResult>[offline(), http(422)]);
      await flusher.submit(mkOp('a', assigns: 'local_a'));
      await settle();
    await flusher.flush(force: true);
      await settle();

      expect(flusher.deadCount, 1);
      final QueuedOp dead = flusher.doc.dead.single;
      expect(dead.errorStatus, 422);
      final String? oldKey = dead.key;

      // Asserted before the retry's own kick() can run: the scripted transport
      // would 422 it again and empty the queue.
      await flusher.retryDead(dead.id);
      expect(flusher.doc.ops.single.key, isNot(oldKey));
      expect(flusher.doc.ops.single.key!.length, 32);
    });

    test('retry after a CONFLICT drops the precondition, or it 409s forever', () async {
      // A 409 here means somebody else changed the row after this edit was made.
      // The version it names will never be current again, so retrying with it
      // could only conflict again — "Try again" has to mean "send it anyway".
      flusher = build(<TransportResult>[offline(), http(409)]);
      await flusher.submit(mkOp('p',
          kind: OpKind.updateTask,
          target: 'srv1',
          body: <String, dynamic>{
            'title': 'edited offline',
            kPreconditionKey: '2026-08-05T10:00:00.000Z',
          }));
      await settle();
      await flusher.flush(force: true);
      await settle();

      expect(flusher.deadCount, 1);
      final QueuedOp dead = flusher.doc.dead.single;
      expect(dead.errorStatus, 409);
      expect(dead.body![kPreconditionKey], isNotNull);

      await flusher.retryDead(dead.id);
      final QueuedOp revived = flusher.doc.ops.single;
      expect(revived.body!.containsKey(kPreconditionKey), isFalse);
      // The edit itself is intact — only the version it was based on is gone.
      expect(revived.body!['title'], 'edited offline');
    });

    test('retry after any OTHER rejection keeps the body whole', () async {
      flusher = build(<TransportResult>[offline(), http(400)]);
      await flusher.submit(mkOp('p',
          kind: OpKind.updateTask,
          target: 'srv1',
          body: <String, dynamic>{
            'title': 'x',
            kPreconditionKey: '2026-08-05T10:00:00.000Z',
          }));
      await settle();
      await flusher.flush(force: true);
      await settle();

      await flusher.retryDead(flusher.doc.dead.single.id);
      expect(flusher.doc.ops.single.body![kPreconditionKey], isNotNull);
    });

    test('discard removes only the row asked for', () async {
      flusher = build(<TransportResult>[offline(), http(400), http(400), offline()]);
      await flusher.submit(mkOp('a', assigns: 'local_a'));
      await flusher.submit(mkOp('b', assigns: 'local_b'));
      await settle();
    await flusher.flush(force: true);
      await settle();
      expect(flusher.deadCount, 2);

      await flusher.discardDead(flusher.doc.dead.first.id);
      expect(flusher.deadCount, 1);
    });
  });

  group('the queue can change under a send', () {
    test('a delete does NOT annihilate a create that is on the wire', () async {
      // REGRESSION. submit() runs without the single-flight guard on purpose —
      // it has to stay responsive while the queue drains. Without an in-flight
      // check the collapse could delete the very op a send was awaiting, and the
      // outcome handler would then act on whatever moved into its place.
      // `attempts` does not cover this: it increments when a send FAILS, so an
      // op still in flight sits at attempts == 0.
      final GatedTransport gated = GatedTransport(ok(id: 'srvA'));
      flusher = QueueFlusher(
        store: store,
        transport: gated,
        currentUserId: () async => uid,
        onChanged: (QueueDoc _, String? __, FlushState ___, bool ____) {},
        onSent: (QueuedOp _, String __, Map<String, dynamic>? ___) {},
        versionUnder: (Map<String, dynamic> _) => null,
        onDrained: (Set<OpEntity> _) {},
        nowMs: () => now,
      );

      unawaited(flusher.submit(mkOp('a', assigns: 'local_a')));
      await settle();
      expect(gated.sent.length, 1);
      expect(flusher.inFlightOpId, isNotNull);

      unawaited(flusher.submit(mkOp('d',
          kind: OpKind.deleteTask, target: 'local_a', deps: <String>['local_a'])));
      await settle();
      // Both survive: the create may already exist on the server, so only the
      // delete can clean it up.
      expect(flusher.pendingCount, 2);

      gated.gate.complete();
      await settle();

      // The create was acked, its id recorded, and the delete then went out
      // against the REAL id — which is only possible because it was still there.
      expect(flusher.doc.idMap['local_a'], 'srvA');
      expect(gated.sent.length, 2);
      expect(gated.sent[1].method, 'DELETE');
      expect(gated.sent[1].path, '/tasks/srvA');
    });

    test('a response landing after a scope change never touches the new queue',
        () async {
      // REGRESSION. The user-id check sat before the send only, and the outcome
      // handlers took `_doc.ops.first`. A send that straddled a sign-out and a
      // sign-in as somebody else therefore had its outcome applied to whatever
      // _doc held by then, deleting one of THAT account's ops.
      //
      // Two guards now prevent it and EITHER ALONE is sufficient: the handlers
      // look their op up by id, and the scope is re-checked after the await.
      // This test pins the pair — verified by removing both, which makes it
      // fail, and by removing each alone, which does not. That redundancy is
      // deliberate on a cross-account path; it is not an accident.
      final GatedTransport gated = GatedTransport(ok(id: 'srvA'));
      flusher = QueueFlusher(
        store: store,
        transport: gated,
        currentUserId: () async => uid,
        onChanged: (QueueDoc _, String? __, FlushState ___, bool ____) {},
        onSent: (QueuedOp _, String __, Map<String, dynamic>? ___) {},
        versionUnder: (Map<String, dynamic> _) => null,
        onDrained: (Set<OpEntity> _) {},
        nowMs: () => now,
      );

      unawaited(flusher.submit(mkOp('a', assigns: 'local_a')));
      await settle();
      expect(gated.sent.length, 1);

      // Somebody else signs in while that send is still open.
      uid = 'u2';
      final WriteQueueStore other = WriteQueueStore(directory: dir)..setScope('u2');
      await other.save(QueueDoc(
        seq: 1,
        ops: <QueuedOp>[mkOp('theirs', assigns: 'local_theirs').copyWith(seq: 1)],
      ));
      await flusher.setScope('u2');
      await settle();

      gated.gate.complete();
      await settle();

      // u1's response was abandoned: u2's op is untouched and u1's id mapping
      // was NOT written into u2's document.
      expect(flusher.doc.ops.map((QueuedOp o) => o.id), contains('theirs'));
      expect(flusher.doc.idMap.containsKey('local_a'), isFalse);

      // And u1's own work is still in u1's own file, waiting for them.
      final WriteQueueStore u1 = WriteQueueStore(directory: dir)..setScope('u1');
      expect((await u1.load()).ops, isNotEmpty);
    });
  });

  test('retryDead keeps the on-the-wire count', () async {
    // REGRESSION. retryDead rebuilt the op without `attempts`, defaulting it to
    // 0 — which re-armed cancelCreateThenDelete for a create that HAD reached
    // the server and merely lost its answer, leaking the row it made.
    flusher = build(<TransportResult>[offline(), http(400)]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    await settle();
    await flusher.flush(force: true);
    await settle();

    expect(flusher.deadCount, 1);
    final QueuedOp dead = flusher.doc.dead.single;
    expect(dead.attempts, greaterThan(0));

    await flusher.retryDead(dead.id);
    expect(flusher.doc.ops.single.attempts, dead.attempts);
    // The BUDGETS do start fresh — that is the point of retrying.
    expect(flusher.doc.ops.single.serverAttempts, 0);
    expect(flusher.doc.ops.single.pendingAttempts, 0);
  });

  group('the sync cursor', () {
    test('is only advanced when asked, and survives a restart', () async {
      flusher = build(<TransportResult>[ok()]);
      await flusher.setScope('u1');
      expect(flusher.syncCursor, isNull);

      await flusher.advanceSyncCursor('2026-08-05T10:00:00.000Z');
      expect(flusher.syncCursor, '2026-08-05T10:00:00.000Z');

      await flusher.setScope(null);
      await flusher.setScope('u1');
      await settle();
      expect(flusher.syncCursor, '2026-08-05T10:00:00.000Z');
    });

    test('is a no-op while signed out, so it cannot leak between accounts', () async {
      flusher = build(<TransportResult>[ok()]);
      await flusher.setScope(null);
      await flusher.advanceSyncCursor('2026-08-05T10:00:00.000Z');
      expect(flusher.syncCursor, isNull);
    });
  });

  test('getting through again does not cut short a wait the server asked for', () async {
    flusher = build(<TransportResult>[http(503), ok()]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    flusher.networkIsBack();
    await settle();

    expect(transport.sent, hasLength(1));
    expect(flusher.pendingCount, 1);
  });

  group('a change that was still waiting when the app was closed', () {
    Future<void> reopenedAfter(TransportResult answer) async {
      flusher = build(<TransportResult>[answer]);
      await flusher.submit(mkOp('a', assigns: 'local_a'));
      flusher.dispose();
      flusher = build(<TransportResult>[ok()]);
      await flusher.setScope('u1');
      await settle();
    }

    test('goes out as soon as it is opened again, if it was for want of a signal', () async {
      // The wait itself is on disk, up to five minutes of it.
      await reopenedAfter(offline());

      expect(transport.sent, hasLength(1));
      expect(flusher.pendingCount, 0);
    });

    test('goes on waiting if the server asked for that', () async {
      await reopenedAfter(http(503));

      expect(transport.sent, isEmpty);
      expect(flusher.pendingCount, 1);
    });
  });

  test('signing in as somebody else while a queue is still being read', () async {
    final _SlowStore slow = _SlowStore(directory: dir);
    store = slow;
    await slow.save(QueueDoc(seq: 1, ops: <QueuedOp>[mkOp('a', assigns: 'local_a').copyWith(seq: 1)]));
    flusher = build(<TransportResult>[]);
    slow.gate = Completer<void>();
    final Future<void> first = flusher.setScope('u1');
    await settle();
    expect(flusher.account, isNull);
    final Completer<void> late = slow.gate!;
    slow.gate = null;
    uid = 'u2';
    await flusher.setScope('u2');
    late.complete();
    await first;

    expect(flusher.account, 'u2');
    expect(flusher.pendingCount, 0);
  });

  test('asking twice for the same account does not bring back what was sent', () async {
    // A launch does: once for the stored id, once when the server confirms it.
    final _SlowStore slow = _SlowStore(directory: dir);
    store = slow;
    flusher = build(<TransportResult>[offline(), ok()]);
    await flusher.setScope('u1');
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    expect(flusher.pendingCount, 1);

    slow.gate = Completer<void>();
    final Future<void> again = flusher.setScope('u1');
    await settle(); // whoever reads the file now still finds it there
    expect(flusher.pendingCount, 1); // nor does it leave the screen for a moment
    await flusher.flush(force: true); // sent meanwhile
    slow.gate!.complete();
    await again;
    await settle();

    expect(flusher.pendingCount, 0);
    expect(transport.sent, hasLength(2));
  });

  test('nor when it asks again before the file has been read', () async {
    // The server can be quicker than the disk. A session that was stopped came back.
    final _SlowStore slow = _SlowStore(directory: dir);
    store = slow;
    flusher = build(<TransportResult>[offline()]);
    await flusher.setScope('u1');
    await flusher.submit(mkOp('a', assigns: 'local_a'));

    flusher = build(<TransportResult>[ok()]); // a restart
    final Completer<void> one = slow.gate = Completer<void>();
    final Future<void> first = flusher.setScope('u1');
    await settle();
    final Completer<void> two = slow.gate = Completer<void>();
    final Future<void> again = flusher.setScope('u1');
    await settle(); // whoever reads the file now still finds it there
    one.complete();
    await first;
    await settle(); // sent, as soon as it was read
    expect(flusher.pendingCount, 0);
    two.complete();
    await again;
    await settle();

    expect(flusher.account, 'u1');
    expect(flusher.pendingCount, 0);
    expect(transport.sent, hasLength(1));
  });

  test('a signed-out flusher holds nothing in memory', () async {
    flusher = build(<TransportResult>[offline()]);
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    expect(flusher.pendingCount, 1);

    await flusher.setScope(null);
    expect(flusher.pendingCount, 0);

    // ...but the file is RETAINED. It is the user's own unsent work, not the
    // server's cached data, and the two must not share a retention policy.
    await flusher.setScope('u1');
    await settle();
    expect(flusher.doc.ops.length + flusher.doc.dead.length, 1);
  });

  group('a create that may have been saved, though nobody said so', () {
    const int day = 24 * 60 * 60 * 1000;
    late KeepsRows server;

    QueuedOp later(OpKind kind, [Map<String, dynamic>? body]) =>
        mkOp('b', kind: kind, target: 'local_a', deps: <String>['local_a'], body: body, createdAtMs: now);
    QueuedOp edit() => later(OpKind.updateTask, <String, dynamic>{'title': 'b'});
    QueuedOp delete() => later(OpKind.deleteTask);

    setUp(() async {
      server = KeepsRows()..instead = offline(); // it gets there, the answer does not get back
      flusher = build(const <TransportResult>[], via: server);
      await flusher.submit(mkOp('a', assigns: 'local_a'));
    });

    /// The app gives it up.
    Future<void> givenUp(DeadReason why) async {
      if (why == DeadReason.expired) {
        now += 15 * day;
      } else {
        server.instead = http(503);
      }
      for (int i = 0; i < kServerBudget; i++) {
        await flusher.flush(force: true);
      }
      expect(flusher.doc.dead.first.reason, why);
      server.instead = null;
    }

    for (final DeadReason why in <DeadReason>[DeadReason.unconfirmed, DeadReason.expired]) {
      test('is there once after an edit (${why.name})', () async {
        await givenUp(why);
        await flusher.submit(edit());
        await flusher.flush(force: true);
        await settle();
        expect(server.rows.values, <String>['srv1']);
        expect(server.asked.last, 'PATCH /tasks/srv1');
        expect(flusher.doc.ops.length + flusher.doc.dead.length, 0);
      });

      test('is not there after it was deleted (${why.name})', () async {
        await givenUp(why);
        await flusher.submit(delete());
        await flusher.flush(force: true);
        await settle();
        expect(server.rows, isEmpty);
        expect(flusher.doc.ops.length + flusher.doc.dead.length, 0);
      });

      test('is ticked once, when it had been and is again (${why.name})', () async {
        await flusher.submit(later(OpKind.completeTask));
        await settle();
        await givenUp(why); // the tick with it, and the row shows as not ticked
        await flusher.submit(mkOp('c',
            kind: OpKind.completeTask, target: 'local_a', deps: <String>['local_a'], createdAtMs: now));
        await flusher.flush(force: true);
        await settle();
        // Twice would finish the next occurrence too, of a task that repeats.
        expect(server.asked.where((String r) => r.endsWith('/complete')), hasLength(1));
        expect(flusher.doc.ops.length + flusher.doc.dead.length, 0);
      });

      test('does not take along the delete that was waiting for it (${why.name})', () async {
        await flusher.submit(delete());
        await settle();
        await givenUp(why);
        expect(flusher.doc.dead, hasLength(2));

        await flusher.retryDead(flusher.doc.dead.first.id);
        await flusher.flush(force: true);
        await settle();
        expect(server.rows, isEmpty);
        expect(flusher.doc.ops.length + flusher.doc.dead.length, 0);
      });
    }
  });

  test('a task that is ticked, unticked and ticked again ends up ticked', () async {
    flusher = build(<TransportResult>[offline(), ok()]);
    QueuedOp on(String id, OpKind kind, [Map<String, dynamic>? body]) =>
        mkOp(id, kind: kind, target: 't1', body: body);
    await flusher.submit(on('a', OpKind.completeTask));
    await flusher.submit(on('b', OpKind.updateTask, <String, dynamic>{'status': 'todo'}));
    await flusher.submit(on('c', OpKind.completeTask));
    await flusher.flush(force: true);
    await settle();
    expect(transport.sent.skip(1).map((ResolvedOp o) => '${o.method} ${o.path}'),
        <String>['POST /tasks/t1/complete', 'PATCH /tasks/t1', 'POST /tasks/t1/complete']);
  });

  group('what was given up, tried again while a newer change is on its way,', () {
    late GatedTransport slow;
    late Future<Object?> answer;

    Future<void> tryAgain(TransportResult result) async {
      QueuedOp edit(String id, String target) => mkOp(id,
          kind: OpKind.updateTask,
          target: target,
          body: <String, dynamic>{'title': id, kPreconditionKey: '2026-12-27T09:00:00.000Z'});
      await store.save(QueueDoc(
          seq: 1, dead: <QueuedOp>[edit('old', 't1').copyWith(seq: 1, reason: DeadReason.unconfirmed)]));
      slow = GatedTransport(result);
      flusher = build(const <TransportResult>[], via: slow);
      await flusher.setScope('u1');
      await settle();
      answer = flusher.submit(edit('new', 't1')).then<Object?>((_) => null, onError: (Object e) => e);
      await settle();
      await flusher.retryDead('old');
      slow.gate.complete();
      await answer;
      await settle();
    }

    List<String> left() => <String>[for (final QueuedOp o in flusher.doc.ops) '${o.id} ${o.attempts}'];

    test('is still there when that one is refused', () async {
      await tryAgain(http(400, message: 'Too long'));
      expect(await answer, isA<ApiException>().having((ApiException e) => e.message, 'message', 'Too long'));
      expect(left(), <String>['old 1']);
    });

    test('does not count as sent when the signal goes', () async {
      await tryAgain(offline());
      expect(left(), <String>['old 1', 'new 1']);
    });

    test('is not taken for an edit of what that one made', () async {
      await tryAgain(const TransportResult(status: 200, hadResponse: true, body: <String, dynamic>{
        'task': <String, dynamic>{'id': 't1', 'updatedAt': '2026-12-27T09:00:05.000Z'},
      }));
      expect(slow.sent.last.body, containsPair('title', 'old'));
      expect(slow.sent.last.body, containsPair(kPreconditionKey, '2026-12-27T09:00:00.000Z'));
    });
  });

  group('an edit that is tried again, with a newer one of the same task in line,', () {
    QueuedOp edit(String id, String target, int version) => mkOp(id,
        kind: OpKind.updateTask,
        target: target,
        body: <String, dynamic>{'title': id, kPreconditionKey: '2026-12-27T09:00:0$version.000Z'});

    Future<List<Map<String, dynamic>?>> sentAfter(int refusal) async {
      flusher = build(<TransportResult>[offline(), http(refusal), offline(), ok()]);
      await flusher.submit(edit('old', 't1', 1));
      await flusher.flush(force: true);
      expect(flusher.doc.dead.single.errorStatus, refusal);

      await flusher.submit(edit('new', 't1', 2));
      await flusher.submit(edit('other', 't2', 1));
      await flusher.retryDead('old');
      await flusher.flush(force: true);
      await settle();
      return transport.sent.skip(3).map((ResolvedOp o) => o.body).toList();
    }

    test('goes out in spite of a conflict, and so does that one', () async {
      expect(await sentAfter(409), <Map<String, dynamic>>[
        <String, dynamic>{'title': 'old'},
        <String, dynamic>{'title': 'new'},
        edit('other', 't2', 1).body!,
      ]);
    });

    test('and which had no conflict, leaves it to the server to find one', () async {
      expect(await sentAfter(400), <Map<String, dynamic>>[
        edit('old', 't1', 1).body!,
        edit('new', 't1', 2).body!,
        edit('other', 't2', 1).body!,
      ]);
    });
  });

  group('a row that the server refused', () {
    // A task that was given a goal, and then none, behind something else in line. The
    // goal had been refused.
    for (final bool putRight in <bool>[true, false]) {
      test('comes back without undoing a newer edit (put right: $putRight)', () async {
        await store.save(QueueDoc(seq: 1, dead: <QueuedOp>[
          mkOp('goal', kind: OpKind.createGoal, assigns: 'local_g', body: <String, dynamic>{'name': 'Fit'})
              .copyWith(seq: 1, reason: DeadReason.rejected),
        ]));
        flusher = build(<TransportResult>[
          offline(),
          const TransportResult(status: 201, hadResponse: true, body: <String, dynamic>{
            'task': <String, dynamic>{'id': 'srv1'},
            'goal': <String, dynamic>{'id': 'srv2'},
          }),
        ]);
        await flusher.setScope('u1');
        await flusher.submit(mkOp('first'));
        for (final (String title, String? goal) in <(String, String?)>[('old', 'local_g'), ('new', null)]) {
          await flusher.submit(mkOp(title,
              kind: OpKind.updateTask,
              target: 't1',
              deps: <String>[if (goal != null) goal],
              body: <String, dynamic>{'title': title, 'goalId': goal}));
        }

        if (putRight) {
          await flusher.submit(mkOp('name',
              kind: OpKind.updateGoal,
              target: 'local_g',
              deps: <String>['local_g'],
              body: <String, dynamic>{'name': 'Fitter'}));
        } else {
          await flusher.retryDead('goal');
        }
        await flusher.flush(force: true);
        await settle();
        expect(flusher.doc.ops, isEmpty);
        expect(
          transport.sent.where((ResolvedOp o) => o.method == 'PATCH').map((ResolvedOp o) => o.body),
          <Map<String, dynamic>>[
            <String, dynamic>{'title': 'old', 'goalId': 'srv2'},
            <String, dynamic>{'title': 'new', 'goalId': null},
          ],
        );
      });
    }

    test('cannot be ticked or counted: that would not show, and be done again', () async {
      flusher = build(<TransportResult>[offline(), http(400, message: 'Too much')]);
      await flusher.submit(mkOp('a', assigns: 'local_a'));
      await flusher.flush(force: true);
      for (final OpKind kind in <OpKind>[OpKind.completeTask, OpKind.checkInHabit, OpKind.adjustGoalProgress]) {
        await expectLater(
          flusher.submit(mkOp('b', kind: kind, target: 'local_a', deps: <String>['local_a'])),
          throwsA(isA<ApiException>().having((ApiException e) => e.message, 'message', contains('Too much'))),
        );
      }
      expect(flusher.doc.ops, isEmpty);
      expect(flusher.doc.dead, hasLength(1));
    });

    test('says of what belongs to it that this has to be saved first', () async {
      flusher = build(<TransportResult>[offline(), http(400)]);
      await flusher.submit(mkOp('a', assigns: 'local_a'));
      await flusher.submit(mkOp('step', assigns: 'local_b', deps: <String>['local_a']));
      await settle();
      await flusher.flush(force: true);
      expect(flusher.doc.dead, hasLength(2));
      await expectLater(
        flusher.submit(mkOp('b', kind: OpKind.completeTask, target: 'local_b', deps: <String>['local_b'])),
        // Not "open it": a step has no form of its own.
        throwsA(isA<ApiException>().having((ApiException e) => e.message, 'message', contains('Unsent changes'))),
      );
    });

    test('can be put right after any length of time', () async {
      flusher = build(<TransportResult>[offline(), http(400), ok()]);
      await flusher.submit(mkOp('a', assigns: 'local_a'));
      await flusher.flush(force: true);
      now += 30 * 24 * 60 * 60 * 1000;
      final QueuedOp edit = mkOp('b',
          kind: OpKind.updateTask,
          target: 'local_a',
          deps: <String>['local_a'],
          body: <String, dynamic>{'title': 'b'},
          createdAtMs: now);
      expect((await flusher.submit(edit)).outcome, SubmitOutcome.sent);
      expect(flusher.doc.dead, isEmpty);
    });
  });

  test('a change made while the queue is still being read comes after what is in it', () async {
    final _SlowStore disk = _SlowStore(directory: dir)..setScope('u1');
    await disk.save(QueueDoc(seq: 1, ops: <QueuedOp>[mkOp('a', assigns: 'local_a').copyWith(seq: 1)]));
    store = disk;
    flusher = build(<TransportResult>[offline()]);
    disk.gate = Completer<void>();
    final Future<void> read = flusher.setScope('u1');
    final Future<void> change = flusher.submit(mkOp('b', assigns: 'local_b'));
    await settle();
    disk.gate!.complete();
    await Future.wait(<Future<void>>[read, change]);
    await settle();
    expect(flusher.doc.ops.map((QueuedOp o) => o.id), <String>['a', 'b']);
  });

  test('nothing of one account goes out while the queue of the next is being read', () async {
    final _SlowStore disk = _SlowStore(directory: dir);
    store = disk;
    flusher = build(<TransportResult>[offline(), ok()]);
    await flusher.setScope('u1');
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    await settle();
    expect(transport.sent, hasLength(1));

    // The session expired, and somebody else signs in.
    uid = 'u2';
    disk.gate = Completer<void>();
    final Future<void> next = flusher.setScope('u2');
    await flusher.flush(force: true);
    await settle();
    disk.gate!.complete();
    await next;
    await settle();
    expect(transport.sent, hasLength(1));
  });

  // The server has it, and only the file can say so: nobody was there for the answer.
  group('what was on its way when the app was killed', () {
    const TransportResult refused = TransportResult(
        status: null, hadResponse: false, message: 'refused', neverSent: true);

    /// Send [op], and start again without a signal before the answer is there.
    Future<void> killedDuring(QueuedOp op) async {
      flusher = build(const <TransportResult>[], via: GatedTransport(ok()));
      await flusher.setScope('u1');
      unawaited(flusher.submit(op));
      await settle();
      flusher.dispose();
      flusher = build(<TransportResult>[refused]);
      await flusher.setScope('u1');
      await settle();
    }

    test('is not added to, or it would count twice', () async {
      QueuedOp tap(String id) => mkOp(id,
          kind: OpKind.checkInHabit,
          target: 'h1',
          body: <String, dynamic>{'delta': 1, 'date': '2026-12-29'},
          key: 'key_$id${'0' * 8}');
      await killedDuring(tap('a'));
      await flusher.submit(tap('b'));
      expect(flusher.doc.ops.map((QueuedOp o) => (o.id, o.body!['delta'])),
          <(String, int)>[('a', 1), ('b', 1)]);
      expect(flusher.doc.ops.first.key, tap('a').key);
    });

    test('is deleted there as well', () async {
      await killedDuring(mkOp('c', assigns: 'local_a'));
      await flusher.submit(mkOp('d',
          kind: OpKind.deleteTask, target: 'local_a', deps: <String>['local_a']));
      expect(flusher.doc.ops.map((QueuedOp o) => o.id), <String>['c', 'd']);
    });

    test('does not go out for somebody who signed in while that was noted', () async {
      flusher = build(<TransportResult>[ok()]);
      await flusher.setScope('u1');
      final Future<void> adding = flusher.submit(mkOp('a', assigns: 'local_a'));
      uid = 'u2';
      await adding;
      await settle();
      expect(transport.sent, isEmpty);
    });
  });

  test('a closed queue leaves its file alone, whatever still comes in', () async {
    final GatedTransport gated = GatedTransport(ok());
    flusher = build(const <TransportResult>[], via: gated);
    await flusher.setScope('u1');
    unawaited(flusher.submit(mkOp('a', assigns: 'local_a')));
    await settle();
    flusher.dispose(); // the next one may have opened it already
    gated.gate.complete();
    await settle();
    expect((await store.load()).ops.single.id, 'a');
  });

  test('a write that is turned away at the door is as if it had never gone out', () async {
    flusher = build(<TransportResult>[http(401)]);
    await flusher.setScope('u1');
    await flusher.submit(mkOp('a', assigns: 'local_a'));
    await settle();
    expect(flusher.doc.ops.single.attempts, 0);
  });

  group('a connection that could not be made', () {
    const TransportResult refused = TransportResult(
        status: null, hadResponse: false, message: 'refused', neverSent: true);

    test('is not counted as a send, and is waited out all the same', () async {
      flusher = build(<TransportResult>[refused]);
      await flusher.setScope('u1');
      await flusher.submit(mkOp('a', assigns: 'local_a'));
      await settle();
      expect(flusher.doc.ops.single.attempts, 0);
      expect(flusher.doc.ops.single.nextAtMs, greaterThan(now));
      expect(flusher.state, FlushState.pausedOffline);
      await flusher.flush();
      expect(transport.sent, hasLength(1));
    });

    test('takes a delete and what was to take it back off together, when that '
        'was asked while it was still trying', () async {
      final GatedTransport gated = GatedTransport(refused);
      flusher = build(<TransportResult>[ok()], via: gated);
      await flusher.setScope('u1');
      final QueuedOp delete =
          mkOp('d', kind: OpKind.deleteTask, target: 't1', assigns: 'local_bin');
      final Future<void> deleting = flusher.submit(delete);
      await settle();
      expect(gated.sent, hasLength(1));
      unawaited(flusher.takeBack(
          delete,
          mkOp('r',
              kind: OpKind.restoreTask,
              target: 't1',
              deps: <String>['local_bin'],
              body: <String, dynamic>{'of': 'local_bin'})));
      await settle();
      expect(flusher.doc.ops, hasLength(2));
      gated.gate.complete();
      await deleting;
      expect(flusher.doc.ops, isEmpty);
      // It was taken back, so nobody is to be told that it can't be.
      expect(flusher.canTakeBack(delete), isTrue);
    });

    test('keeps its wait when another step is added to what did not go out', () async {
      flusher = build(<TransportResult>[refused]);
      await flusher.setScope('u1');
      QueuedOp step(String id) => mkOp(id,
          kind: OpKind.checkInHabit,
          target: 'h1',
          body: <String, dynamic>{'delta': 1, 'date': '2026-12-28'},
          key: 'key_$id${'0' * 8}');
      await flusher.submit(step('a'));
      await settle();
      final int wait = flusher.doc.ops.single.nextAtMs;
      await flusher.submit(step('b'));
      await settle();
      expect(flusher.doc.ops.single.body!['delta'], 2);
      expect(flusher.doc.ops.single.nextAtMs, wait);
      expect(transport.sent, hasLength(1));
    });
  });

  // Which of dio's errors mean that not a byte of the request was written.
  test('only a failure to open the connection counts as never sent', () {
    final RequestOptions request = RequestOptions(path: '/tasks');
    bool never(DioExceptionType type, [Object? error]) => ApiException.fromDio(
        DioException(requestOptions: request, type: type, error: error)).neverConnected;
    expect(never(DioExceptionType.connectionTimeout), isTrue);
    expect(never(DioExceptionType.connectionError, const SocketException('refused')), isTrue);
    // What dio makes of a connection closed before the answer.
    expect(never(DioExceptionType.connectionError, const HttpException('closed')), isFalse);
    // A write to a kept connection that has died.
    expect(never(DioExceptionType.unknown, const SocketException('broken pipe')), isFalse);
    expect(never(DioExceptionType.sendTimeout), isFalse);
    expect(never(DioExceptionType.receiveTimeout), isFalse);
  });
}
