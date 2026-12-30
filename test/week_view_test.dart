import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/core/theme.dart';
import 'package:focusflow_mobile/features/settings/day_hours_section.dart';
import 'package:focusflow_mobile/features/tasks/task_card.dart';
import 'package:focusflow_mobile/features/tasks/task_editor_screen.dart';
import 'package:focusflow_mobile/features/upcoming/upcoming_screen.dart';
import 'package:focusflow_mobile/models/dashboard.dart';
import 'package:focusflow_mobile/models/goal.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/models/user.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/dashboard_provider.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

/// The Upcoming page: seven days as time.

class _Tasks extends TasksController {
  _Tasks(super.ref, this.rows);
  final List<Task> rows;
  final List<String> did = <String>[];

  @override
  Future<void> load() async => state = AsyncValue<List<Task>>.data(rows);

  @override
  TaskChange move(String id, DateTime? to) {
    final String day = to == null ? 'nowhere' : to.toIso8601String().substring(0, 10);
    did.add('move $id $day');
    final List<Task> before = state.value!;
    state = AsyncValue<List<Task>>.data(<Task>[
      for (final Task t in before)
        t.id == id ? Task.fromJson(<String, dynamic>{...t.toJson(), 'dueDate': to == null ? null : day}) : t,
    ]);
    return TaskChange(
      Future<Changed>.value((outcome: SubmitOutcome.deferred, recurred: false, canUndo: true)),
      () async {
        did.add('undo $id');
        state = AsyncValue<List<Task>>.data(<Task>[
          for (final Task t in state.value!)
            t.id == id ? before.firstWhere((Task b) => b.id == id) : t,
        ]);
      },
    );
  }
}

class _Lists extends ListsController {
  _Lists(super.ref);
  @override
  Future<void> load() async => state = const AsyncValue<List<TaskList>>.data(<TaskList>[]);
}

class _Tags extends TagsController {
  _Tags(super.ref);
  @override
  Future<void> load() async {}
}

