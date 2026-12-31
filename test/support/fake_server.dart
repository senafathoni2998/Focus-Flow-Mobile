import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/amounts.dart';
import 'package:focusflow_mobile/core/offline/write_queue_store.dart';
import 'package:focusflow_mobile/core/response_cache.dart';
import 'package:focusflow_mobile/core/token_storage.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/server_pull.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

typedef Row = Map<String, dynamic>;

/// What `GET /sync` calls each collection, and what it calls one row of it.
const Map<String, String> _types = <String, String>{
  'tasks': 'task',
  'lists': 'list',
  'tags': 'tag',
  'habits': 'habit',
  'goals': 'goal',
  'savedFilters': 'savedFilter',
  'focusSessions': 'focusSession',
};

/// The collections that go by another name in an address.
const Map<String, String> _addresses = <String, String>{
  'saved-filters': 'savedFilters',
  'sessions': 'focusSessions',
};

/// A backend small enough to read, on a real socket.
///
/// It keeps rows, and answers the list endpoints and `GET /sync` the way the real
/// one does (syncService.ts in the web repo). Everything on this side of the wire
/// is then the app's own code: client, disk copies and write queue included.
///
/// The access token IS the account id, so two accounts can share one server.
class FakeServer {
  FakeServer._(this._http) : _port = _http.port;

  static Future<FakeServer> start() async {
    final FakeServer server =
        FakeServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    server._http.listen((HttpRequest r) => unawaited(server._serve(r)));
    addTearDown(() {
      for (final Completer<void> gate in server._gates) {
        if (!gate.isCompleted) gate.complete();
      }
      return server._http.close(force: true);
    });
    return server;
  }

  HttpServer _http;
  final int _port;
  String get base => 'http://127.0.0.1:$_port';

  /// Stop listening, so that no connection can be made at all. [reachable] takes a
  /// request and hangs up on it, which leaves the phone not knowing what became of it.
  Future<void> down() async {
    await _http.close(force: true);
    // Until the phone has seen the connections that it kept go.
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }

  Future<void> up() async {
    _http = await HttpServer.bind(InternetAddress.loopbackIPv4, _port);
    _http.listen((HttpRequest r) => unawaited(_serve(r)));
  }

  /// Like the server of now: what a renamed tag or a deleted list takes a task
  /// through counts as a change of that task.
  bool counts = false;

  /// Every request that got through, e.g. `GET /sync?since=…`.
  final List<String> asked = <String>[];

  /// How far ahead of UTC each of them said the phone is, in minutes.
  final Set<String?> offsets = <String?>{};

  /// False: requests go unanswered, as on a train.
  bool reachable = true;

  /// Paths that go unanswered while the rest gets through.
  final Set<String> cut = <String>{};

  /// Accounts whose access token has run out.
  final Set<String> expired = <String>{};

  /// Whether they can get a new one.
  bool refreshes = true;

  /// Something else has its address: the network of a hotel, where nobody has signed in.
  bool elsewhere = false;

  /// One from before tasks could be taken back: it says nothing of `before` or
  /// `trashId`.
  bool old = false;

  /// Passwords, 'secret' until changed, and how often each account has had its
  /// tokens made void. A token is the account id, and after that `id#times`.
  final Map<String, String> passwords = <String, String>{};
  final Map<String, int> epochs = <String, int>{};

  /// Answer a password with "too many tries".
  bool tooMany = false;

  String _token(String account) =>
      epochs[account] == null ? account : '$account#${epochs[account]}';

  /// What each account has set. None of it on an [old] server.
  final Map<String, Row> settings = <String, Row>{};

  /// What `GET /analytics` says of today.
  int focusToday = 0;

  /// What was deleted, by trash id: the task and its steps.
  final Map<String, List<Row>> _trash = <String, List<Row>>{};

  /// Answers by idempotency key, as they are kept for a request that is sent again.
  final Map<String, (int, Object?)> _answered = <String, (int, Object?)>{};

