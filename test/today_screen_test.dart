import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/core/offline/task_overlay.dart';
import 'package:focusflow_mobile/core/theme.dart';
import 'package:focusflow_mobile/features/focus/focus_screen.dart';
import 'package:focusflow_mobile/features/habits/habit_detail_screen.dart';
import 'package:focusflow_mobile/features/more/more_screen.dart';
import 'package:focusflow_mobile/features/settings/day_hours_section.dart';
import 'package:focusflow_mobile/features/shell/home_shell.dart';
import 'package:focusflow_mobile/features/shell/shell_page.dart';
import 'package:focusflow_mobile/features/today/today_screen.dart';
import 'package:focusflow_mobile/features/upcoming/upcoming_screen.dart';
import 'package:focusflow_mobile/models/dashboard.dart';
import 'package:focusflow_mobile/models/focus_session.dart';
import 'package:focusflow_mobile/models/goal.dart';
import 'package:focusflow_mobile/models/habit.dart';
import 'package:focusflow_mobile/models/saved_filter.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/models/user.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/dashboard_provider.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/goals_provider.dart';
import 'package:focusflow_mobile/providers/habits_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/saved_filters_provider.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

/// Where the app opens, and the way from there to everything else.

const Changed _sent = (outcome: SubmitOutcome.sent, recurred: false, canUndo: true);

class _Tasks extends TasksController {
  _Tasks(super.ref, this.rows);
  final List<Task> rows;
  final List<String> did = <String>[];
  final List<Map<String, dynamic>> made = <Map<String, dynamic>>[];

  @override
  Future<void> load() async => state = AsyncValue<List<Task>>.data(rows);
  @override
  Future<void> refresh() async {}

  TaskChange _note(String what) {
    did.add(what);
    return TaskChange(Future<Changed>.value(_sent), () async => did.add('undo $what'));
  }

  @override
  TaskChange finish(String id) => _note('finish $id');
  @override
  TaskChange move(String id, DateTime? to) =>
      _note('move $id ${to?.toIso8601String().substring(0, 10)}');
  @override
  Future<SubmitOutcome> update(String id, Map<String, dynamic> body, {DateTime? basedOn}) async {
    did.add('update $id $body');
    return SubmitOutcome.sent;
  }

  @override
  Future<SubmitOutcome> create(Map<String, dynamic> body) async {
    made.add(body);
    return SubmitOutcome.sent;
  }
}

class _Habits extends HabitsController {
  _Habits(super.ref, this.rows);
  final List<Habit> rows;
  final List<String> did = <String>[];

  @override
  Future<void> load() async => state = AsyncValue<List<Habit>>.data(rows);
  @override
  Future<void> refresh() async {}
  @override
  Future<SubmitOutcome> checkIn(String id, {num delta = 1, num? total, DateTime? day}) async {
    did.add('$id ${total == null ? '' : '=$total '}$delta ${day?.toIso8601String().substring(0, 10)}');
    return SubmitOutcome.sent;
  }
}

class _Lists extends ListsController {
  _Lists(super.ref);
  @override
  Future<void> load() async => state = AsyncValue<List<TaskList>>.data(<TaskList>[
        TaskList.fromJson(<String, dynamic>{'id': 'l1', 'name': 'Home'}),
      ]);
  @override
  Future<void> refresh() async {}
}

class _Tags extends TagsController {
  _Tags(super.ref);
  @override
  Future<void> load() async {}
  @override
  Future<void> refresh() async {}
}

class _Goals extends GoalsController {
  _Goals(super.ref);
  @override
  Future<void> load() async => state = AsyncValue<List<Goal>>.data(<Goal>[
        Goal.fromJson(<String, dynamic>{
          'id': 'g1',
          'title': 'Read twelve books',
          'progressType': 'numeric',
          'targetValue': 12,
          'progress': <String, dynamic>{'percent': 50, 'isAchieved': false},
        }),
      ]);
  @override
  Future<void> refresh() async {}
}

class _Saved extends SavedFiltersController {
  _Saved(super.ref);
  @override
  Future<void> load() async => state = const AsyncValue<List<SavedFilter>>.data(<SavedFilter>[]);
  @override
  Future<void> refresh() async {}
}

