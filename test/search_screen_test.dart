import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/theme.dart';
import 'package:focusflow_mobile/features/dashboard/dashboard_screen.dart';
import 'package:focusflow_mobile/features/goals/goals_screen.dart';
import 'package:focusflow_mobile/features/habits/habit_detail_screen.dart';
import 'package:focusflow_mobile/features/search/search_screen.dart';
import 'package:focusflow_mobile/features/tasks/task_editor_screen.dart';
import 'package:focusflow_mobile/features/tasks/tasks_screen.dart';
import 'package:focusflow_mobile/models/dashboard.dart';
import 'package:focusflow_mobile/models/goal.dart';
import 'package:focusflow_mobile/models/habit.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/dashboard_provider.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';

class _Tasks extends TasksController {
  _Tasks(super.ref);
  @override
  Future<void> load() async => state = AsyncValue<List<Task>>.data(<Task>[
        Task.fromJson(<String, dynamic>{'id': 't1', 'title': 'Buy milk', 'status': 'todo'}),
        Task.fromJson(<String, dynamic>{'id': 's1', 'title': 'Milk can', 'parentTaskId': 't1'}),
      ]);
}

class _Lists extends ListsController {
  _Lists(super.ref);
  @override
  Future<void> load() async =>
      state = AsyncValue<List<TaskList>>.data(<TaskList>[TaskList(id: 'l1', name: 'Milk run')]);
}

class _Tags extends TagsController {
  _Tags(super.ref);
  @override
  Future<void> load() async {}
}

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth() : super(const AuthState(status: AuthStatus.authenticated));
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Dashboard extends StateNotifier<AsyncValue<DashboardSummary>> implements DashboardController {
  _Dashboard()
      : super(AsyncValue<DashboardSummary>.data(DashboardSummary.fromJson(<String, dynamic>{})));
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late ProviderContainer app;

  Future<void> show(WidgetTester tester, Widget home, {double width = 360}) async {
    tester.view
      ..physicalSize = Size(width, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        tasksControllerProvider.overrideWith((Ref ref) => _Tasks(ref)),
        listsControllerProvider.overrideWith((Ref ref) => _Lists(ref)),
        tagsControllerProvider.overrideWith((Ref ref) => _Tags(ref)),
        authControllerProvider.overrideWith((Ref ref) => _Auth()),
        dashboardControllerProvider.overrideWith((Ref ref) => _Dashboard()),
        allGoalsProvider.overrideWithValue(<Goal>[
          Goal.fromJson(<String, dynamic>{'id': 'g1', 'title': 'Milk the idea', 'icon': '🎯'}),
        ]),
        allHabitsProvider.overrideWithValue(<Habit>[
          Habit.fromJson(<String, dynamic>{'id': 'h1', 'name': 'Drink milk', 'icon': '🥛'}),
        ]),
      ],
      child: MaterialApp(theme: AppTheme.light(), home: home),
    ));
    await tester.pumpAndSettle();
    app = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
  }

  Future<void> find_(WidgetTester tester, String words) async {
    await tester.enterText(find.byType(TextField), words);
    await tester.pump();
  }

  Future<void> open(WidgetTester tester, String title) async {
    await tester.tap(find.widgetWithText(ListTile, title));
    await tester.pumpAndSettle();
  }

  testWidgets('one tap from the tasks, and ready to be typed in', (WidgetTester tester) async {
    await show(tester, const TasksScreen());
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    expect(find.byType(SearchScreen), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(find.text('Type at least 2 characters.'), findsOneWidget);
    await find_(tester, 'zzz');
    expect(find.text('No matches.'), findsOneWidget);
  });

  testWidgets('one tap from the dashboard', (WidgetTester tester) async {
    await show(tester, const DashboardScreen());
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    expect(find.byType(SearchScreen), findsOneWidget);
  });

  testWidgets('a hit says what it is, and opens where it lives', (WidgetTester tester) async {
    // Wide enough for the editors in the test font, whose letters are all square.
    await show(tester, const SearchScreen(), width: 600);
    await find_(tester, 'milk');
    for (final (String title, String kind) in <(String, String)>[
      ('Buy milk', 'Task'),
      ('Milk can', 'Task'),
      ('Milk the idea', 'Goal'),
      ('Drink milk', 'Habit'),
      ('Milk run', 'List'),
    ]) {
      expect(find.descendant(of: find.widgetWithText(ListTile, title), matching: find.text(kind)),
          findsOneWidget);
    }
    expect(find.text('Step of Buy milk'), findsOneWidget);
    expect(find.text('To Do'), findsOneWidget);

    TaskEditorScreen editor() => tester.widget<TaskEditorScreen>(find.byType(TaskEditorScreen));
    await open(tester, 'Buy milk');
    expect(editor().task!.id, 't1');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await open(tester, 'Milk can');
    expect(editor().task!.id, 't1');
    await tester.pageBack();
    await tester.pumpAndSettle();

    await open(tester, 'Milk the idea');
    expect(tester.widget<GoalEditorScreen>(find.byType(GoalEditorScreen)).goal!.id, 'g1');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await open(tester, 'Drink milk');
    expect(tester.widget<HabitDetailScreen>(find.byType(HabitDetailScreen)).habitId, 'h1');
  });

  testWidgets('a list leads back to the tasks, showing that list', (WidgetTester tester) async {
    await show(tester, const TasksScreen());
    app.read(taskFilterProvider.notifier).state = const TaskFilter(horizon: 'today', tagId: 'x');
    app.read(shellTabProvider.notifier).state = ShellTab.more;
    app.listen(shellTabProvider, (_, __) {});
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    await find_(tester, 'milk');
    await open(tester, 'Milk run');
    expect(find.byType(SearchScreen), findsNothing);
    final TaskFilter filter = app.read(taskFilterProvider);
    expect((filter.listId, filter.tagId, filter.horizon), ('l1', null, 'all'));
    expect(app.read(shellTabProvider), ShellTab.tasks);
  });
}
