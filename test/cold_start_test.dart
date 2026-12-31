import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/app.dart';
import 'package:focusflow_mobile/core/api_client.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/core/config.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/core/offline/write_queue_store.dart';
import 'package:focusflow_mobile/core/token_storage.dart';
import 'package:focusflow_mobile/features/auth/login_screen.dart';
import 'package:focusflow_mobile/features/focus/focus_screen.dart';
import 'package:focusflow_mobile/features/shell/home_shell.dart';
import 'package:focusflow_mobile/features/tasks/tasks_screen.dart';
import 'package:focusflow_mobile/models/focus_session.dart';
import 'package:focusflow_mobile/models/kept_focus.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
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

  /// True: it cannot say who is signed in just now.
  bool locked = false;

  @override
  Future<String?> getBaseUrl() async {
    await ready.future;
    return _saved;
  }

  @override
  Future<String?> getAccessToken() async => token;

  @override
  Future<String?> getUserId() async => token == null || locked ? null : 'u1';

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
  _RecordingClient(
      {required super.storage, required super.apiBase, required this.sent, required this.taking})
      : _apiBase = apiBase;

  final String _apiBase;
  final List<String> sent;

  /// How long it takes over a change. Null: there is no signal.
  final Duration? Function() taking;

  @override
  Future<dynamic> getJson(
    String path, {
    Map<String, dynamic>? query,
    bool keepCopy = true,
    void Function()? onAnswer,
  }) async {
    sent.add('$_apiBase$path');
    await Future<void>.delayed(Duration(milliseconds: path == '/tasks' ? 300 : 50));
    return <String, dynamic>{
      'user': <String, dynamic>{'id': 'u1', 'email': 'a@b.c'},
      'tasks': <dynamic>[
        _task('t1', 'Buy milk'),
        _task('t2', 'Bank'), // read before the change below arrived
        <String, dynamic>{..._task('t3', 'Water the plants'), 'dueDate': '2026-12-28'},
      ],
      'goals': <dynamic>[
        for (final (String title, String day, String status) in <(String, String, String)>[
          ('Learn to swim', '2026-12-28', 'active'),
          ('Read a book', '2026-12-26', 'active'),
          ('Paint the door', '2026-12-26', 'achieved'),
        ])
          <String, dynamic>{
            'id': title,
            'title': title,
            'targetDate': '${day}T00:00:00.000Z',
            'status': status,
            'progress': <String, dynamic>{'percent': 0, 'isAchieved': status == 'achieved'},
          },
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
    final Duration? time = taking();
    if (time == null) throw ApiException('No signal', neverConnected: true);
    await Future<void>.delayed(time);
    return (
      status: 200,
      data: <String, dynamic>{'task': _task('t2', 'Call the bank')},
    );
  }
}

/// A text on the Tasks tab, which lists everything, whatever tab is in front.
Finder inTasks(String text) => find.descendant(
      of: find.byType(TasksScreen, skipOffstage: false),
      matching: find.text(text, skipOffstage: false),
      skipOffstage: false,
    );

/// Open one of the pages under More.
Future<void> openMore(WidgetTester tester, String page) async {
  await tester.tap(find.text('More').last);
  await tester.pump(const Duration(seconds: 1));
  await tester.tap(find.text(page).last);
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  late List<String> sent;

  Future<void> launch(
    WidgetTester tester,
    _LateKeystore keystore, {
    QueueDoc unsent = const QueueDoc(),
    DateTime Function() clock = DateTime.now,
    Duration? Function()? taking,
  }) async {
    sent = <String>[];
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        tokenStorageProvider.overrideWithValue(keystore),
        writeQueueStoreProvider.overrideWithValue(_LeftoverQueue(unsent)),
        clockProvider.overrideWithValue(clock),
        apiClientProvider.overrideWith((Ref ref) => _RecordingClient(
              storage: keystore,
              apiBase: AppConfig(baseUrl: ref.watch(apiBaseProvider)).apiBase,
              sent: sent,
              taking: taking ?? () => const Duration(milliseconds: 50),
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
    expect(inTasks('Call the bank'), findsOneWidget);
    expect(inTasks('Buy milk'), findsOneWidget);
    expect(inTasks('Water the plants'), findsOneWidget);
  });

  testWidgets('leaves room for the status bar, also with the line about being offline',
      (WidgetTester tester) async {
    tester.view.padding = const FakeViewPadding(top: 90);
    addTearDown(tester.view.reset);
    final double room = 90 / tester.view.devicePixelRatio;
    final _LateKeystore keystore = _LateKeystore(token: 'bearer');
    await launch(tester, keystore);
    keystore.ready.complete();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.getSize(find.byType(AppBar).first).height, kToolbarHeight + room);

    keystore.locked = true; // keeps the change below on the phone
    unawaited(ProviderScope.containerOf(tester.element(find.byType(HomeShell)))
        .read(tasksControllerProvider.notifier)
        .update('t2', <String, dynamic>{'title': 'Call the bank'}));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));

    expect(find.text('Offline — 1 change waiting'), findsOneWidget);
    expect(tester.getSize(find.byType(AppBar).first).height, kToolbarHeight + room);
  });

  group('the line about unsent changes', () {
    final Finder line = find.textContaining(RegExp('Sending|waiting'));
    late Duration? taking;

    Future<void> openWith(WidgetTester tester, Duration? time) async {
      taking = time;
      final _LateKeystore keystore = _LateKeystore(token: 'bearer');
      await launch(tester, keystore, taking: () => taking);
      keystore.ready.complete();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }

    void change(WidgetTester tester, String title) =>
        unawaited(ProviderScope.containerOf(tester.element(find.byType(HomeShell)))
            .read(tasksControllerProvider.notifier)
            .update('t2', <String, dynamic>{'title': title}));

    testWidgets('does not come for changes that are through in a moment',
        (WidgetTester tester) async {
      await openWith(tester, const Duration(milliseconds: 300));
      for (int i = 0; i < 12; i++) {
        change(tester, 'Bank $i');
      }
      for (int i = 0; i < 80; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        expect(line, findsNothing, reason: 'after ${(i + 1) * 50} ms');
      }
      expect(sent.where((String url) => url.endsWith('/tasks/t2')), hasLength(12));
    });

    testWidgets('comes for one that takes long, and goes with it', (WidgetTester tester) async {
      await openWith(tester, const Duration(seconds: 4));
      change(tester, 'Call the bank');
      await tester.pump(const Duration(milliseconds: 20)); // a frame, as on a phone
      await tester.pump(const Duration(milliseconds: 1900));
      expect(line, findsNothing);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Sending 1 change…'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(line, findsNothing);
    });

    testWidgets('comes at once when there is no signal, and moves nothing that can be tapped',
        (WidgetTester tester) async {
      await openWith(tester, null);
      List<Offset> places() => <Offset>[
            tester.getTopLeft(find.byType(AppBar).first),
            tester.getCenter(find.text('Water the plants')),
            tester.getCenter(find.text('Habits').last),
          ];
      final List<Offset> before = places();
      change(tester, 'Call the bank');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Offline — 1 change waiting'), findsOneWidget);
      expect(places(), before);
    });
  });

  testWidgets('finishes a focus session from the last run, whatever screen is open',
      (WidgetTester tester) async {
    final DateTime start = DateTime.now().subtract(const Duration(hours: 1));
    final _LateKeystore keystore = _LateKeystore(token: 'bearer');
    await launch(
      tester,
      keystore,
      unsent: QueueDoc(
        focus: KeptFocus(
          session: FocusSession(
              id: 's1', type: 'pomodoro', duration: 25 * 60, status: 'running', startTime: start),
          endsAt: start.add(const Duration(minutes: 25)),
        ),
      ),
    );
    keystore.ready.complete();
    for (int i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 1));
    }

    expect(find.byType(FocusScreen), findsNothing);
    expect(sent.where((String s) => s.endsWith('/sessions/s1/complete')), hasLength(1));
  });

  testWidgets('the add buttons say what they add', (WidgetTester tester) async {
    final _LateKeystore keystore = _LateKeystore(token: 'bearer');
    await launch(tester, keystore);
    keystore.ready.complete();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(find.byTooltip('New task'), findsOneWidget);
    await tester.tap(find.text('Habits'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byTooltip('New habit'), findsOneWidget);
    await openMore(tester, 'Goals');
    expect(find.byTooltip('New goal'), findsOneWidget);
  });

  group('back in front', () {
    late _LateKeystore keystore;

    Future<void> open(WidgetTester tester, {DateTime Function() clock = DateTime.now}) async {
      keystore = _LateKeystore(token: 'bearer');
      await launch(tester, keystore, clock: clock);
      keystore.ready.complete();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      sent.clear();
    }

    Future<void> go(WidgetTester tester, List<AppLifecycleState> through) async {
      for (final AppLifecycleState state in <AppLifecycleState>[...through, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump(const Duration(seconds: 1));
    }

    const List<AppLifecycleState> away = <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
    ];

    testWidgets('it asks what changed, and shows it', (WidgetTester tester) async {
      await open(tester);
      expect(inTasks('Bank'), findsOneWidget);
      await go(tester, away);

      expect(sent, contains('$_saved/api/v1/sync'));
      expect(sent, isNot(contains('$_saved/api/v1/tasks')));
      expect(inTasks('Call the bank'), findsOneWidget);
    });

    testWidgets('it sends what could not be sent before', (WidgetTester tester) async {
      await open(tester);
      keystore.locked = true;
      unawaited(ProviderScope.containerOf(tester.element(find.byType(HomeShell)))
          .read(tasksControllerProvider.notifier)
          .update('t2', <String, dynamic>{'title': 'Call the bank'}));
      await tester.pump(const Duration(seconds: 1));
      expect(sent, isEmpty);
      keystore.locked = false;
      await go(tester, <AppLifecycleState>[AppLifecycleState.inactive]);

      expect(sent, contains('$_saved/api/v1/tasks/t2'));
    });

    testWidgets('it does not when only a dialog passed over it', (WidgetTester tester) async {
      await open(tester);
      await go(tester, <AppLifecycleState>[AppLifecycleState.inactive]);

      expect(sent, isEmpty);
    });

    for (final (String tab, String path) in <(String, String)>[
      ('Habits', '/habits'),
      ('Today', '/analytics'),
      ('Today', '/habits'),
      ('Upcoming', '/analytics'),
      ('Goals', '/goals'),
      ('Overview', '/analytics'),
      ('Settings', '/auth/me'),
    ]) {
      testWidgets('$tab loads $path again: the server works that out', (WidgetTester tester) async {
        await open(tester);
        if (<String>['Goals', 'Overview', 'Settings'].contains(tab)) {
          await openMore(tester, tab);
        } else {
          await tester.tap(find.text(tab).last);
          await tester.pump(const Duration(seconds: 1));
        }
        sent.clear();
        await go(tester, away);

        expect(sent, containsAll(<String>['$_saved/api/v1/sync', '$_saved/api/v1$path']));
      });
    }

    group('on another day', () {
      late DateTime Function() clock;
      late Duration asleep;
      late List<int> dueOnHomeScreen;

      /// With the goals in front. Timers stand still while the phone is [asleep].
      Future<void> openAt(WidgetTester tester, DateTime start) async {
        asleep = Duration.zero;
        dueOnHomeScreen = <int>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('focusflow/widget'),
          (MethodCall call) async {
            dueOnHomeScreen.add((jsonDecode(call.arguments as String) as Map)['count'] as int);
            return null;
          },
        );
        final DateTime zero = tester.binding.clock.now();
        clock = () => start.add(tester.binding.clock.now().difference(zero)).add(asleep);
        await open(tester, clock: clock);
      }

      Future<void> openGoalsAt(WidgetTester tester, DateTime start) async {
        await openAt(tester, start);
        await openMore(tester, 'Goals');
        expect(find.text('1d left'), findsOneWidget);
        expect(dueOnHomeScreen, <int>[0]);
        sent.clear();
      }

      Color? colorOf(Text text) => text.style!.color;
      ColorScheme colors(WidgetTester tester) =>
          Theme.of(tester.element(find.byType(HomeShell, skipOffstage: false))).colorScheme;

      void expectTheNextDay(WidgetTester tester) {
        expect(colorOf(tester.widget(find.text('Due today'))), colors(tester).onSurfaceVariant);
        expect(dueOnHomeScreen, <int>[0, 1]);
        expect(sent, containsAll(<String>['$_saved/api/v1/sync', '$_saved/api/v1/goals']));
        expect(sent.toSet(), hasLength(sent.length), reason: 'nothing is asked for twice');
      }

      testWidgets('it knows', (WidgetTester tester) async {
        await openGoalsAt(tester, DateTime(2026, 12, 27, 22));
        asleep = const Duration(hours: 9);
        await go(tester, away);
        expectTheNextDay(tester);
      });

      testWidgets('it knows at midnight, if it never left', (WidgetTester tester) async {
        await openGoalsAt(tester, DateTime(2026, 12, 27, 23, 59));
        await tester.pump(DateTime(2026, 12, 28).difference(clock()));
        expect(dueOnHomeScreen, <int>[0, 1]); // before the server has said anything
        await tester.pump(const Duration(seconds: 1));
        expectTheNextDay(tester);
      });

      group('the calendar', () {
        Future<void> openCalendar(WidgetTester tester) async {
          // The size of a phone, so that the day below the month is on the screen.
          tester.view
            ..physicalSize = const Size(400, 900)
            ..devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await openAt(tester, DateTime(2026, 12, 31, 22));
          await tester.tap(find.text('Tasks').last);
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('More options'));
          await tester.pumpAndSettle();
          await tester.tap(find.byIcon(Icons.calendar_month_outlined).last);
          await tester.pumpAndSettle();
        }

        testWidgets('is on the new day', (WidgetTester tester) async {
          await openCalendar(tester);
          expect(find.text('31 December'), findsOneWidget);

          asleep = const Duration(hours: 9);
          await go(tester, away);
          expect(find.text('January 2027'), findsOneWidget);
          expect(find.text('1 January'), findsOneWidget);
        });

        testWidgets('stays on the day that was picked', (WidgetTester tester) async {
          await openCalendar(tester);
          await tester.tap(find.text('28'));
          await tester.pump();

          asleep = const Duration(hours: 9);
          await go(tester, away);
          expect(find.text('28 December'), findsOneWidget);
        });
      });

      testWidgets('a goal past its date stands out, unless it was achieved',
          (WidgetTester tester) async {
        await openGoalsAt(tester, DateTime(2026, 12, 27, 22));
        // There are two of them, and nothing is late about the one that was achieved.
        expect(
          tester.widgetList<Text>(find.text('1d overdue')).map(colorOf),
          <Color>[colors(tester).error],
        );
      });
    });
  });

  testWidgets('going back to the tasks asks for everything in the drawer again',
      (WidgetTester tester) async {
    final _LateKeystore keystore = _LateKeystore(token: 'bearer');
    await launch(tester, keystore);
    keystore.ready.complete();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Habits').last);
    await tester.pump(const Duration(seconds: 1));
    sent.clear();
    await tester.tap(find.text('Tasks').last);
    await tester.pump(const Duration(seconds: 1));

    expect(sent, containsAll(<String>[
      for (final String path in <String>['tasks', 'lists', 'tags', 'saved-filters'])
        '$_saved/api/v1/$path',
    ]));
  });

  for (final (String where, List<String> paths) in <(String, List<String>)>[
    ('Today', <String>['tasks', 'lists', 'tags', 'habits', 'analytics', 'auth/me']),
    ('Upcoming', <String>['tasks', 'lists', 'tags', 'analytics', 'auth/me']),
    ('Habits', <String>['habits']),
    ('Goals', <String>['goals']),
    ('Overview', <String>['analytics', 'auth/me']),
    ('Settings', <String>['auth/me']),
  ]) {
    testWidgets('going to $where asks for what it shows', (WidgetTester tester) async {
      final _LateKeystore keystore = _LateKeystore(token: 'bearer');
      await launch(tester, keystore);
      keystore.ready.complete();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      final bool page = <String>['Goals', 'Overview', 'Settings'].contains(where);
      // From elsewhere, for the one in front is not gone to.
      await tester.tap(find.text(page ? 'More' : 'Tasks').last);
      await tester.pump(const Duration(seconds: 1));
      sent.clear();
      await tester.tap(find.text(where).last);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));

      expect(sent,
          containsAll(<String>[for (final String path in paths) '$_saved/api/v1/$path']));
    });
  }

  testWidgets('asks for no tasks while nobody is signed in', (WidgetTester tester) async {
    final _LateKeystore keystore = _LateKeystore();
    await launch(tester, keystore);
    keystore.ready.complete();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(sent, isEmpty);
  });
}