  /// Answer `GET /sync` with this status instead, when set.
  int? syncFailsWith;

  final Map<String, Completer<void>> _held = <String, Completer<void>>{};
  final List<Completer<void>> _gates = <Completer<void>>[];
  final Map<String, Map<String, List<Row>>> _rows = <String, Map<String, List<Row>>>{};
  final Map<String, List<Row>> _tombstones = <String, List<Row>>{};

  // A clock of its own, a second later at every write, so that no two versions
  // are ever the same.
  DateTime _clock = DateTime.utc(2026, 12, 27, 9);
  String _tick() => (_clock = _clock.add(const Duration(seconds: 1))).toIso8601String();
  int _made = 0;

  List<Row> rows(String collection, {String account = 'u1'}) =>
      (_rows[account] ??= <String, List<Row>>{})[collection] ??= <Row>[];

  Row? row(String collection, String id, {String account = 'u1'}) => rows(collection, account: account)
      .where((Row r) => r['id'] == id)
      .firstOrNull;

  /// Write a row, as somebody using the web would.
  void put(String collection, Row row, {String account = 'u1'}) {
    final List<Row> all = rows(collection, account: account);
    final Row next = <String, dynamic>{'updatedAt': _tick(), ...row};
    _tombstones[account]?.removeWhere((Row t) => t['entityId'] == row['id']); // it is there again
    final int i = all.indexWhere((Row r) => r['id'] == row['id']);
    if (i < 0) {
      all.add(next);
    } else {
      all[i] = <String, dynamic>{...all[i], ...next};
    }
  }

  /// Delete one, leaving the mark that `GET /sync` reports.
  void remove(String collection, String id, {String account = 'u1'}) {
    rows(collection, account: account).removeWhere((Row r) => r['id'] == id);
    (_tombstones[account] ??= <Row>[]).add(<String, dynamic>{
      'entityType': _types[collection],
      'entityId': id,
      'deletedAt': _tick(),
    });
  }

  /// Hold back the answer to the next request for [path] until the returned
  /// function is called. The rows are read at once, so the answer is as old as the
  /// question; later requests for the same path overtake it.
  void Function() hold(String path) {
    final Completer<void> gate = _held[path] = Completer<void>();
    _gates.add(gate);
    return gate.complete;
  }