class _Queue implements QueueFlusher {
  @override
  String? account = 'u1';
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Focus extends FocusController {
  _Focus(super.ref, FocusState at) {
    state = at;
  }
}

class _Dashboard extends StateNotifier<AsyncValue<DashboardSummary>> implements DashboardController {
  _Dashboard()
      : super(AsyncValue<DashboardSummary>.data(DashboardSummary.fromJson(
            <String, dynamic>{'day': '2026-12-28', 'focusMinutesToday': 50})));
  @override
  Future<void> refresh() async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth() : super(const AuthState(status: AuthStatus.authenticated));
  void signedOut() => state = const AuthState(status: AuthStatus.unauthenticated);
  @override
  Future<void> refreshUser() async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Task task(String id, String title,
        [String? due = '2026-12-28', Map<String, dynamic> more = const <String, dynamic>{}]) =>
    Task.fromJson(<String, dynamic>{
      'id': id,
      'title': title,
      'dueDate': due,
      'priority': 'none',
      ...more,
    });

Habit habit(String id, String name, [Map<String, dynamic> more = const <String, dynamic>{}]) =>
    Habit.fromJson(<String, dynamic>{'id': id, 'name': name, ...more});

void main() {
  late ProviderContainer app;
  late _Tasks tasks;
  late _Habits habits;
  late _Auth auth;

  // The test font makes every letter a square, which says nothing about what fits.
  setUpAll(() async {
    final File roboto = File(
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf');
    await (FontLoader('Roboto')
          ..addFont(Future<ByteData>.value(ByteData.sublistView(roboto.readAsBytesSync()))))
        .load();
  });

  /// Monday, December 28, 2026.
  Future<void> show(
    WidgetTester tester, {
    List<Task> rows = const <Task>[],
    List<Habit> daily = const <Habit>[],
    Widget home = const TodayScreen(),
    Size size = const Size(400, 3000),
    double textScale = 1,
    bool dark = false,
    Map<String, PendingState> waiting = const <String, PendingState>{},
    FocusState? focus,
    DateTime? now,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        clockProvider.overrideWithValue(() => now ?? DateTime(2026, 12, 28, 9)),
        tasksControllerProvider.overrideWith((Ref ref) => tasks = _Tasks(ref, rows)),
        habitsControllerProvider.overrideWith((Ref ref) => habits = _Habits(ref, daily)),
        listsControllerProvider.overrideWith((Ref ref) => _Lists(ref)),
        tagsControllerProvider.overrideWith((Ref ref) => _Tags(ref)),
        goalsControllerProvider.overrideWith((Ref ref) => _Goals(ref)),
        savedFiltersControllerProvider.overrideWith((Ref ref) => _Saved(ref)),
        dashboardControllerProvider.overrideWith((Ref ref) => _Dashboard()),
        authControllerProvider.overrideWith((Ref ref) => auth = _Auth()),
        focusSettingsProvider.overrideWith((Ref ref) => const FocusSettings(goalMin: 120)),
        queueFlusherProvider.overrideWithValue(_Queue()),
        recentSessionsProvider.overrideWith((Ref ref) => <FocusSession>[]),
        ringsOnTimeProvider.overrideWith((Ref ref) => true),
        if (focus != null) focusControllerProvider.overrideWith((Ref ref) => _Focus(ref, focus)),
        pendingOpsProvider.overrideWith((Ref ref) => const <QueuedOp>[]),
        deadOpsProvider.overrideWith((Ref ref) => const <QueuedOp>[]),
        queueIdMapProvider.overrideWith((Ref ref) => const <String, String>{}),
        taskPendingStateProvider.overrideWithValue(waiting),
        habitPendingStateProvider.overrideWithValue(const {}),
        unsentCountProvider.overrideWithValue(0),
        failedCountProvider.overrideWithValue(0),
        queueStateProvider.overrideWith((Ref ref) => FlushState.running),
      ],
      child: MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        builder: (BuildContext context, Widget? screen) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: screen!,
        ),
        home: home,
      ),
    ));
    await tester.pumpAndSettle();
    app = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    app.read(authControllerProvider);
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  List<Task> aDay() => <Task>[
        task('a', 'Write', '2026-12-28', <String, dynamic>{
          'timeEstimateMin': 90,
          'listId': 'l1',
          'status': 'in-progress',
        }),
        task('b', 'Bins', '2026-12-28', <String, dynamic>{'timeEstimateMin': 25}),
        task('s', 'Outline', null, <String, dynamic>{'parentTaskId': 'a', 'status': 'completed'}),
        task('s2', 'Draft', null, <String, dynamic>{'parentTaskId': 'a'}),
        task('l', 'Late', '2026-12-20', <String, dynamic>{'timeEstimateMin': 90}),
        task('later', 'Tomorrow only', '2026-12-29'),
      ];