class _Queue implements QueueFlusher {
  @override
  String? account = 'u1';
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Dashboard extends StateNotifier<AsyncValue<DashboardSummary>> implements DashboardController {
  _Dashboard(int focused)
      : super(AsyncValue<DashboardSummary>.data(DashboardSummary.fromJson(
            <String, dynamic>{'day': '2026-12-28', 'focusMinutesToday': focused})));
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth() : super(const AuthState(status: AuthStatus.authenticated));
  final List<Map<String, dynamic>> saved = <Map<String, dynamic>>[];
  @override
  Future<void> saveProfile(Map<String, dynamic> body) async => saved.add(body);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Task task(String id, String title, String? due, [int? minutes = 60, Map<String, dynamic> more = const <String, dynamic>{}]) =>
    Task.fromJson(<String, dynamic>{
      'id': id,
      'title': title,
      'dueDate': due,
      'timeEstimateMin': minutes,
      'priority': 'none',
      ...more,
    });

/// Two hours a day, and Sunday off.
const FocusSettings hours =
    FocusSettings(dayMinutes: <int>[0, 120, 120, 120, 120, 120, 120]);

void main() {
  late ProviderContainer app;
  late _Tasks tasks;
  late _Auth auth;

  /// Monday, December 28, 2026, at eight in the morning: all of today is left.
  Future<void> show(WidgetTester tester, List<Task> rows,
      {int focused = 0, double width = 500, double textScale = 1, Widget? home}) async {
    tester.view
      ..physicalSize = Size(width, 4000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        queueFlusherProvider.overrideWithValue(_Queue()),
        tasksControllerProvider.overrideWith((Ref ref) => _Tasks(ref, rows)),
        listsControllerProvider.overrideWith((Ref ref) => _Lists(ref)),
        tagsControllerProvider.overrideWith((Ref ref) => _Tags(ref)),
        allGoalsProvider.overrideWithValue(const <Goal>[]),
        dashboardControllerProvider.overrideWith((Ref ref) => _Dashboard(focused)),
        authControllerProvider.overrideWith((Ref ref) => auth = _Auth()),
        focusSettingsProvider.overrideWith((Ref ref) => hours),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 28, 8)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? screen) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: screen!,
        ),
        home: home ?? const UpcomingScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    app = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    app.read(authControllerProvider);
    if (home != null) return;
    tasks = app.read(tasksControllerProvider.notifier) as _Tasks;
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  testWidgets('seven days, each with how full it is', (WidgetTester tester) async {
    await show(tester, <Task>[
      task('a', 'Write', '2026-12-28', 90),
      task('b', 'Read', '2026-12-29', 160),
      task('c', 'Iron', '2026-12-30', 120),
      task('d', 'Someday', null, null),
    ]);
    expect(find.widgetWithText(AppBar, 'Upcoming'), findsOneWidget);
    expect(find.text('Dec 28 to Jan 3'), findsOneWidget);
    expect(find.text('Today'), findsNWidgets(2)); // the day, and the card due then
    expect(find.text('Sat'), findsOneWidget);
    expect(find.text('1h 30m of 2h left'), findsOneWidget);
    expect(find.text('40m too much'), findsOneWidget);
    expect(find.text('2h of 2h'), findsOneWidget);
    expect(find.text('2h free'), findsNWidgets(3));
    expect(find.text('Day off'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNWidgets(7));
    expect(find.text('Without a day 1'), findsOneWidget);
    expect(find.text('No time yet'), findsOneWidget);
    expect(find.text('1h 30m'), findsOneWidget);
  });

  testWidgets('what was done today is not left any more', (WidgetTester tester) async {
    await show(tester, <Task>[
      task('a', 'Write', '2026-12-28', 30),
      task('done', 'Done', '2026-12-28', 20,
          <String, dynamic>{'status': 'completed', 'completedAt': '2026-12-28T07:00:00'}),
      // Its time is in the focus minutes already.
      task('timed', 'Timed', '2026-12-28', 45,
          <String, dynamic>{'status': 'completed', 'completedAt': '2026-12-28T07:00:00', 'actualMin': 40}),
      task('old', 'Old', '2026-12-27', 45,
          <String, dynamic>{'status': 'completed', 'completedAt': '2026-12-27T07:00:00'}),
    ], focused: 40);
    // 120 minutes, less 40 of focus and 20 of what was finished without it.
    expect(find.text('30m of 1h left'), findsOneWidget);
  });

  testWidgets('a late task is today, and what repeats shows on the days it comes again',
      (WidgetTester tester) async {
    await show(tester, <Task>[
      task('l', 'Late', '2026-12-20'),
      task('w', 'Water', '2026-12-29', 15,
          <String, dynamic>{'recurrence': <String, dynamic>{'freq': 'daily'}}),
    ]);
    expect(find.widgetWithText(TaskCard, 'Late'), findsOneWidget);
    // Its own card, and a lighter line on each of the five days after that.
    expect(find.widgetWithText(TaskCard, 'Water'), findsOneWidget);
    expect(find.text('Water'), findsNWidgets(6));
    await tap(tester, find.text('Water').last);
    expect(tester.widget<TaskEditorScreen>(find.byType(TaskEditorScreen)).task!.id, 'w');
  });

  testWidgets('a late one with two times to go after this shows on the two days after today',
      (WidgetTester tester) async {
    await show(tester, <Task>[
      task('p', 'Pills', '2026-12-20', 15, <String, dynamic>{
        'recurrence': <String, dynamic>{
          'freq': 'daily', 'anchorDate': '2026-12-18', 'count': 5, 'completedCount': 2,
        },
      }),
    ]);
    expect(find.widgetWithText(TaskCard, 'Pills'), findsOneWidget);
    expect(find.text('Pills'), findsNWidgets(3));
  });

  testWidgets('earlier and later weeks, four ahead', (WidgetTester tester) async {
    await show(tester, <Task>[task('a', 'Far', '2027-01-19')]);
    IconButton button(String tip) =>
        tester.widget<IconButton>(find.widgetWithIcon(IconButton, tip == 'Earlier' ? Icons.chevron_left : Icons.chevron_right));
    expect(button('Earlier').onPressed, isNull);
    for (int i = 0; i < 3; i++) {
      await tap(tester, find.byTooltip('Later week'));
    }
    expect(find.text('Jan 18 to Jan 24'), findsOneWidget);
    expect(find.text('Far'), findsOneWidget);
    expect(button('Later').onPressed, isNull);
    await tap(tester, find.byTooltip('Earlier week'));
    expect(find.text('Jan 11 to Jan 17'), findsOneWidget);
  });

  testWidgets('arranging moves what does not fit, says what was where, and takes it all back',
      (WidgetTester tester) async {
    await show(tester, <Task>[
      task('a', 'Long', '2026-12-29', 100),
      task('b', 'Short', '2026-12-29', 60),
      task('c', 'Idea', null, 30),
    ]);
    await tap(tester, find.text('Arrange'));
    expect(tasks.did, <String>['move a 2026-12-30', 'move c 2026-12-28']);
    expect(find.text('Moved 2 tasks'), findsOneWidget);
    expect(find.textContaining('was Tue, Dec 29'), findsOneWidget);
    expect(find.textContaining('had no day'), findsOneWidget);

    await tap(tester, find.text('Arrange'));
    expect(find.text('Moved 2 tasks'), findsOneWidget, reason: 'a second tap leaves the Undo');

    await tap(tester, find.text('Undo'));
    expect(tasks.did.skip(2), unorderedEquals(<String>['undo a', 'undo c']));
    expect(find.textContaining('was Tue, Dec 29'), findsNothing);
    expect(find.text('Without a day 1'), findsOneWidget);
  });

  testWidgets('arranging says why nothing moved', (WidgetTester tester) async {
    for (final (List<Task> rows, String says) in <(List<Task>, String)>[
      (<Task>[task('a', 'Fits', '2026-12-28')], 'Every day has room for what is on it.'),
      (
        <Task>[task('a', 'Must', '2026-12-29', 200, <String, dynamic>{'priority': 'high'})],
        'Nothing could be moved. What is there has to stay, or fits on no other day.'
      ),
      (
        <Task>[task('a', 'Idea', null, null)],
        'Every day has room. A task without a day gets one once it says how long it takes.'
      ),
    ]) {
      await show(tester, rows);
      await tap(tester, find.text('Arrange'));
      expect(find.text(says), findsOneWidget);
      expect(tasks.did, isEmpty);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('the cards swipe as elsewhere', (WidgetTester tester) async {
    await show(tester, <Task>[task('a', 'Write', '2026-12-28')]);
    await tester.drag(find.text('Write'), const Offset(-400, 0));
    await tester.pumpAndSettle();
    await tap(tester, find.text('Tomorrow'));
    expect(tasks.did, <String>['move a 2026-12-29']);
  });

  testWidgets('fits a small phone with large text', (WidgetTester tester) async {
    await show(tester, <Task>[
      task('a', 'A task with a rather long name that has to wrap', '2026-12-28', 400),
      task('w', 'Water', '2026-12-29', 15,
          <String, dynamic>{'recurrence': <String, dynamic>{'freq': 'daily'}}),
    ], width: 360, textScale: 2);
    expect(tester.takeException(), isNull);
  });

  group('the hours of a day', () {
    Finder field(String day) => find.widgetWithText(TextField, day);
    Future<void> save(WidgetTester tester) => tap(tester, find.widgetWithText(FilledButton, 'Save hours'));

    testWidgets('are set in hours and saved in minutes, Sunday first', (WidgetTester tester) async {
      await show(tester, const <Task>[], home: const Scaffold(body: SingleChildScrollView(child: DayHoursSection())));
      expect(tester.widget<TextField>(field('Sunday (hours)')).controller!.text, '0');
      expect(tester.widget<TextField>(field('Monday (hours)')).controller!.text, '2');
      await tester.enterText(field('Monday (hours)'), '6,5');
      await save(tester);
      expect(auth.saved.single, <String, dynamic>{
        'dayMinutes': <int>[0, 390, 120, 120, 120, 120, 120],
      });
      for (final String wrong in <String>['25', '-1', '']) {
        await tester.enterText(field('Monday (hours)'), wrong);
        await save(tester);
        expect(find.text('0 to 24 hours'), findsOneWidget, reason: wrong);
      }
      expect(auth.saved, hasLength(1));
    });
  });
}
