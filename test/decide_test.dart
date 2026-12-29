import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/core/review.dart';
import 'package:focusflow_mobile/core/theme.dart';
import 'package:focusflow_mobile/features/dashboard/decide_card.dart';
import 'package:focusflow_mobile/features/tasks/task_editor_screen.dart';
import 'package:focusflow_mobile/models/goal.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

/// What was put off for too long: give it a day, break it up, or let it go. The
/// rules are those of the web's `reviewService.ts`.

/// Monday, December 28, 2026.
final DateTime today = DateTime(2026, 12, 28);

Task task(String id, {Map<String, dynamic> more = const <String, dynamic>{}}) =>
    Task.fromJson(<String, dynamic>{
      'id': id,
      'title': id,
      'status': 'todo',
      'createdAt': '2026-12-01T10:00:00',
      'updatedAt': '2026-12-01T10:00:00',
      ...more,
    });

class _Tasks extends TasksController {
  _Tasks(super.ref, this.rows);
  final List<Task> rows;
  final List<String> did = <String>[];

  @override
  Future<void> load() async => state = AsyncValue<List<Task>>.data(rows);

  TaskChange _note(String what) {
    did.add(what);
    return TaskChange(
      Future<Changed>.value((outcome: SubmitOutcome.sent, recurred: false, canUndo: true)),
      () async => did.add('undo $what'),
    );
  }

  @override
  TaskChange move(String id, DateTime? to) =>
      _note('move $id ${to == null ? 'nowhere' : to.toIso8601String().substring(0, 10)}');
  @override
  TaskChange letGo(String id) => _note('let go $id');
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

List<String> asked(List<Task> tasks) =>
    <String>[for (final Undecided u in undecided(tasks, today)) '${u.task.id}: ${u.why}'];

void main() {
  group('who is asked about', () {
    test('late once more after being put off three times', () {
      List<String> of(int times, String? due) =>
          asked(<Task>[task('a', more: <String, dynamic>{'postponed': times, 'dueDate': due})]);
      expect(of(3, '2026-12-27'), <String>['a: Put off 3 times']);
      expect(of(2, '2026-12-27'), isEmpty);
      // With a day to come, the decision has been made.
      expect(of(3, '2026-12-28'), isEmpty);
      expect(of(3, '2027-01-04'), isEmpty);
    });

    test('late for a week', () {
      expect(asked(<Task>[task('a', more: <String, dynamic>{'dueDate': '2026-12-21'})]),
          <String>['a: Late for 7 days']);
      expect(asked(<Task>[task('a', more: <String, dynamic>{'dueDate': '2026-12-22'})]), isEmpty);
      expect(asked(<Task>[task('a', more: <String, dynamic>{'dueDate': '2026-12-07'})]),
          <String>['a: Late for 3 weeks']);
      expect(asked(<Task>[task('a', more: <String, dynamic>{'dueDate': '2026-10-20'})]),
          <String>['a: Late for 2 months']);
      expect(asked(<Task>[task('a', more: <String, dynamic>{'postponed': 4, 'dueDate': '2026-12-18'})]),
          <String>['a: Put off 4 times, late for 10 days']);
    });

    test('without a day for a month, and left alone that long', () {
      const Map<String, dynamic> long = <String, dynamic>{
        'createdAt': '2026-11-01T10:00:00',
        'updatedAt': '2026-11-01T10:00:00',
      };
      expect(asked(<Task>[task('a', more: long)]), <String>['a: Here for 8 weeks without a day']);
      expect(asked(<Task>[task('a', more: <String, dynamic>{...long, 'updatedAt': '2026-12-20T10:00:00'})]),
          isEmpty);
      expect(asked(<Task>[task('a', more: <String, dynamic>{...long, 'createdAt': '2026-12-20T10:00:00'})]),
          isEmpty);
      // An older server, and one made on this phone, may not say when.
      expect(asked(<Task>[Task.fromJson(<String, dynamic>{'id': 'a', 'title': 'a'})]), isEmpty);
    });

    test('not a step, a series, what is finished or what cannot start yet', () {
      const Map<String, dynamic> late = <String, dynamic>{'dueDate': '2026-12-01'};
      expect(
          asked(<Task>[
            task('step', more: <String, dynamic>{...late, 'parentTaskId': 'x'}),
            task('series', more: <String, dynamic>{...late, 'recurrence': <String, dynamic>{'freq': 'daily'}}),
            task('done', more: <String, dynamic>{...late, 'status': 'completed'}),
            task('dropped', more: <String, dynamic>{...late, 'status': 'wont-do'}),
            task('later', more: <String, dynamic>{...late, 'startDate': '2026-12-29'}),
          ]),
          isEmpty);
    });

    test('those that have waited the longest first', () {
      expect(
          <String>[
            for (final Undecided u in undecided(<Task>[
              task('week', more: <String, dynamic>{'dueDate': '2026-12-21'}),
              task('often', more: <String, dynamic>{'postponed': 5, 'dueDate': '2026-12-27'}),
              task('month', more: <String, dynamic>{'dueDate': '2026-11-20'}),
              task('someday', more: <String, dynamic>{
                'createdAt': '2026-11-01T10:00:00',
                'updatedAt': '2026-11-01T10:00:00',
              }),
            ], today))
              u.task.id,
          ],
          <String>['month', 'often', 'someday', 'week']);
    });
  });

  group('the card', () {
    late _Tasks tasks;

    Future<void> show(WidgetTester tester, List<Task> rows, {double textScale = 1}) async {
      tester.view
        ..physicalSize = const Size(360, 3000)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: <Override>[
          queueFlusherProvider.overrideWithValue(_Queue()),
          tasksControllerProvider.overrideWith((Ref ref) => _Tasks(ref, rows)),
          listsControllerProvider.overrideWith((Ref ref) => _Lists(ref)),
          tagsControllerProvider.overrideWith((Ref ref) => _Tags(ref)),
          allGoalsProvider.overrideWithValue(const <Goal>[]),
          clockProvider.overrideWithValue(() => DateTime(2026, 12, 28, 9)),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          builder: (BuildContext context, Widget? screen) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: screen!,
          ),
          home: const Scaffold(body: SingleChildScrollView(child: DecideCard())),
        ),
      ));
      await tester.pumpAndSettle();
      tasks = ProviderScope.containerOf(tester.element(find.byType(DecideCard)))
          .read(tasksControllerProvider.notifier) as _Tasks;
    }