  Future<void> _serve(HttpRequest r) async {
    final String sent = await utf8.decoder.bind(r).join();
    final String path = r.uri.path.replaceFirst('/api/v1', '');
    if (!reachable || cut.contains(path)) return _hangUp(r);
    if (elsewhere) {
      r.response
        ..statusCode = 401
        ..headers.contentType = ContentType.html
        ..write('<html>Welcome to the hotel</html>');
      return r.response.close();
    }

    asked.add(<String>[
      '${r.method} $path',
      if (r.uri.hasQuery) Uri.decodeQueryComponent(r.uri.query),
    ].join('?'));
    offsets.add(r.headers.value('x-utc-offset'));
    final String? key = r.headers.value('idempotency-key');
    final (int, Object?) answer = _answered[key] ??
        _answer(
          (r.headers.value('authorization') ?? '').replaceFirst('Bearer ', ''),
          r.method,
          path,
          r.uri.queryParameters,
          sent.isEmpty ? <String, dynamic>{} : jsonDecode(sent) as Row,
        );
    // As the server does it: a copy, and only of what worked.
    if (key != null && answer.$1 < 300) {
      _answered[key] = (answer.$1, jsonDecode(jsonEncode(answer.$2)));
    }

    await _held.remove(path)?.future;
    if (!reachable || cut.contains(path)) return _hangUp(r);
    r.response
      ..statusCode = answer.$1
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(answer.$2));
    await r.response.close();
  }

  Future<void> _hangUp(HttpRequest r) async =>
      (await r.response.detachSocket(writeHeaders: false)).destroy();

  (int, Object?) _answer(
      String token, String method, String path, Map<String, String> query, Row body) {
    final String account = token.split('#').first;
    final List<String> parts = path.split('/').skip(1).toList();
    final String collection = _addresses[parts.first] ?? parts.first;
    final bool sessions = collection == 'focusSessions';

    if (path == '/auth/login') {
      final String id = body['email'] as String;
      return (200, <String, dynamic>{
        'user': <String, dynamic>{'id': id, 'email': id},
        'accessToken': _token(id),
        'refreshToken': _token(id),
      });
    }
    if (path == '/auth/refresh') {
      final String id = body['refreshToken'] as String;
      if (!refreshes || id != _token(id.split('#').first)) {
        return (401, <String, dynamic>{'error': 'Sign in again'});
      }
      expired.remove(id.split('#').first);
      return (200, <String, dynamic>{'accessToken': id, 'refreshToken': id});
    }
    if (expired.contains(account) || token != _token(account)) {
      return (401, <String, dynamic>{'error': 'Unauthorized'});
    }
    if (path == '/auth/password') {
      if (old) return (404, null);
      if (tooMany) return (429, <String, dynamic>{'error': 'Too many requests'});
      if (body['password'] != (passwords[account] ?? 'secret')) {
        return (401, <String, dynamic>{'error': 'Invalid password'});
      }
      if (body['newPassword'] case final String next) passwords[account] = next;
      epochs[account] = (epochs[account] ?? 0) + 1;
      return (200, <String, dynamic>{
        'user': <String, dynamic>{'id': account, 'email': account},
        'accessToken': _token(account),
        'refreshToken': _token(account),
      });
    }
    if (path == '/auth/me') {
      if (method == 'PATCH') {
        if (old) return (405, null);
        settings[account] = <String, dynamic>{...?settings[account], ...body};
      }
      return (200, <String, dynamic>{
        'user': <String, dynamic>{
          'id': account,
          'email': account,
          if (!old) ...<String, dynamic>{
            'focusMin': 25,
            'shortBreakMin': 5,
            'longBreakMin': 15,
            'focusGoalMin': null,
            ...?settings[account],
          },
        },
      });
    }
    if (path == '/analytics') {
      return (200, <String, dynamic>{
        'tasks': <String, dynamic>{'total': 0, 'byStatus': <String, dynamic>{}},
        'focusMinutesThisWeek': focusToday,
        if (!old) ...<String, dynamic>{
          'focusMinutesToday': focusToday,
          'focusGoalMin': settings[account]?['focusGoalMin'],
        },
      });
    }
    if (path == '/reminders/due') {
      return (200, <String, dynamic>{'reminders': rows('reminders', account: account).toList()});
    }
    if (path == '/reminders/dispatch') {
      rows('reminders', account: account).clear();
      return (200, <String, dynamic>{'success': true});
    }
    if (path == '/chat') {
      final String message = body['message'] as String;
      // "Add a task: Buy milk" is done, as the assistant would.
      final String? title = message.startsWith('Add a task: ') ? message.substring(12) : null;
      if (title != null) put('tasks', <String, dynamic>{'id': 'new${++_made}', 'title': title}, account: account);
      return (200, <String, dynamic>{
        'message': title == null ? 'You asked: $message' : 'Added it.',
        if (title != null) 'functionCall': <String, dynamic>{'name': 'createTask'},
      });
    }
    if (path == '/sync') {
      return syncFailsWith == null
          ? (200, _changesSince(account, query['since']))
          : (syncFailsWith!, <String, dynamic>{'error': 'no'});
    }
    if (parts.first == 'trash') return _restore(account, parts[1]);
    if (!_types.containsKey(collection)) return (404, <String, dynamic>{'error': 'no such page'});
    if (method == 'GET') {
      return (200, <String, dynamic>{
        sessions ? 'sessions' : collection: rows(collection, account: account).toList(),
      });
    }

    // The answer to a write leaves out what the server works out for a list only.
    Row written(String id) => <String, dynamic>{
          sessions ? 'session' : _types[collection]!: <String, dynamic>{...row(collection, id, account: account)!}
            ..removeWhere((String k, _) =>
                const <String>['stats', 'progress', 'taskTotal', 'taskCompleted'].contains(k)),
        };
    if (path == '/tasks/move') {
      if (old) return (404, <String, dynamic>{'error': 'no such page'});
      final List<Row> moves = (body['moves'] as List<dynamic>).cast<Row>();
      for (final Row move in moves) {
        if (row('tasks', move['id'] as String, account: account) == null) {
          return (404, <String, dynamic>{'error': 'Task not found'});
        }
        put('tasks', <String, dynamic>{
          ..._putOff(row('tasks', move['id'] as String, account: account)!, move['to']),
          // As `startFor` does: the start stays as far before the date as it was.
          ..._startAlong(row('tasks', move['id'] as String, account: account)!, move['to']),
          'id': move['id'],
          'dueDate': move['to'],
        }, account: account);
      }
      return (200, <String, dynamic>{
        'tasks': <Row>[for (final Row m in moves) row('tasks', m['id'] as String, account: account)!],
      });
    }
    final Object? list = body['listId'];
    if (collection == 'tasks' && list != null && row('lists', '$list', account: account) == null) {
      return (404, <String, dynamic>{'error': 'List not found'});
    }
    if (collection == 'lists' && '${body['name']}'.length > 100) {
      return (400, <String, dynamic>{'error': 'Name is too long'});
    }
    if (method == 'POST' && parts.length == 1) {
      final String id = 'new${++_made}';
      put(collection, <String, dynamic>{...body, 'id': id}, account: account);
      return (201, written(id));
    }

    final Row? existing = row(collection, parts[1], account: account);
    if (existing == null) return (404, <String, dynamic>{'error': 'Not found'});
    if (method == 'DELETE') {
      String? trashId;
      if (collection == 'tasks') {
        final List<Row> gone = <Row>[existing];
        for (int i = 0; i < gone.length; i++) {
          gone.addAll(rows('tasks', account: account)
              .where((Row t) => t['parentTaskId'] == gone[i]['id']));
        }
        _trash[trashId = 'trash${++_made}'] = <Row>[for (final Row t in gone) <String, dynamic>{...t}];
        for (final Row step in gone.skip(1)) {
          remove('tasks', step['id'] as String, account: account);
        }
      }
      remove(collection, parts[1], account: account);
      // Off the tasks that had it, WITHOUT counting them as changed: a label
      // deleted from a phone (`touchTasks` in tagService.ts), and up to v0.2.0 a
      // list or a goal too.
      for (final Row task in rows('tasks', account: account)) {
        if (counts && (task['listId'] == parts[1] || task['goalId'] == parts[1])) {
          task['updatedAt'] = _tick();
        }
        (task['tags'] as List<dynamic>?)?.removeWhere((dynamic t) => (t as Row)['id'] == parts[1]);
        if (task['listId'] == parts[1]) task['listId'] = null;
        if (task['goalId'] == parts[1]) task['goalId'] = null;
      }
      return (200, <String, dynamic>{'success': true, if (!old && trashId != null) 'trashId': trashId});
    }
    if (collection == 'tasks' && parts.last == 'undo') {
      final Row before = body;
      if (existing['dueDate'] != (before['rolledTo'] as Row)['dueDate']) {
        return (409, <String, dynamic>{'error': 'This task was changed in the meantime.'});
      }
      put('tasks', <String, dynamic>{
        'id': parts[1],
        for (final String what in <String>['dueDate', 'status', 'reminders'])
          if (before[what] != null) what: before[what],
      }, account: account);
      return (200, written(parts[1]));
    }
    // Shown on another day than it is on: somebody else has finished it since.
    if (collection == 'tasks' && parts.last == 'complete' && existing['recurrence'] != null) {
      if (!old && query['on'] != null && query['on'] != existing['dueDate']) {
        return (409, <String, dynamic>{'error': 'This was finished already. It is on Mon, Jan 4 now.'});
      }
    }
    // A repeating task rolls on to the next day, unless that was the last time.
    if (collection == 'tasks' && parts.last == 'complete' && existing['recurrence'] != null) {
      final Row rule = existing['recurrence'] as Row;
      if (rule['last'] != true) {
        final DateTime due = DateTime.parse(existing['dueDate'] as String);
        final String next =
            DateTime.utc(due.year, due.month, due.day + 1).toIso8601String().substring(0, 10);
        final Row before = <String, dynamic>{
          'dueDate': existing['dueDate'],
          'status': existing['status'],
          'rolledTo': <String, dynamic>{'dueDate': next},
          'reminders': existing['reminders'],
        };
        put('tasks', <String, dynamic>{
          'id': parts[1],
          'dueDate': next,
          if (existing['reminders'] case final List<dynamic> reminders)
            'reminders': <Row>[
              for (final Row r in reminders.cast<Row>())
                <String, dynamic>{
                  ...r,
                  'triggerAt': DateTime.parse('${r['triggerAt']}').add(const Duration(days: 1)).toIso8601String(),
                },
            ],
        }, account: account);
        return (200, <String, dynamic>{'recurred': true, if (!old) 'before': before, ...written(parts[1])});
      }
      put('tasks', <String, dynamic>{'id': parts[1], 'status': 'completed'}, account: account);
      return (200, <String, dynamic>{'recurred': false, ...written(parts[1])});
    }
    // POST /habits/:id/checkin, the one write that is answered with the figures.
    if (parts.last == 'checkin') {
      final Row stats = existing['stats'] as Row;
      num after(num soFar) => afterStep(
          body['amount'] as num? ?? soFar, body['amount'] == null ? body['delta'] as num : 0);
      // A server that sends `recent` adds up the day that was named, and says what
      // that does to "today" only if it was today.
      if (existing['recent'] case final Map<String, dynamic> recent) {
        final String date = body['date'] as String;
        final num amount = after(recent[date] as num? ?? 0);
        final Row next = <String, dynamic>{...recent, date: amount};
        if (amount <= 0) next.remove(date);
        final Row habit = existing
          ..['recent'] = next
          ..['stats'] = <String, dynamic>{
            ...stats,
            if (date == stats['day']) 'todayAmount': amount,
            if (date == stats['day']) 'todayDone': amount >= 1,
            'currentStreak': (stats['currentStreak'] as int) + 1,
          };
        return (200, <String, dynamic>{'habit': habit});
      }
      final Row habit = existing
        ..['stats'] = <String, dynamic>{
          ...stats,
          'day': body['date'],
          'todayDone': true,
          'todayAmount': after(0),
          'currentStreak': (stats['currentStreak'] as int) + 1,
        };
      return (200, <String, dynamic>{'habit': habit});
    }
    // POST /habits/:id/archive, /goals/:id/status and /tasks/:id/complete.
    if (parts.length > 2) {
      final bool ticked = parts[2] == 'complete';
      put(
        collection,
        <String, dynamic>{...body, 'id': parts[1], if (ticked) 'status': 'completed'},
        account: account,
      );
      return (200, ticked ? written(parts[1]) : <String, dynamic>{'success': true});
    }
    if (collection == 'tags' &&
        rows('tags', account: account).any((Row t) => t['id'] != parts[1] && t['name'] == body['name'])) {
      return (409, <String, dynamic>{'error': 'You already have a tag with that name'});
    }
    // PATCH /tasks/:id
    final Object? expected = body['expectedUpdatedAt'];
    if (expected != null && (existing['updatedAt'] as String).compareTo(expected as String) > 0) {
      return (409, <String, dynamic>{'error': 'This task was changed somewhere else'});
    }
    put(collection, <String, dynamic>{
      if (collection == 'tasks' && body['dueDate'] != null) ..._putOff(existing, body['dueDate']),
      ...body,
      'id': parts[1],
    }, account: account);
    // No task starts after it is due (`startBy` in dateInput.ts).
    if (collection == 'tasks') {
      final Row task = row('tasks', parts[1], account: account)!;
      final Object? start = task['startDate'];
      final Object? due = task['dueDate'];
      if (start is String && due is String && due.isNotEmpty && start.compareTo(due) > 0) {
        task['startDate'] = due;
      }
    }
    // A task names its tags as they are now, without counting as changed for it.
    if (collection == 'tags') {
      for (final Row task in rows('tasks', account: account)) {
        if (counts &&
            body['name'] != null &&
            ((task['tags'] as List<dynamic>?) ?? const <dynamic>[])
                .any((dynamic t) => (t as Row)['id'] == parts[1])) {
          task['updatedAt'] = _tick();
        }
        task['tags'] = <Row>[
          for (final Row t in ((task['tags'] as List<dynamic>?) ?? const <dynamic>[]).cast<Row>())
            t['id'] == parts[1] ? <String, dynamic>{...t, ...body} : t,
        ];
      }
    }
    return (200, written(parts[1]));
  }

  /// Put off when it goes to a later day, and not put off when that is taken back.
  Row _putOff(Row task, Object? to) {
    final Object? from = task['dueDate'];
    final int? times = task['postponed'] as int?;
    if (times == null || from is! String || to is! String || to.isEmpty) return <String, dynamic>{};
    final int by = to.compareTo(from);
    if (by == 0) return <String, dynamic>{};
    return <String, dynamic>{'postponed': by > 0 ? times + 1 : (times > 0 ? times - 1 : 0)};
  }

  Row _startAlong(Row task, Object? to) {
    final Object? start = task['startDate'];
    final Object? due = task['dueDate'];
    if (start is! String || due is! String || to is! String) return <String, dynamic>{};
    DateTime day(String s) => DateTime.parse('${s.substring(0, 10)}T00:00:00Z');
    return <String, dynamic>{
      'startDate': day(start).add(day(to).difference(day(due))).toIso8601String().substring(0, 10),
    };
  }

  (int, Object?) _restore(String account, String trashId) {
    final List<Row>? gone = _trash.remove(trashId);
    if (gone == null) return (404, <String, dynamic>{'error': "This can't be undone any more."});
    for (final Row task in gone) {
      put('tasks', <String, dynamic>{...task, 'updatedAt': _tick()}, account: account);
    }
    return (200, <String, dynamic>{'success': true, 'taskId': gone.first['id']});
  }

  Row _changesSince(String account, String? since) {
    bool isNew(Row r, String field) =>
        since == null || (r[field] as String).compareTo(since) >= 0;
    return <String, dynamic>{
      'serverTime': _tick(),
      'full': since == null,
      'changed': <String, dynamic>{
        for (final String c in _types.keys)
          c: rows(c, account: account).where((Row r) => isNew(r, 'updatedAt')).toList(),
      },
      'deleted': since == null
          ? <Row>[]
          : (_tombstones[account] ?? <Row>[]).where((Row r) => isNew(r, 'deletedAt')).toList(),
    };
  }
}

