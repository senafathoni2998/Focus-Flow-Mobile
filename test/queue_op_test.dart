import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';

/// The offline write queue's entire policy surface lives in queue_op.dart, and
/// every case here is a specific way a user's write could be duplicated, lost,
/// or retried until the battery dies. The file is pure, so all of it is testable
/// without a device.

QueuedOp op({
  String id = 'op_1',
  int seq = 1,
  OpKind kind = OpKind.updateTask,
  String target = 'srv1',
  String? assigns,
  List<String> deps = const <String>[],
  Map<String, dynamic>? body,
  String? key,
  int attempts = 0,
  int createdAtMs = 0,
  int nextAtMs = 0,
}) {
  return QueuedOp(
    id: id,
    seq: seq,
    kind: kind,
    target: target,
    assigns: assigns,
    deps: deps,
    body: body,
    key: key,
    summary: 'summary',
    createdAtMs: createdAtMs,
    attempts: attempts,
    nextAtMs: nextAtMs,
  );
}

void main() {
  group('ids and keys', () {
    test('an idempotency key is 32 hex chars, inside the server 8..200 bound', () {
      final String k = newIdempotencyKey();
      expect(k.length, 32);
      expect(RegExp(r'^[0-9a-f]+$').hasMatch(k), isTrue);
      expect(k.length >= 8 && k.length <= 200, isTrue);
    });

    test('10000 keys are all distinct', () {
      final Set<String> seen = <String>{};
      for (int i = 0; i < 10000; i++) {
        seen.add(newIdempotencyKey());
      }
      expect(seen.length, 10000);
    });

    test('a seeded generator is deterministic', () {
      expect(newIdempotencyKey(rng: Random(1)), newIdempotencyKey(rng: Random(1)));
    });

    test('isLocalId recognises only the real prefix', () {
      expect(isLocalId(newLocalId()), isTrue);
      expect(isLocalId('cmf2x9k0a0000qz3h1v7bd4e1'), isFalse);
      expect(isLocalId('local'), isFalse);
    });
  });

  group('classify', () {
    test('no answer at all is a transport retry, whatever the kind', () {
      for (final OpKind k in OpKind.values) {
        expect(classify(kind: k, status: null, hadResponse: false),
            OpOutcome.retryTransport);
      }
    });

    test('2xx succeeds', () {
      expect(classify(kind: OpKind.createTask, status: 200, hadResponse: true),
          OpOutcome.succeeded);
      expect(classify(kind: OpKind.createTask, status: 201, hadResponse: true),
          OpOutcome.succeeded);
    });

    test('404 is success for DELETES of any entity', () {
      expect(classify(kind: OpKind.deleteTask, status: 404, hadResponse: true),
          OpOutcome.succeeded);
      // Gating this on deleteTask alone dead-lettered a re-sent list delete
      // with "List not found", for a list that IS gone.
      expect(classify(kind: OpKind.deleteList, status: 404, hadResponse: true),
          OpOutcome.succeeded);
      // A completion the server never recorded must NOT be swallowed as success:
      // the op would be dropped and the checkbox would silently un-tick.
      expect(classify(kind: OpKind.completeTask, status: 404, hadResponse: true),
          OpOutcome.terminal);
      expect(classify(kind: OpKind.updateTask, status: 404, hadResponse: true),
          OpOutcome.terminal);
    });

    test('client errors are terminal', () {
      for (final int s in <int>[400, 403, 410, 422]) {
        expect(classify(kind: OpKind.updateTask, status: s, hadResponse: true),
            OpOutcome.terminal);
      }
    });

    test('server errors and throttling are retryable', () {
      for (final int s in <int>[408, 429, 500, 502, 503]) {
        expect(classify(kind: OpKind.updateTask, status: s, hadResponse: true),
            OpOutcome.retryServer);
      }
    });

    test('a 409 WITH Retry-After is the idempotency claim, and is retryable', () {
      expect(
        classify(
            kind: OpKind.createTask,
            status: 409,
            hadResponse: true,
            hasRetryAfter: true),
        OpOutcome.retryPending,
      );
    });

    test('a 409 WITHOUT Retry-After is a permanent conflict, and is terminal', () {
      // Six endpoints answer 409; exactly one — idempotency.ts, "still in
      // progress" — sets Retry-After. The other five are conflicts no retry can
      // fix: a tag or saved-view name already taken, an email already
      // registered, a session that is not running. Treating those as retryable
      // burned all six pending attempts and then dead-lettered them as "we
      // couldn't confirm this was saved", behind a Retry button that could
      // never work.
      expect(
        classify(kind: OpKind.updateTask, status: 409, hadResponse: true),
        OpOutcome.terminal,
      );
    });

    test('401 pauses', () {
      expect(classify(kind: OpKind.createTask, status: 401, hadResponse: true),
          OpOutcome.authPaused);
    });
  });

  group('backoff, due, expiry', () {
    test('backoff is non-decreasing and capped', () {
      Duration prev = Duration.zero;
      for (int i = 0; i < 12; i++) {
        final Duration d = backoffFor(i);
        expect(d >= prev, isTrue, reason: 'attempt $i went backwards');
        prev = d;
      }
      expect(backoffFor(0) > Duration.zero, isTrue);
      expect(backoffFor(5), kMaxBackoff);
      expect(backoffFor(99), kMaxBackoff);
    });

    test('isDue respects the schedule', () {
      const int now = 1000000;
      expect(isDue(op(nextAtMs: now), now), isTrue);
      expect(isDue(op(nextAtMs: now + 3000), now), isFalse);
    });

    test('a wait longer than any backoff we schedule is clock skew, not a wait', () {
      // Set the device clock forward, then back: without this clamp every op is
      // scheduled arbitrarily far ahead and the queue wedges permanently.
      const int now = 1000000;
      final int tenDays = const Duration(days: 10).inMilliseconds;
      expect(isDue(op(nextAtMs: now + tenDays), now), isTrue);
    });

    test('expiry is measured from creation', () {
      final int now = const Duration(days: 20).inMilliseconds;
      final int thirteenDaysAgo = now - const Duration(days: 13).inMilliseconds;
      final int fifteenDaysAgo = now - const Duration(days: 15).inMilliseconds;
      expect(isExpired(op(createdAtMs: thirteenDaysAgo), now), isFalse);
      expect(isExpired(op(createdAtMs: fifteenDaysAgo), now), isTrue);
    });
  });

  group('resolve at dispatch', () {
    test('a local target becomes the mapped server id', () {
      final Resolution r = resolve(
        op(kind: OpKind.updateTask, target: 'local_a', deps: <String>['local_a']),
        <String, String>{'local_a': 'srv1'},
      );
      expect(r.isReady, isTrue);
      expect(r.op!.path, '/tasks/srv1');
      expect(r.op!.method, 'PATCH');
    });

    test('complete and delete resolve to their own paths', () {
      final Resolution c = resolve(
        op(kind: OpKind.completeTask, target: 'local_a', deps: <String>['local_a']),
        <String, String>{'local_a': 'srv1'},
      );
      expect(c.op!.path, '/tasks/srv1/complete');
      expect(c.op!.method, 'POST');

      final Resolution d = resolve(
        op(kind: OpKind.deleteTask, target: 'local_a', deps: <String>['local_a']),
        <String, String>{'local_a': 'srv1'},
      );
      expect(d.op!.path, '/tasks/srv1');
      expect(d.op!.method, 'DELETE');
    });

    test('a parentTaskId in the body is substituted, and the stored body is not', () {
      final Map<String, dynamic> body = <String, dynamic>{
        'title': 'Check the fridge',
        'parentTaskId': 'local_a',
      };
      final QueuedOp o = op(
        kind: OpKind.createTask,
        target: '',
        assigns: 'local_b',
        deps: <String>['local_a'],
        body: body,
      );
      final String before = jsonEncode(o.body);

      final Resolution r = resolve(o, <String, String>{'local_a': 'srv1'});
      expect(r.op!.body!['parentTaskId'], 'srv1');
      expect(r.op!.path, '/tasks');
      expect(r.op!.idPath, 'task.id');

      // THE load-bearing assertion: the persisted body is untouched. If it were
      // rewritten after the key was minted, the server's body hash would change
      // and the retry would 422 forever with no way to recover the write.
      expect(jsonEncode(o.body), before);
      expect(o.body!['parentTaskId'], 'local_a');
    });

    test('a title that merely looks like a local id survives verbatim', () {
      final QueuedOp o = op(
        kind: OpKind.createTask,
        target: '',
        assigns: 'local_b',
        body: <String, dynamic>{'title': 'local_max notes'},
      );
      final Resolution r = resolve(o, <String, String>{'local_max': 'srv9'});
      expect(r.op!.body!['title'], 'local_max notes');
    });

    test('an unmapped local id blocks rather than shipping local_ to the server', () {
      final Resolution r = resolve(
        op(kind: OpKind.updateTask, target: 'local_a', deps: <String>['local_a']),
        <String, String>{},
      );
      expect(r.isReady, isFalse);
      expect(r.op, isNull);
      expect(r.missing, <String>['local_a']);
    });

    test('a server-id target passes straight through', () {
      final Resolution r = resolve(op(target: 'srv1'), <String, String>{});
      expect(r.op!.path, '/tasks/srv1');
    });

    test('unresolvedDeps lists exactly what is missing', () {
      final QueuedOp o = op(deps: <String>['local_a', 'local_b']);
      expect(unresolvedDeps(o, <String, String>{'local_a': 'srv1'}),
          <String>['local_b']);
      expect(unresolvedDeps(o, <String, String>{'local_a': 'x', 'local_b': 'y'}),
          isEmpty);
    });
  });

  group('cascade and annihilation', () {
    List<QueuedOp> chain() => <QueuedOp>[
          op(id: 'c_a', seq: 1, kind: OpKind.createTask, target: '', assigns: 'local_a'),
          op(id: 'p_a', seq: 2, kind: OpKind.updateTask, target: 'local_a', deps: <String>['local_a']),
          op(id: 'c_b', seq: 3, kind: OpKind.createTask, target: '', assigns: 'local_b', deps: <String>['local_a'], body: <String, dynamic>{'parentTaskId': 'local_a'}),
          op(id: 'k_b', seq: 4, kind: OpKind.completeTask, target: 'local_b', deps: <String>['local_b']),
          op(id: 'other', seq: 5, kind: OpKind.updateTask, target: 'srv9'),
        ];

    test('a dead create poisons its dependents transitively', () {
      final Set<String> doomed = cascadeFrom(chain(), 'local_a');
      expect(doomed, containsAll(<String>['p_a', 'c_b', 'k_b']));
    });

    test('the dead create itself and unrelated ops are not in the set', () {
      final Set<String> doomed = cascadeFrom(chain(), 'local_a');
      expect(doomed.contains('c_a'), isFalse);
      expect(doomed.contains('other'), isFalse);
    });

    test('what is left without a row is what was not done to it, or under it', () {
      final List<QueuedOp> ops = <QueuedOp>[
        ...chain(),
        op(id: 's_a', seq: 6, kind: OpKind.createSession, target: '', assigns: 'local_s', deps: <String>['local_a'], body: <String, dynamic>{'taskId': 'local_a', 'type': 'pomodoro'}),
        op(id: 's_b', seq: 7, kind: OpKind.createSession, target: '', assigns: 'local_t', deps: <String>['local_b'], body: <String, dynamic>{'taskId': 'local_b', 'type': 'pomodoro'}),
        op(id: 'e_s', seq: 8, kind: OpKind.completeSession, target: 'local_s', deps: <String>['local_s']),
      ];
      final List<QueuedOp> left = withoutRow(ops, 'local_a');
      expect(left.map((QueuedOp o) => o.id), <String>['other', 's_a', 's_b', 'e_s']);
      // The time was spent, whatever became of the task.
      for (final QueuedOp session in left.sublist(1, 3)) {
        expect(session.body, <String, dynamic>{'type': 'pomodoro'});
        expect(session.deps, isEmpty);
      }
      expect(left.last.deps, <String>['local_s']);
    });

    test('a task that was moved into a list that is deleted goes to the Inbox', () {
      final QueuedOp move = op(target: 'srv9', deps: <String>['local_l'], body: <String, dynamic>{'title': 'Buy milk', 'listId': 'local_l'});
      final QueuedOp left = withoutRow(<QueuedOp>[move], 'local_l').single;
      expect(left.body, <String, dynamic>{'title': 'Buy milk', 'listId': null});
      expect(left.deps, isEmpty);
    });

    test('a create that was refused goes again with the edits in it, as new', () {
      final QueuedOp refused = op(id: 'c', seq: 1, kind: OpKind.createTask, target: '', assigns: 'local_a', key: 'k1', body: <String, dynamic>{'title': 'Buy milk', 'listId': 'gone', 'dueDate': '2026-12-28'});
      final QueuedOp again = createAgain(refused, <QueuedOp>[
        op(id: 'e1', seq: 2, target: 'local_a', body: <String, dynamic>{'title': 'Buy oat milk'}),
        op(id: 'e2', seq: 3, target: 'local_a', body: <String, dynamic>{'listId': 'local_l', 'dueDate': '', 'goalId': null}),
      ]);
      expect(again.assigns, 'local_a');
      expect(again.body, <String, dynamic>{'title': 'Buy oat milk', 'listId': 'local_l'});
      expect(again.deps, <String>['local_l']);
      expect(again.summary, contains('Buy oat milk'));
      expect(again.key, isNot(anyOf('k1', isNull)));
    });

    test('leaves out what goes only with the kind of habit or goal that it was', () {
      Map<String, dynamic>? sent(Map<String, dynamic> refused, Map<String, dynamic> form) => createAgain(
            op(id: 'c1', kind: OpKind.createHabit, assigns: 'local_a', body: refused),
            <QueuedOp>[op(id: 'e1', seq: 2, target: 'local_a', body: form)],
          ).body;
      const Map<String, dynamic> steps = <String, dynamic>{'goalType': 'amount', 'targetAmount': 10000, 'unit': 'steps'};
      const Map<String, dynamic> run = <String, dynamic>{
        'progressType': 'numeric', 'targetValue': 5e9, 'currentValue': 4e9, 'unit': 'km', //
      };

      expect(sent(steps, <String, dynamic>{'goalType': 'achieve'}), <String, dynamic>{'goalType': 'achieve'});
      expect(sent(run, <String, dynamic>{'progressType': 'tasks'}), <String, dynamic>{'progressType': 'tasks'});
      expect(sent(steps, <String, dynamic>{'targetAmount': 900}), <String, dynamic>{...steps, 'targetAmount': 900});
      expect(sent(run, <String, dynamic>{'targetValue': 42}), <String, dynamic>{...run, 'targetValue': 42});
    });
  });

  group('the order of the line', () {
    List<String> order(List<QueuedOp> ops) => inOrder(ops).map((QueuedOp o) => o.id).toList();

    test('is the one in which things were done', () {
      expect(order(<QueuedOp>[op(id: 'b', seq: 2), op(id: 'c', seq: 3, target: 'srv2'), op(id: 'a', seq: 1)]),
          <String>['a', 'b', 'c']);
    });

    test('but nothing goes before what it needs', () {
      // A task that was refused with its step, and has now been put in a newer list.
      expect(
        order(<QueuedOp>[
          op(id: 'step', seq: 2, kind: OpKind.createTask, target: '', assigns: 'local_s', deps: <String>['local_t']),
          op(id: 'task', seq: 1, kind: OpKind.createTask, target: '', assigns: 'local_t', deps: <String>['local_l']),
          op(id: 'list', seq: 4, kind: OpKind.createList, target: '', assigns: 'local_l'),
          op(id: 'other', seq: 3, target: 'srv9'),
        ]),
        <String>['other', 'list', 'task', 'step'],
      );
    });

    test('nor before what was done to the same row earlier', () {
      // Into a goal that has to wait for its own list, and out of it again.
      expect(
        order(<QueuedOp>[
          op(id: 'in', seq: 2, deps: <String>['local_g']),
          op(id: 'out', seq: 3),
          op(id: 'list', seq: 4, kind: OpKind.createList, target: '', assigns: 'local_l'),
          op(id: 'goal', seq: 1, kind: OpKind.createGoal, target: '', assigns: 'local_g', deps: <String>['local_l']),
        ]),
        <String>['list', 'goal', 'in', 'out'],
      );
    });

    test('and nothing gets lost when two of them need each other', () {
      expect(
        order(<QueuedOp>[
          op(id: 'b', seq: 2, target: '', assigns: 'local_b', deps: <String>['local_a']),
          op(id: 'a', seq: 1, target: '', assigns: 'local_a', deps: <String>['local_b']),
        ]),
        <String>['a', 'b'],
      );
    });
  });

  group('serialization', () {
    test('every field round-trips', () {
      final QueuedOp o = QueuedOp(
        id: 'op_x',
        seq: 7,
        kind: OpKind.completeTask,
        target: 'srv1',
        assigns: 'local_z',
        deps: <String>['local_a', 'local_b'],
        body: <String, dynamic>{'a': 1},
        key: 'abcdefabcdefabcdefabcdefabcdefab',
        summary: 'Complete "x"',
        createdAtMs: 123,
        attempts: 2,
        serverAttempts: 1,
        pendingAttempts: 1,
        nextAtMs: 456,
        errorStatus: 400,
        errorMessage: 'nope',
        reason: DeadReason.rejected,
        diedAtMs: 789,
      );
      final QueuedOp? back = QueuedOp.fromJson(o.toJson());
      expect(back, isNotNull);
      expect(back!.id, o.id);
      expect(back.seq, o.seq);
      expect(back.kind, o.kind);
      expect(back.target, o.target);
      expect(back.assigns, o.assigns);
      expect(back.deps, o.deps);
      expect(back.key, o.key);
      expect(back.summary, o.summary);
      expect(back.attempts, o.attempts);
      expect(back.serverAttempts, o.serverAttempts);
      expect(back.pendingAttempts, o.pendingAttempts);
      expect(back.nextAtMs, o.nextAtMs);
      expect(back.errorStatus, o.errorStatus);
      expect(back.errorMessage, o.errorMessage);
      expect(back.reason, DeadReason.rejected);
      expect(back.diedAtMs, o.diedAtMs);
    });

    test('an unknown kind is dropped, not thrown', () {
      // One bad row must not cost the user the rest of the queue.
      //
      // The placeholder is deliberately NOT the next feature someone might
      // build. It used to be 'createHabit', which stopped meaning anything the
      // day the habit queue landed — this test went red and said so, which is
      // the only reason it was noticed.
      expect(
          QueuedOp.fromJson(<String, dynamic>{
            'kind': 'notAKindAnyBuildWillEverHave',
            'id': 'x',
            'seq': 1,
          }),
          isNull);
      expect(QueuedOp.fromJson(<String, dynamic>{'kind': 'createTask'}), isNull);
    });

    test('body key order survives a disk round trip', () {
      // The server hashes JSON.stringify(body). If the key order changed across
      // a restart, the retry would carry a different hash under an already-minted
      // key and 422 forever — a write the user made, permanently unsendable.
      final Map<String, dynamic> body = <String, dynamic>{
        'title': 'z',
        'priority': 'high',
        'dueDate': '2026-08-04',
        'listId': null,
        'goalId': null,
        'tags': <String>['b', 'a'],
        'reminders': <String>[],
        'recurrence': null,
        'description': 'd',
        'parentTaskId': null,
      };
      final QueuedOp o = op(kind: OpKind.createTask, target: '', assigns: 'local_a', body: body);

      final String onDisk = jsonEncode(o.toJson());
      final QueuedOp back =
          QueuedOp.fromJson(jsonDecode(onDisk) as Map<String, dynamic>)!;

      expect(jsonEncode(back.body), jsonEncode(o.body));
    });
  });

  test('copyWith leaves identity alone and updates counters', () {
    final QueuedOp o = op(id: 'op_1', attempts: 1);
    final QueuedOp n = o.copyWith(attempts: 2, nextAtMs: 99);
    expect(n.id, 'op_1');
    expect(n.seq, o.seq);
    expect(n.attempts, 2);
    expect(n.nextAtMs, 99);
    expect(n.serverAttempts, o.serverAttempts);
  });

  test('method matches the route each op actually calls', () {
    expect(op(kind: OpKind.createTask).method, 'POST');
    expect(op(kind: OpKind.completeTask).method, 'POST');
    expect(op(kind: OpKind.updateTask).method, 'PATCH');
    expect(op(kind: OpKind.deleteTask).method, 'DELETE');
  });

  group('the optimistic-concurrency precondition', () {
    test('is stripped, leaving the rest of the body byte-identical', () {
      final Map<String, dynamic> body = <String, dynamic>{
        'title': 'edited on a plane',
        'priority': 'high',
        kPreconditionKey: '2026-08-05T10:00:00.000Z',
        'tags': <String>['work'],
      };
      final Map<String, dynamic>? out = withoutPrecondition(body);

      expect(out!.containsKey(kPreconditionKey), isFalse);
      expect(out['title'], 'edited on a plane');
      expect(out['priority'], 'high');
      expect(out['tags'], <String>['work']);
      // The original is untouched — the caller may still need it.
      expect(body.containsKey(kPreconditionKey), isTrue);
    });

    test('a body without one is returned as-is', () {
      final Map<String, dynamic> body = <String, dynamic>{'title': 'x'};
      expect(identical(withoutPrecondition(body), body), isTrue);
      expect(withoutPrecondition(null), isNull);
    });
  });

  test('summaries name the task so a dead letter is readable', () {
    expect(summaryFor(OpKind.createTask, <String, dynamic>{'title': 'Buy milk'}, ''),
        'New task "Buy milk"');
    expect(summaryFor(OpKind.completeTask, null, 'Water plants'),
        'Complete "Water plants"');
    expect(summaryFor(OpKind.deleteTask, null, ''), 'Delete a task');
  });
}