  testWidgets('the date, what is planned, the focus, and the two sections',
      (WidgetTester tester) async {
    await show(tester, rows: aDay());
    expect(find.widgetWithText(AppBar, 'Mon, Dec 28'), findsOneWidget);
    expect(find.text('3 tasks, 3h 25m planned'), findsOneWidget);
    expect(find.text('50m of 2h focus today, 1h 10m to go'), findsOneWidget);
    expect(find.text('Overdue 1', findRichText: true), findsOneWidget);
    expect(find.text('Today 2', findRichText: true), findsOneWidget);
    expect(find.text('Tomorrow only'), findsNothing);
    expect(find.text('Outline'), findsNothing);
    // What the web says under a task.
    expect(find.text('In progress'), findsOneWidget);
    expect(find.text('1h 30m'), findsNWidgets(2));
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('1/2'), findsOneWidget);
    expect(find.text('Today'), findsNothing); // no date on what is due today
    expect(find.text('Dec 20'), findsOneWidget);
  });

  testWidgets('a task is finished and moved without a swipe', (WidgetTester tester) async {
    await show(tester, rows: aDay());
    await tap(tester, find.byTooltip('Finish Bins'));
    expect(tasks.did.last, 'finish b');
    await tap(tester, find.byTooltip('Move "Bins"'));
    await tap(tester, find.text('Tomorrow'));
    expect(tasks.did.last, 'move b 2026-12-29');
  });

  testWidgets('all that is late comes to today at once, and goes back at once',
      (WidgetTester tester) async {
    await show(tester, rows: <Task>[
      task('a', 'One', '2026-12-20'),
      task('b', 'Two', '2026-12-27'),
    ]);
    await tap(tester, find.text('Move all to today'));
    expect(tasks.did, <String>['move a 2026-12-28', 'move b 2026-12-28']);
    expect(find.text('Moved 2 tasks to today'), findsOneWidget);
    await tap(tester, find.text('Undo'));
    expect(tasks.did.skip(2), <String>['undo move b 2026-12-28', 'undo move a 2026-12-28']);
  });

  testWidgets('one that is late is named', (WidgetTester tester) async {
    await show(tester, rows: <Task>[task('a', 'One', '2026-12-20')]);
    expect(find.text('1 task'), findsOneWidget);
    await tap(tester, find.text('Move to today'));
    expect(find.text('Moved "One" to today'), findsOneWidget);
  });

  testWidgets('an empty day says so, and leads to the next seven', (WidgetTester tester) async {
    await show(tester);
    expect(find.text('Nothing is due today.'), findsOneWidget);
    await tap(tester, find.text('Add something with +, or look at the next 7 days.'));
    expect(app.read(taskFilterProvider).horizon, 'next7days');
    expect(app.read(shellTabProvider), ShellTab.tasks);
  });

  testWidgets('what was finished today is folded away, and can be opened again',
      (WidgetTester tester) async {
    await show(tester, rows: <Task>[
      task('d', 'Iron', '2026-12-28',
          <String, dynamic>{'status': 'completed', 'completedAt': '2026-12-28T07:00:00'}),
    ]);
    expect(find.text('All done for today.'), findsOneWidget);
    expect(find.text('Iron'), findsNothing);
    await tap(tester, find.text('1 done today'));
    await tap(tester, find.byTooltip('Reopen Iron'));
    expect(tasks.did.last, 'update d {status: todo}');
  });

  testWidgets('a repeating one that has yet to roll on is not offered to be opened again',
      (WidgetTester tester) async {
    await show(tester, waiting: <String, PendingState>{
      'r': PendingState.queued,
    }, rows: <Task>[
      task('r', 'Water', '2026-12-28', <String, dynamic>{
        'status': 'completed',
        'completedAt': '2026-12-28T07:00:00',
        'recurrence': <String, dynamic>{'freq': 'daily'},
      }),
    ]);
    await tap(tester, find.text('1 done today'));
    await tap(tester, find.byTooltip('Reopen Water'));
    expect(tasks.did, isEmpty);
  });

  testWidgets('the habits of the day, ticked off there', (WidgetTester tester) async {
    await show(tester, daily: <Habit>[
      habit('h1', 'Stretch', <String, dynamic>{'weekdays': <int>[1]}),
      habit('h2', 'Swim', <String, dynamic>{'weekdays': <int>[2]}), // Tuesdays
      habit('h3', 'Run', <String, dynamic>{
        'frequencyType': 'weekly',
        'weeklyTarget': 3,
        'stats': <String, dynamic>{'weeklyProgress': 1, 'todayDone': true, 'todayAmount': 2},
      }),
      habit('h4', 'Water', <String, dynamic>{
        'goalType': 'amount',
        'targetAmount': 8,
        'unit': 'glasses',
      }),
    ]);
    expect(find.text('Swim'), findsNothing);
    expect(find.text('1/3 this week'), findsOneWidget);
    expect(find.textContaining('0/8 glasses'), findsOneWidget);
    await tap(tester, find.byTooltip('Mark done today: Stretch'));
    await tap(tester, find.byTooltip('Undo today: Run')); // both of the two
    await tap(tester, find.byTooltip('Decrease Water')); // nothing to take off
    expect(find.byType(HabitDetailScreen), findsNothing);
    await tap(tester, find.byTooltip('Increase Water'));
    expect(habits.did, <String>['h1 1 2026-12-28', 'h3 -2 2026-12-28', 'h4 1 2026-12-28']);
  });

  testWidgets('what was put off for too long is pointed out', (WidgetTester tester) async {
    await show(tester, rows: <Task>[
      task('a', 'Taxes', '2026-12-27', <String, dynamic>{'postponed': 9}),
    ]);
    expect(find.text('1 task needs a decision: put off for too long.'), findsOneWidget);
  });

  testWidgets('a task added there is for today, unless the line says otherwise, on no list',
      (WidgetTester tester) async {
    await show(tester);
    // What is being looked at among the tasks has no say here.
    app.read(taskFilterProvider.notifier).state = const TaskFilter(listId: 'l1');
    await tap(tester, find.byTooltip('New task'));
    for (final String line in <String>['Milk', 'Rent tomorrow']) {
      await tester.enterText(find.byType(TextField), line);
      await tap(tester, find.text('Add'));
    }
    expect(tasks.made, <Map<String, dynamic>>[
      <String, dynamic>{'title': 'Milk', 'dueDate': '2026-12-28'},
      <String, dynamic>{'title': 'Rent', 'dueDate': '2026-12-29'},
    ]);
  });

  testWidgets('five destinations, and the rest under More', (WidgetTester tester) async {
    await show(tester, home: const HomeShell());
    for (final String label in <String>['Today', 'Upcoming', 'Tasks', 'Habits', 'More']) {
      expect(find.widgetWithText(NavigationDestination, label), findsOneWidget);
    }
    expect(find.byType(TodayScreen), findsOneWidget);
    await tap(tester, find.widgetWithText(NavigationDestination, 'More'));
    // Each of them twice, with the way back between.
    for (final MorePage page in <MorePage>[...MorePage.values, ...MorePage.values]) {
      await tap(tester, find.widgetWithText(ListTile, page.label));
      expect(find.byType(ShellPage), findsOneWidget);
      expect(find.byType(BackButton), findsOneWidget, reason: page.label);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(MoreScreen), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a page over the tabs goes when nobody is signed in any more',
      (WidgetTester tester) async {
    await show(tester, home: const HomeShell());
    await tap(tester, find.widgetWithText(NavigationDestination, 'More'));
    await tap(tester, find.widgetWithText(ListTile, 'Goals'));
    auth.signedOut();
    await tester.pumpAndSettle();
    expect(find.byType(ShellPage), findsNothing);
  });

  testWidgets('the Upcoming page leads to the hours of a day', (WidgetTester tester) async {
    await show(tester, home: const UpcomingScreen(), size: const Size(360, 640));
    await tap(tester, find.byTooltip('Hours a day'));
    final Rect head = tester.getRect(find.text('HOURS A DAY'));
    expect(head.top, inInclusiveRange(0, 200));
    expect(find.byType(DayHoursSection), findsOneWidget);
  });

  // Finished at two at night it counts for the day that is just over, as the server and
  // the reminders have it. The page went by the calendar, and was a day off until four.
  for (final (int hour, String again, String after) in const <(int, String, String)>[
    (2, 'Dec 30', 'Dec 31'),
    (9, 'Dec 31', 'Jan 1'),
  ]) {
    testWidgets('Upcoming says when a late one comes back that is finished now, at $hour',
        (WidgetTester tester) async {
      await show(tester, home: const UpcomingScreen(), now: DateTime(2026, 12, 28, hour), rows: <Task>[
        task('w', 'Water the plants', '2026-12-26', <String, dynamic>{
          'recurrence': <String, dynamic>{'freq': 'daily', 'interval': 3, 'anchorMode': 'completion'},
        }),
      ]);
      // The late one is on today, and then it is there once more.
      final double y = tester.getTopLeft(find.text('Water the plants').at(1)).dy;
      expect(y, greaterThan(tester.getTopLeft(find.text(again)).dy));
      expect(y, lessThan(tester.getTopLeft(find.text(after)).dy));
    });
  }

  // Long names and many of everything, on small phones, with large text.
  for (final Size size in const <Size>[Size(320, 640), Size(360, 800)]) {
    for (final double scale in const <double>[1, 1.3, 2]) {
      for (final bool dark in const <bool>[false, true]) {
        testWidgets('fits $size at $scale${dark ? ' in the dark' : ''}',
            (WidgetTester tester) async {
          await show(
            tester,
            home: const HomeShell(),
            size: size,
            textScale: scale,
            dark: dark,
            rows: <Task>[
              ...aDay(),
              task('x', 'Send the quarterly figures to the accountant and ask about the rest',
                  '2026-12-20', <String, dynamic>{
                'priority': 'high',
                'status': 'in-progress',
                'timeEstimateMin': 605,
                'listId': 'l1',
                'postponed': 9,
              }),
              task('d', 'Iron', '2026-12-28', <String, dynamic>{
                'status': 'completed',
                'completedAt': '2026-12-28T07:00:00',
              }),
            ],
            daily: <Habit>[
              habit('h', 'Drink water before every single meal', <String, dynamic>{
                'goalType': 'amount',
                'targetAmount': 2500,
                'unit': 'millilitres',
                'frequencyType': 'weekly',
                'weeklyTarget': 7,
              }),
            ],
          );
          // Every row is built, so that what does not fit says so.
          await tester.scrollUntilVisible(find.text('1 done today'), 200,
              scrollable: find.byType(Scrollable).first);
          await tap(tester, find.text('1 done today'));
          for (final String tab in <String>['Upcoming', 'More']) {
            await tap(tester, find.widgetWithText(NavigationDestination, tab));
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  testWidgets('the names at the bottom stay on one line', (WidgetTester tester) async {
    for (final double width in <double>[320, 360, 411]) {
      await show(tester, home: const HomeShell(), size: Size(width, 800), textScale: 2);
      final RenderParagraph name = tester.renderObject<RenderParagraph>(find.descendant(
          of: find.byType(NavigationBar), matching: find.text('Upcoming')));
      expect(
          name.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 8))
              .map((TextBox b) => b.top)
              .toSet(),
          hasLength(1),
          reason: '$width');
    }
  });

  testWidgets('everything to be touched is large enough and has a name, on every page',
      (WidgetTester tester) async {
    Future<void> check(String where) async {
      for (final AccessibilityGuideline rule in <AccessibilityGuideline>[
        labeledTapTargetGuideline,
        androidTapTargetGuideline,
      ]) {
        final Evaluation found = await rule.evaluate(tester);
        expect(found.passed, isTrue, reason: '$where: ${found.reason}');
      }
    }

    await show(tester, home: const HomeShell(), size: const Size(400, 900), rows: aDay(), daily: <Habit>[
      habit('h1', 'Stretch'),
      habit('h2', 'Water', <String, dynamic>{'goalType': 'amount', 'targetAmount': 8}),
    ]);
    for (final String tab in <String>['Today', 'Upcoming', 'Tasks', 'Habits', 'More']) {
      await tap(tester, find.widgetWithText(NavigationDestination, tab));
      await check(tab);
    }
    for (final MorePage page in MorePage.values) {
      await tap(tester, find.widgetWithText(ListTile, page.label));
      await check(page.label);
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
  });

  group('the back button', () {
    /// Whether the app has told Android that it has a use for it. If not, Android 16
    /// and later close the app without asking.
    late bool ours;
    late bool left;

    Future<void> open(WidgetTester tester, String tab) async {
      ours = left = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final TestDefaultBinaryMessenger android = tester.binding.defaultBinaryMessenger;
      android.setMockMethodCallHandler(SystemChannels.platform, (MethodCall call) async {
        if (call.method == 'SystemNavigator.setFrameworkHandlesBack') ours = call.arguments as bool;
        if (call.method == 'SystemNavigator.pop') left = true;
        return null;
      });
      addTearDown(() => android.setMockMethodCallHandler(SystemChannels.platform, null));
      await show(tester, home: const HomeShell());
      await tap(tester, find.widgetWithText(NavigationDestination, tab));
    }

    Future<void> back(WidgetTester tester) async {
      if (!ours) {
        left = true;
        return;
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    ShellTab tab() => app.read(shellTabProvider);

    for (final String name in <String>['Upcoming', 'Tasks', 'Habits', 'More']) {
      testWidgets('goes from $name to Today, and from there out', (WidgetTester tester) async {
        await open(tester, name);
        await back(tester);
        expect((tab(), left), (ShellTab.today, false));
        await back(tester);
        expect(left, isTrue);
      });
    }

    testWidgets('closes the drawer first', (WidgetTester tester) async {
      await open(tester, 'Tasks');
      await tap(tester, find.byTooltip('Open navigation menu'));
      expect(find.byType(Drawer), findsOneWidget);
      await back(tester);
      expect(find.byType(Drawer), findsNothing);
      expect((tab(), left), (ShellTab.tasks, false));
    });

    testWidgets('ends the filter first', (WidgetTester tester) async {
      await open(tester, 'Tasks');
      await tap(tester, find.byTooltip('More options'));
      await tap(tester, find.text('Filter this view'));
      await tester.enterText(find.byType(TextField), 'rent');
      expect(app.read(taskFilterProvider).search, 'rent');
      await back(tester);
      expect(find.byType(TextField), findsNothing);
      expect(app.read(taskFilterProvider).search, '');
      expect((tab(), left), (ShellTab.tasks, false));
    });

    testWidgets('leaves a filter alone that is on another tab', (WidgetTester tester) async {
      await open(tester, 'Tasks');
      await tap(tester, find.byTooltip('More options'));
      await tap(tester, find.text('Filter this view'));
      await tester.enterText(find.byType(TextField), 'rent');
      await tap(tester, find.widgetWithText(NavigationDestination, 'Habits'));
      await back(tester);
      expect((tab(), left), (ShellTab.today, false));
      expect(app.read(taskFilterProvider).search, 'rent');
    });

    testWidgets('goes from a page to the tab it was opened on', (WidgetTester tester) async {
      await open(tester, 'More');
      await tap(tester, find.widgetWithText(ListTile, 'Goals'));
      await back(tester);
      expect(find.byType(ShellPage), findsNothing);
      expect((tab(), left), (ShellTab.more, false));
      await back(tester);
      expect((tab(), left), (ShellTab.today, false));
    });
  });

  testWidgets('the drawer does not wait behind another tab', (WidgetTester tester) async {
    await show(tester, home: const HomeShell());
    await tap(tester, find.widgetWithText(NavigationDestination, 'Tasks'));
    await tap(tester, find.byTooltip('Open navigation menu'));
    // The bar below is not covered by it.
    await tap(tester, find.widgetWithText(NavigationDestination, 'Habits'));
    await tap(tester, find.widgetWithText(NavigationDestination, 'Tasks'));
    expect(find.byType(Drawer), findsNothing);
  });

  testWidgets('a focus session is seen on Today and among the tasks', (WidgetTester tester) async {
    await show(tester,
        home: const HomeShell(),
        focus: const FocusState(
            phase: FocusPhase.running, remaining: Duration(minutes: 24, seconds: 28)));
    for (final String tab in <String>['Today', 'Tasks']) {
      await tap(tester, find.widgetWithText(NavigationDestination, tab));
      expect(find.text('24:28'), findsOneWidget, reason: tab);
      await tap(tester, find.text('24:28'));
      expect(find.byType(FocusScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
  });
}