class _Keystore implements TokenStorage {
  _Keystore(this._base, String account, {required bool signedIn})
      : _access = signedIn ? account : null,
        _user = account;

  String _base;
  String? _access;
  String? _user;

  /// What clearing the tokens waits for, when set.
  Completer<void>? slow;

  @override
  Future<String?> getBaseUrl() async => _base;
  @override
  Future<void> setBaseUrl(String url) async => _base = url;
  @override
  Future<String?> getAccessToken() async => _access;
  @override
  Future<String?> getRefreshToken() async => _access;
  @override
  Future<String?> getUserId() async => _user;
  @override
  Future<void> setUserId(String id) async => _user = id;
  @override
  Future<void> saveTokens({required String access, required String refresh}) async =>
      _access = access;
  @override
  Future<void> clearTokens() async {
    await slow?.future;
    _access = null;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// The copies of what the server has said.
class _Copies extends ResponseCache {
  _Copies({super.directory});

  Completer<void>? slow;

  @override
  Future<Object?> readAgain(String key) async {
    final Completer<void>? wait = slow;
    slow = null;
    final Object? copy = await super.readAgain(key);
    await wait?.future;
    return copy;
  }
}

/// The file of the queue, and all that was written to it.
class _QueueFile extends WriteQueueStore {
  _QueueFile({super.directory});

  final List<QueueDoc> written = <QueueDoc>[];

  @override
  Future<void> save(QueueDoc doc) {
    written.add(doc);
    return super.save(doc);
  }
}

/// The app without its screens.
class App {
  App._(this._container, this._copies, this._queue, this._keystore);

  /// Signed in as [account], talking to [server], keeping its files in [disk].
  /// Opening it again on the same folder is a restart. Not [signedIn]: that was the
  /// last one to be, and the session has expired.
  static Future<App> open(
    FakeServer server,
    Directory disk, {
    String account = 'u1',
    bool signedIn = true,
    DateTime Function() clock = DateTime.now,
    ProviderListenable<void>? watching,
  }) async {
    // Apart, as on a phone. In one folder, signing out deleted the queue together
    // with the copies, and nothing it had left behind there would have shown.
    Directory folder(String name) => Directory('${disk.path}/$name')..createSync();
    final _Copies copies = _Copies(directory: folder('response_cache'));
    final _QueueFile queue = _QueueFile(directory: folder('write_queue'));
    final _Keystore keystore = _Keystore(server.base, account, signedIn: signedIn);
    final ProviderContainer container = ProviderContainer(overrides: <Override>[
      tokenStorageProvider.overrideWithValue(keystore),
      responseCacheProvider.overrideWithValue(copies),
      writeQueueStoreProvider.overrideWithValue(queue),
      clockProvider.overrideWithValue(clock),
    ]);
    final App app = App._(container, copies, queue, keystore);
    addTearDown(app.close);
    if (watching != null) app.watch(watching); // from before it knows who is signed in
    await until(
        () => app.read(authControllerProvider).status ==
            (signedIn ? AuthStatus.authenticated : AuthStatus.unauthenticated),
        'the app to know who is signed in');
    return app;
  }

  final ProviderContainer _container;
  final _Copies _copies;
  final _QueueFile _queue;
  final _Keystore _keystore;
  bool _open = true;

  /// Have it take until the returned function is called to read, the next time, what the
  /// check in the background has heard.
  void Function() holdNews() => (_copies.slow = Completer<void>()).complete;

  /// Have the keystore take until [done] to forget who is signed in.
  void slowToSignOut(Completer<void> done) => _keystore.slow = done;

  /// Every state of the queue that went to disk, in order.
  List<QueueDoc> get written => _queue.written;

  T read<T>(ProviderListenable<T> provider) => _container.read(provider);

  void invalidate(ProviderOrFamily provider) => _container.invalidate(provider);

  /// Keep [provider] at work, as a widget that watches it would.
  void watch<T>(ProviderListenable<T> provider) => _container.listen<T>(provider, (_, __) {});

  Future<void> close() async {
    if (!_open) return;
    _open = false;
    // Joins a pull that is still running, which reads providers to the end.
    await read(serverPullProvider).pull();
    _container.dispose();
    _copies.setScope(null); // an answer still on its way is not stored any more
    await _copies.idle;
    await _queue.idle;
  }
}

/// A folder for the app's files.
Future<Directory> emptyDisk() async {
  final Directory disk = await Directory.systemTemp.createTemp('focusflow_');
  addTearDown(() => disk.delete(recursive: true));
  return disk;
}

/// Wait for something that real sockets and real files will get round to.
Future<void> until(bool Function() done, String what) async {
  final Stopwatch waited = Stopwatch()..start();
  while (!done()) {
    if (waited.elapsed > const Duration(seconds: 5)) fail('gave up waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