    List<Task> late(int n) => <Task>[
          for (int i = 1; i <= n; i++)
            task('t$i', more: <String, dynamic>{'dueDate': '2026-12-${(10 + i).toString()}'}),
        ];

    Future<void> tap(WidgetTester tester, Finder what) async {
      await tester.ensureVisible(what);
      await tester.tap(what);
      await tester.pumpAndSettle();
    }

    testWidgets('is not there when there is nothing to decide', (WidgetTester tester) async {
      await show(tester, <Task>[task('a', more: <String, dynamic>{'dueDate': '2026-12-28'})]);
      expect(find.byType(Text), findsNothing);
    });

    testWidgets('shows five, and says how many more', (WidgetTester tester) async {
      await show(tester, late(7));
      expect(find.text('Needs a decision 7'), findsOneWidget);
      expect(find.text('Do it today'), findsNWidgets(5));
      expect(find.text('2 more after these.'), findsOneWidget);
      expect(find.text('Late for 2 weeks'), findsWidgets);
    });

    testWidgets('each way out, with Undo', (WidgetTester tester) async {
      await show(tester, late(4));
      await tap(tester, find.text('Do it today').first);
      expect(tasks.did.last, 'move t1 2026-12-28');
      expect(find.text('"t1" is for today'), findsOneWidget);
      // Decided: it is off the card, also while the figures still say late.
      expect(find.text('t1'), findsNothing);
      await tap(tester, find.text('Undo'));
      expect(tasks.did.last, 'undo move t1 2026-12-28');
      expect(find.text('t1'), findsOneWidget);

      await tap(tester, find.text('Another day').first);
      expect(find.text('Finish'), findsNothing);
      await tap(tester, find.text('Next week'));
      expect(tasks.did.last, 'move t1 2027-01-04');

      await tap(tester, find.text('Let it go').first);
      expect(tasks.did.last, 'let go t2');
      expect(find.text('Let go of "t2"'), findsOneWidget);
      expect(find.text('t2'), findsNothing);
      await tap(tester, find.text('Undo'));
      expect(tasks.did.last, 'undo let go t2');
      expect(find.text('t2'), findsOneWidget);

      await tap(tester, find.text('Break it up').first);
      expect(tester.widget<TaskEditorScreen>(find.byType(TaskEditorScreen)).task!.id, 't2');
    });

    testWidgets('fits a small phone with large text', (WidgetTester tester) async {
      await show(tester, late(3), textScale: 2);
      expect(tester.takeException(), isNull);
    });
  });
}
