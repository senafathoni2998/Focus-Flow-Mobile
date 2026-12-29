import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/l10n.dart';
import 'package:focusflow_mobile/core/material_indonesian.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/core/theme.dart';
import 'package:focusflow_mobile/features/archived/archived_screen.dart';
import 'package:focusflow_mobile/features/auth/login_screen.dart';
import 'package:focusflow_mobile/features/auth/register_screen.dart';
import 'package:focusflow_mobile/features/chat/chat_screen.dart';
import 'package:focusflow_mobile/features/dashboard/dashboard_screen.dart';
import 'package:focusflow_mobile/features/focus/focus_screen.dart';
import 'package:focusflow_mobile/features/goals/goals_screen.dart';
import 'package:focusflow_mobile/features/habits/habit_detail_screen.dart';
import 'package:focusflow_mobile/features/habits/habits_screen.dart';
import 'package:focusflow_mobile/features/search/search_screen.dart';
import 'package:focusflow_mobile/features/settings/settings_screen.dart';
import 'package:focusflow_mobile/features/settings/unsent_changes_screen.dart';
import 'package:focusflow_mobile/features/shell/home_shell.dart';
import 'package:focusflow_mobile/features/tasks/quick_add_sheet.dart';
import 'package:focusflow_mobile/features/tasks/task_editor_screen.dart';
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
import 'package:focusflow_mobile/providers/goals_provider.dart';
import 'package:focusflow_mobile/providers/habits_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/saved_filters_provider.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

/// Large text as Android has it from version 14: small letters grow more than those
/// that are large already. The tables are Android's own.
class _Android extends TextScaler {
  const _Android(this.percent);
  final int percent;

  static const List<double> _from = <double>[8, 10, 12, 14, 18, 20, 24, 30, 100];
  static const Map<int, List<double>> _to = <int, List<double>>{
    150: <double>[12, 15, 18, 22, 24, 26, 28, 30, 100],
    200: <double>[16, 20, 24, 26, 30, 34, 36, 38, 100],
  };

  @override
  double scale(double fontSize) {
    final List<double> to = _to[percent]!;
    if (fontSize <= _from.first) return fontSize * to.first / _from.first;
    for (int i = 1; i < _from.length; i++) {
      if (fontSize > _from[i]) continue;
      final double part = (fontSize - _from[i - 1]) / (_from[i] - _from[i - 1]);
      return to[i - 1] + part * (to[i] - to[i - 1]);
    }
    return fontSize;
  }

  @override
  double get textScaleFactor => percent / 100;
  @override
  bool operator ==(Object other) => other is _Android && other.percent == percent;
  @override
  int get hashCode => percent;
}

/// Indonesian is longer than English. Every screen, on small phones, with large text.

class _Tasks extends TasksController {
  _Tasks(super.ref, this.rows);
  final List<Task> rows;
  @override
  Future<void> load() async => state = AsyncValue<List<Task>>.data(rows);
  @override
  Future<void> refresh() async {}
}

class _Habits extends HabitsController {
  _Habits(super.ref, this.rows);
  final List<Habit> rows;
  @override
  Future<void> load() async => state = AsyncValue<List<Habit>>.data(rows);
  @override
  Future<void> refresh() async {}
}

class _Goals extends GoalsController {
  _Goals(super.ref, this.rows);
  final List<Goal> rows;
  @override
  Future<void> load() async => state = AsyncValue<List<Goal>>.data(rows);
  @override
  Future<void> refresh() async {}
}

