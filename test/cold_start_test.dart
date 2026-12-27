import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/app.dart';
import 'package:focusflow_mobile/core/api_client.dart';
import 'package:focusflow_mobile/core/config.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/core/offline/write_queue_store.dart';
import 'package:focusflow_mobile/core/token_storage.dart';
import 'package:focusflow_mobile/features/auth/login_screen.dart';
import 'package:focusflow_mobile/features/shell/home_shell.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

/// Which server the first requests of a launch go to.
///
/// The address is the user's own and is read from the keystore, so for the first
/// moments of every launch the app knows only the built-in one. A request sent
/// in that gap carries the bearer token to a machine that is not theirs — over
/// plain http — and the task list it was meant to load never arrives.

const String _saved = 'https://tasks.example.net';

/// A keystore that answers late, as the real one does.
class _LateKeystore implements TokenStorage {
  _LateKeystore({this.token});

  final String? token;
  final Completer<void> ready = Completer<void>();

  @override
  Future<String?> getBaseUrl() async {
    await ready.future;
    return _saved;
  }

  @override
  Future<String?> getAccessToken() async => token;

  @override
  Future<String?> getUserId() async => token == null ? null : 'u1';

  @override
  Future<void> setUserId(String id) async {}

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// What the last run left unsent. In memory: real file access never completes
/// inside testWidgets.
class _LeftoverQueue extends WriteQueueStore {
  _LeftoverQueue(this._doc);

  QueueDoc _doc;

  @override
  Future<QueueDoc> load() async => _doc;

  @override
  Future<void> save(QueueDoc doc) async => _doc = doc;
}

Map<String, dynamic> _task(String id, String title) =>
    <String, dynamic>{'id': id, 'title': title, 'status': 'todo'};

/// A server with three tasks. Notes where each request was sent, and takes
/// longer over the whole list than over a single row, as a real one does.
class _RecordingClient extends ApiClient {
  _RecordingClient({required super.storage, required super.apiBase, required this.sent})
      : _apiBase = apiBase;

  final String _apiBase;
  final List<String> sent;

  @override
  Future<dynamic> getJson(String path, {Map<String, dynamic>? query}) async {
    sent.add('$_apiBase$path');
    await Future<void>.delayed(Duration(milliseconds: path == '/tasks' ? 300 : 50));
    return <String, dynamic>{
      'user': <String, dynamic>{'id': 'u1', 'email': 'a@b.c'},
      'tasks': <dynamic>[
        _task('t1', 'Buy milk'),
        _task('t2', 'Bank'), // read before the change below arrived
        _task('t3', 'Water the plants'),
      ],
      // GET /sync, asked for what changed since the last time.
      'full': false,
      'serverTime': '2026-12-27T09:00:00.000Z',
      'changed': <String, dynamic>{
        'tasks': <dynamic>[_task('t2', 'Call the bank')],
      },
    };
  }

  @override
  Future<({int? status, dynamic data})> sendQueued({
    required String method,
    required String path,
    Map<String, dynamic>? body,
    String? idempotencyKey,
  }) async {
    sent.add('$_apiBase$path');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return (
      status: 200,
      data: <String, dynamic>{'task': _task('t2', 'Call the bank')},
    );
  }
}

void main() {
  late List<String> sent;

  Future<void> launch(
    WidgetTester tester,
    _LateKeystore keystore, {
    QueueDoc unsent = const QueueDoc(),
  }) async {
    sent = <String>[];
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        tokenStorageProvider.overrideWithValue(keystore),
        writeQueueStoreProvider.overrideWithValue(_LeftoverQueue(unsent)),
        apiClientProvider.overrideWith((Ref ref) => _RecordingClient(
              storage: keystore,
              apiBase: AppConfig(baseUrl: ref.watch(apiBaseProvider)).apiBase,
              sent: sent,
            )),
      ],
      child: const MaterialApp(home: AuthGate()),
    ));
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('sends nothing before it knows whose server to ask', (WidgetTester tester) async {
    await launch(tester, _LateKeystore(token: 'bearer'));

    expect(find.byType(CircularProgressIndicator), findsOneWidget); // still the splash
    expect(sent, isEmpty);
  });

  testWidgets('loads the tasks from the saved server, and only from there',
      (WidgetTester tester) async {
    final _LateKeystore keystore = _LateKeystore(token: 'bearer');
    await launch(tester, keystore);
    keystore.ready.complete();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(HomeShell), findsOneWidget);
    expect(sent, contains('$_saved/api/v1/tasks'));
    expect(sent.where((String url) => !url.startsWith(_saved)), isEmpty);
  });

  testWidgets('shows every task when a change from the last run is still unsent',
      (WidgetTester tester) async {
    final _LateKeystore keystore = _LateKeystore(token: 'bearer');
    await launch(
      tester,
      keystore,
      unsent: QueueDoc(
        seq: 1,
        ops: <QueuedOp>[
          QueuedOp(
            id: 'op1',
            seq: 1,
            kind: OpKind.updateTask,
            target: 't2',
            body: const <String, dynamic>{'title': 'Call the bank'},
            summary: 'Call the bank',
            createdAtMs: DateTime.now().millisecondsSinceEpoch,
          ),
        ],
        syncCursor: '2026-12-26T09:00:00.000Z',
      ),
    );
    keystore.ready.complete();
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(sent, contains('$_saved/api/v1/tasks/t2')); // the change went out
    expect(sent.where((String url) => url.endsWith('/tasks')), hasLength(1));
    expect(find.text('Call the bank'), findsOneWidget);
    expect(find.text('Buy milk'), findsOneWidget);
    expect(find.text('Water the plants'), findsOneWidget);
  });

  testWidgets('asks for no tasks while nobody is signed in', (WidgetTester tester) async {
    final _LateKeystore keystore = _LateKeystore();
    await launch(tester, keystore);
    keystore.ready.complete();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(sent, isEmpty);
  });
}