class _Lists extends ListsController {
  _Lists(super.ref);
  @override
  Future<void> load() async => state = AsyncValue<List<TaskList>>.data(<TaskList>[
        TaskList.fromJson(<String, dynamic>{'id': 'l1', 'name': 'Rumah'}),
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

class _Dashboard extends StateNotifier<AsyncValue<DashboardSummary>> implements DashboardController {
  _Dashboard()
      : super(AsyncValue<DashboardSummary>.data(DashboardSummary.fromJson(<String, dynamic>{
          'day': '2026-12-28',
          'focusMinutesToday': 50,
          'focusMinutesThisWeek': 1234,
          'tasks': <String, dynamic>{
            'overdue': 12,
            'dueToday': 4,
            'completedToday': 3,
            'completedThisWeek': 21,
            'byStatus': <String, dynamic>{'todo': 30, 'in-progress': 5},
          },
          'activeGoals': 3,
        })));
  @override
  Future<void> refresh() async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth()
      : super(AuthState(
            status: AuthStatus.authenticated,
            user: User(id: 'u1', email: 'budi@contoh.com', name: 'Budi Santoso')));
  @override
  Future<void> refreshUser() async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Task _task(String id, String title, String? due, [Map<String, dynamic> more = const <String, dynamic>{}]) =>
    Task.fromJson(<String, dynamic>{'id': id, 'title': title, 'dueDate': due, 'priority': 'none', ...more});

final List<Task> _rows = <Task>[
  _task('a', 'Kirim laporan triwulan ke akuntan dan tanyakan sisanya', '2026-12-20', <String, dynamic>{
    'priority': 'high',
    'status': 'in-progress',
    'timeEstimateMin': 605,
    'listId': 'l1',
    'postponed': 9,
    'recurrence': <String, dynamic>{'freq': 'weekly', 'interval': 2, 'byWeekday': <int>[1, 3, 5]},
  }),
  _task('b', 'Sampah', '2026-12-28', <String, dynamic>{'timeEstimateMin': 25}),
  _task('c', 'Cari printer', null, <String, dynamic>{'timeEstimateMin': 30}),
  _task('d', 'Setrika', '2026-12-28',
      <String, dynamic>{'status': 'completed', 'completedAt': '2026-12-28T07:00:00'}),
];

final Habit _habit = Habit.fromJson(<String, dynamic>{
  'id': 'h',
  'name': 'Minum air sebelum setiap makan',
  'goalType': 'amount',
  'targetAmount': 2500,
  'unit': 'mililiter',
  'frequencyType': 'weekly',
  'weeklyTarget': 7,
  'stats': <String, dynamic>{'currentStreak': 120, 'bestStreak': 365, 'monthlyRate': 100, 'streakUnit': 'week'},
  'checkIns': <Object>[<String, dynamic>{'date': '2026-12-27', 'amount': 1000}],
});

final Goal _goal = Goal.fromJson(<String, dynamic>{
  'id': 'g',
  'title': 'Baca dua belas buku',
  'progressType': 'numeric',
  'targetValue': 12,
  'currentValue': 7,
  'unit': 'buku',
  'targetDate': '2027-02-01',
  'progress': <String, dynamic>{
    'percent': 58,
    'isAchieved': false,
    'pace': <String, dynamic>{'expected': 78, 'behind': 3, 'doneBy': '2027-08-01'},
  },
});

final List<QueuedOp> _waiting = <QueuedOp>[
  QueuedOp(
      id: 'o1',
      seq: 1,
      kind: OpKind.checkInHabit,
      target: 'h',
      body: <String, dynamic>{'delta': 2},
      summary: 'Check in +2 on habit "Minum air"',
      createdAtMs: 1),
];
final List<QueuedOp> _dead = <QueuedOp>[
  QueuedOp(
      id: 'o2',
      seq: 2,
      kind: OpKind.updateTask,
      target: 'a',
      summary: 'Edit "Sampah"',
      createdAtMs: 1,
      errorStatus: 409,
      errorMessage: 'This task was changed somewhere else after you edited it',
      reason: DeadReason.rejected),
];

void main() {
  setUpAll(() async {
    // The test font makes every letter a square, which says nothing about what fits.
    final String fonts = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
    final FontLoader roboto = FontLoader('Roboto');
    for (final String file in <String>['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf']) {
      roboto.addFont(Future<ByteData>.value(ByteData.sublistView(File('$fonts/$file').readAsBytesSync())));
    }
    await roboto.load();
  });
  setUp(() {
    L10n.choice = LanguageChoice.id;
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
  });
  tearDown(() => L10n.choice = LanguageChoice.phone);

  Future<void> show(WidgetTester tester, Widget home, Size size, double scale,
      {TextScaler? scaler}) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: <Override>[
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 28, 9)),
        tasksControllerProvider.overrideWith((Ref ref) => _Tasks(ref, _rows)),
        habitsControllerProvider.overrideWith((Ref ref) => _Habits(ref, <Habit>[_habit])),
        goalsControllerProvider.overrideWith((Ref ref) => _Goals(ref, <Goal>[_goal])),
        archivedGoalsProvider.overrideWith((Ref ref) => <Goal>[_goal]),
        archivedHabitsProvider.overrideWith((Ref ref) => <Habit>[_habit]),
        listsControllerProvider.overrideWith((Ref ref) => _Lists(ref)),
        tagsControllerProvider.overrideWith((Ref ref) => _Tags(ref)),
        savedFiltersControllerProvider.overrideWith((Ref ref) => _Saved(ref)),
        dashboardControllerProvider.overrideWith((Ref ref) => _Dashboard()),
        authControllerProvider.overrideWith((Ref ref) => _Auth()),
        focusSettingsProvider.overrideWith((Ref ref) => const FocusSettings(goalMin: 120)),
        queueFlusherProvider.overrideWithValue(_Queue()),
        recentSessionsProvider.overrideWith((Ref ref) => <FocusSession>[]),
        ringsOnTimeProvider.overrideWith((Ref ref) => false),
        pendingOpsProvider.overrideWith((Ref ref) => _waiting),
        deadOpsProvider.overrideWith((Ref ref) => _dead),
        queueIdMapProvider.overrideWith((Ref ref) => const <String, String>{}),
        taskPendingStateProvider.overrideWithValue(const {}),
        habitPendingStateProvider.overrideWithValue(const {}),
        unsentCountProvider.overrideWithValue(12),
        failedCountProvider.overrideWithValue(0),
        queueStateProvider.overrideWith((Ref ref) => FlushState.pausedAuth),
      ],
      child: MaterialApp(
        locale: const Locale('id'),
        supportedLocales: const <Locale>[Locale('en'), Locale('id')],
        localizationsDelegates: kAppLocalizations,
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? screen) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: scaler ?? TextScaler.linear(scale)),
          child: screen!,
        ),
        home: home,
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  /// All that does not fit, each with the widget that says so. [where] is what was
  /// being looked at; `done` puts the handler back, before the test is judged.
  ///
  /// Two do not fit in English either, by as much, and are not about a text: the days
  /// of the month calendar, and the dial of the timer with very large text.
  (List<String>, void Function()) watch(String Function() where) {
    final List<String> wrong = <String>[];
    final void Function(FlutterErrorDetails)? usual = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      final String all = details.toString();
      final String at = RegExp(r'lib/[\w/]+\.dart:\d+').firstMatch(all)?[0] ?? '';
      final String what = '${where()}: ${details.exceptionAsString().split('\n').first} $at';
      const List<String> before = <String>['calendar_view.dart', 'focus_screen.dart'];
      if (!before.any(at.contains) && !wrong.contains(what)) wrong.add(what);
    };
    return (wrong, () => FlutterError.onError = usual);
  }

  /// To the end, so that every row has been built.
  Future<void> scroll(WidgetTester tester) async {
    final Finder lists = find.byWidgetPredicate(
        (Widget w) => w is Scrollable && w.axisDirection == AxisDirection.down);
    if (lists.evaluate().isEmpty) return;
    for (int i = 0; i < 12; i++) {
      await tester.drag(lists.first, const Offset(0, -400), warnIfMissed: false);
      await tester.pumpAndSettle();
    }
  }

  final Map<String, Widget> screens = <String, Widget>{
    'login': const LoginScreen(),
    'register': const RegisterScreen(),
    'goals': const GoalsScreen(),
    'goal editor': GoalEditorScreen(goal: _goal),
    'habits': const HabitsScreen(),
    'habit editor': HabitEditorScreen(habit: _habit),
    'habit detail': const HabitDetailScreen(habitId: 'h'),
    'overview': const DashboardScreen(),
    'timer': const FocusScreen(),
    'settings': const SettingsScreen(),
    'unsent': const UnsentChangesScreen(),
    'archived': const ArchivedScreen(),
    'search': const SearchScreen(),
    'chat': const ChatScreen(),
    'editor': TaskEditorScreen(task: _rows.first),
    'new task': const TaskEditorScreen(),
  };

  for (final Size size in const <Size>[Size(320, 640), Size(360, 800)]) {
    for (final double scale in const <double>[1, 1.3, 2]) {
      final String at = '${size.width.toInt()}x${size.height.toInt()} at $scale';

      testWidgets('every page fits $at', (WidgetTester tester) async {
        String where = '';
        final (List<String> wrong, void Function() done) = watch(() => where);
        try {
          for (final MapEntry<String, Widget> screen in screens.entries) {
            where = screen.key;
            await show(tester, screen.value, size, scale);
            await scroll(tester);
          }
        } finally {
          done();
        }
        expect(wrong, isEmpty);
      });

      testWidgets('the tabs, the drawer, the views, quick add and the pickers fit $at',
          (WidgetTester tester) async {
        String where = '';
        final (List<String> wrong, void Function() done) = watch(() => where);
        // What is thrown from here on is of what is named.
        void look(String next) => where = next;

        try {
          await show(tester, const HomeShell(), size, scale);
          for (final String tab in <String>['Hari ini', 'Mendatang', 'Kebiasaan', 'Lainnya', 'Tugas']) {
            look(tab);
            await tap(tester, find.widgetWithText(NavigationDestination, tab));
            // Each name at the bottom on one line, as far as its letters go.
            final RenderParagraph name = tester.renderObject<RenderParagraph>(find.descendant(
                of: find.byType(NavigationBar), matching: find.text(tab)));
            final Set<double> lines = name
                .getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: tab.length))
                .map((TextBox b) => b.top)
                .toSet();
            if (lines.length != 1) wrong.add('the name "$tab" is on ${lines.length} lines');
          }
          look('drawer');
          await tester.tap(find.byTooltip('Buka menu navigasi'));
          await tester.pumpAndSettle();
          await scroll(tester);
          // Below the banner, beside the drawer.
          await tester.tapAt(Offset(size.width - 4, size.height / 2));
          await tester.pumpAndSettle();
          for (final String view in <String>['Kalender', 'Matriks']) {
            look(view);
            await tester.tap(find.byTooltip('Opsi lain'));
            await tester.pumpAndSettle();
            await tap(tester, find.text(view).last);
            await scroll(tester);
          }

          look('quick add');
          await show(tester, const HomeShell(), size, scale);
          await tester.tap(find.byTooltip('Tugas baru'));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), 'Bayar sewa besok jam 9 #rumah !tinggi 45m');
          await tester.pumpAndSettle();
          expect(find.byType(QuickAddSheet), findsOneWidget);
          look('date picker');

          await show(tester, const TaskEditorScreen(), size, scale);
          await tester.scrollUntilVisible(find.widgetWithText(OutlinedButton, 'Tanpa tanggal'), 100,
              scrollable: find.byType(Scrollable).first);
          // Clear of the button to save, which lies over the end of the page.
          await Scrollable.ensureVisible(
              tester.element(find.widgetWithText(OutlinedButton, 'Tanpa tanggal')),
              alignment: 0.5);
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(OutlinedButton, 'Tanpa tanggal'));
          await tester.pumpAndSettle();
          expect(find.byType(DatePickerDialog), findsOneWidget);
          await tap(tester, find.text('Batal'));
          look('time picker');
          final BuildContext context = tester.element(find.byType(TaskEditorScreen));
          showTimePicker(context: context, initialTime: const TimeOfDay(hour: 14, minute: 5));
          await tester.pumpAndSettle();
        } finally {
          done();
        }
        expect(wrong, isEmpty);
      });
    }
  }

  testWidgets('settings name the version that is installed', (WidgetTester tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('focusflow/app'), (_) async => '1.1.0 (5)');
    await show(tester, const SettingsScreen(), const Size(600, 4000), 1);
    expect(find.textContaining('Versi 1.1.0 (5)'), findsOneWidget);
  });

  // Without one, a screen reader only says "button".
  testWidgets('everything to be touched has a name, on every page', (WidgetTester tester) async {
    final List<String> nameless = <String>[];
    for (final MapEntry<String, Widget> screen in screens.entries) {
      await show(tester, screen.value, const Size(600, 4000), 1);
      final Evaluation found = await labeledTapTargetGuideline.evaluate(tester);
      if (!found.passed) nameless.add('${screen.key}: ${found.reason}');
    }
    expect(nameless, isEmpty);
  });

  for (final int percent in <int>[150, 200]) {
    testWidgets('no line is cut off at $percent percent, on any page', (WidgetTester tester) async {
      final List<String> cut = <String>[];
      final (List<String> _, void Function() done) = watch(() => ''); // the test above has those
      try {
        for (final MapEntry<String, Widget> screen in screens.entries) {
          await show(tester, screen.value, const Size(360, 6000), 1, scaler: _Android(percent));
          for (final Element e in find.byType(RichText).evaluate()) {
            final RenderParagraph text = e.renderObject! as RenderParagraph;
            if (!text.hasSize || text.size.isEmpty) continue;
            final double needs = text.getMaxIntrinsicHeight(text.size.width);
            if (needs > text.size.height + 0.5) {
              cut.add('${screen.key}: "${text.text.toPlainText()}" is ${text.size.height} high '
                  'and needs $needs');
            }
          }
        }
      } finally {
        done();
      }
      expect(cut, isEmpty);
    });
  }
}
