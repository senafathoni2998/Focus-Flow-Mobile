import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/features/habits/habits_screen.dart';
import 'package:focusflow_mobile/models/habit.dart';
import 'package:focusflow_mobile/providers/habits_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

/// The habits without a server: what is asked of them is noted, and waits as it
/// would without a signal.
class _Habits extends HabitsController {
  _Habits(super.ref, this.rows);
  final List<Habit> rows;
  final List<String> asked = <String>[];

  @override
  Future<List<Habit>> fetch() async => rows;
  @override
  Future<void> saveCopy(List<Habit> rows) async {}

  @override
  Future<SubmitOutcome> checkIn(String id, {num delta = 1, num? total, DateTime? day}) async {
    final String date = '${day ?? 'now'}'.split(' ').first;
    asked.add('$id $date ${total == null ? '' : '=$total '}$delta');
    ref.read(pendingOpsProvider.notifier).update((List<QueuedOp> ops) => <QueuedOp>[
          ...ops,
          QueuedOp(
            id: 'o${ops.length}',
            seq: ops.length + 1,
            kind: OpKind.checkInHabit,
            target: id,
            body: <String, dynamic>{'delta': delta, 'date': date, if (total != null) 'amount': total},
            summary: 's',
            createdAtMs: 0,
          ),
        ]);
    return SubmitOutcome.deferred;
  }

  @override
  Future<SubmitOutcome> delete(String id) async {
    await drop(id);
    return SubmitOutcome.sent;
  }

  /// It is written down first, so the habit is still there for a moment.
  @override
  Future<SubmitOutcome> archive(String id) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await drop(id);
    return SubmitOutcome.sent;
  }
}

Habit habit({
  String id = 'h1',
  Map<String, dynamic>? recent = const <String, dynamic>{'2026-12-26': 1},
  Map<String, dynamic> more = const <String, dynamic>{},
}) =>
    Habit.fromJson(<String, dynamic>{
      'id': id,
      'name': 'Read',
      'icon': '📚',
      if (recent != null) 'recent': recent,
      'stats': <String, dynamic>{
        'day': '2026-12-28',
        'currentStreak': 5,
        'bestStreak': 9,
        'totalDays': 41,
        'monthlyRate': 72,
        'streakUnit': 'day',
      },
      ...more,
    });

void main() {
  late _Habits habits;
  late ProviderContainer app;

  /// Monday, December 28, 2026.
  Future<void> show(WidgetTester tester, Habit row,
      {Size size = const Size(360, 800), double textScale = 1}) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        habitsControllerProvider.overrideWith((Ref ref) => habits = _Habits(ref, <Habit>[row])),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 28, 9)),
      ],
      child: MaterialApp(
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const HabitsScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    app = ProviderScope.containerOf(tester.element(find.byType(HabitsScreen)));
  }

  Future<void> openRead(WidgetTester tester) async {
    await tester.tap(find.text('Read'));
    await tester.pumpAndSettle();
  }

  Finder day(String label) => find.bySemanticsLabel(label);

  Future<void> tapDay(WidgetTester tester, String date) async {
    final Finder cell = find.byKey(ValueKey<String>(date));
    await tester.ensureVisible(cell);
    await tester.tap(cell);
    await tester.pumpAndSettle();
  }

  testWidgets('a habit opens on its figures and the last six weeks', (WidgetTester tester) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await show(tester, habit());
    await openRead(tester);

    for (final String figure in <String>['5d', '9d', '41', '72%']) {
      expect(find.text(figure), findsOneWidget);
    }
    // Whole weeks, from a Sunday to the Saturday of this one.
    expect(find.byKey(const ValueKey<String>('2026-11-22')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('2027-01-02')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('2026-11-21')), findsNothing);
    expect(find.byKey(const ValueKey<String>('2027-01-03')), findsNothing);
    expect(day('Saturday, December 26, done'), findsOneWidget);
    expect(day('Sunday, December 27, not done'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('a server that sends no history gets no calendar', (WidgetTester tester) async {
    await show(tester, habit(recent: null));
    await openRead(tester);
    expect(find.text('72%'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('2026-12-27')), findsNothing);
  });

  testWidgets('a day is ticked and unticked', (WidgetTester tester) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await show(tester, habit());
    await openRead(tester);

    await tapDay(tester, '2026-12-27');
    expect(day('Sunday, December 27, done'), findsOneWidget);
    await tapDay(tester, '2026-12-27');
    expect(day('Sunday, December 27, not done'), findsOneWidget);
    expect(habits.asked, <String>['h1 2026-12-27 1', 'h1 2026-12-27 -1']);
    semantics.dispose();
  });

  testWidgets('a day with more than one check-in is unticked at once', (WidgetTester tester) async {
    await show(tester, habit(recent: <String, dynamic>{'2026-12-26': 3}));
    await openRead(tester);
    await tapDay(tester, '2026-12-26');
    expect(habits.asked, <String>['h1 2026-12-26 -3']);
  });

  testWidgets('a day that has not come cannot be ticked', (WidgetTester tester) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await show(tester, habit());
    await openRead(tester);
    await tapDay(tester, '2026-12-29');
    expect(habits.asked, isEmpty);
    expect(
      tester.getSemantics(day('Tuesday, December 29, not yet')),
      isNot(matchesSemantics(label: 'Tuesday, December 29, not yet', hasTapAction: true)),
    );
    expect(
      tester.getSemantics(day('Tuesday, December 29, not yet')).getSemanticsData().actions,
      0,
    );
    semantics.dispose();
  });

  testWidgets('a day that is not scheduled says and looks so', (WidgetTester tester) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    // Mondays and Wednesdays.
    await show(tester, habit(more: <String, dynamic>{'weekdays': <int>[1, 3]}));
    await openRead(tester);

    expect(day('Sunday, December 27, not done, not scheduled'), findsOneWidget);
    expect(day('Monday, December 21, not done'), findsOneWidget);
    Color? fill(String date) => (tester
            .widget<Container>(find.descendant(
                of: find.byKey(ValueKey<String>(date)), matching: find.byType(Container)))
            .decoration! as BoxDecoration)
        .color;
    expect(fill('2026-12-20'), isNot(fill('2026-12-21')));
    semantics.dispose();
  });

  testWidgets('the amount of a chosen day is set', (WidgetTester tester) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await show(
      tester,
      habit(
        recent: <String, dynamic>{'2026-12-26': 3},
        more: <String, dynamic>{'goalType': 'amount', 'targetAmount': 8, 'unit': 'pages'},
      ),
    );
    await openRead(tester);
    Future<void> press(String button) async {
      await tester.ensureVisible(find.byTooltip(button));
      await tester.tap(find.byTooltip(button));
      await tester.pumpAndSettle();
    }

    // Today until another day is chosen.
    expect(find.text('0 / 8 pages'), findsOneWidget);
    expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.remove)).onPressed, isNull);

    await tapDay(tester, '2026-12-26');
    expect(habits.asked, isEmpty, reason: 'choosing is not ticking');
    expect(find.text('3 / 8 pages'), findsOneWidget);
    await press('More');
    expect(find.text('4 / 8 pages'), findsOneWidget);
    await press('Less');
    await press('Less');
    expect(habits.asked, <String>['h1 2026-12-26 1', 'h1 2026-12-26 -1', 'h1 2026-12-26 -1']);
    expect(day('Saturday, December 26, not done, 2 of 8 pages'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('the tick on the card still only ticks', (WidgetTester tester) async {
    await show(tester, habit());
    await tester.tap(find.byIcon(Icons.radio_button_unchecked));
    await tester.pumpAndSettle();
    expect(habits.asked, <String>['h1 now 1']);
    expect(find.byTooltip('Edit habit'), findsNothing);
  });

  testWidgets('it is edited from there, and deleting leads back to the list',
      (WidgetTester tester) async {
    // Wide enough for the editor in the test font, whose letters are all square.
    await show(tester, habit(), size: const Size(600, 900));
    await openRead(tester);
    await tester.tap(find.byTooltip('Edit habit'));
    await tester.pumpAndSettle();
    expect(find.byType(HabitEditorScreen), findsOneWidget);

    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Edit habit'), findsNothing);
    expect(find.text('No habits yet'), findsOneWidget);
  });

  testWidgets('a habit made offline stays open when the server gives it its id',
      (WidgetTester tester) async {
    await show(tester, habit(id: 'local_1'));
    await openRead(tester);

    app.read(queueIdMapProvider.notifier).state = <String, String>{'local_1': 'srv1'};
    await habits.drop('local_1');
    await habits.fold((List<Habit> rows) => rows.add(habit(id: 'srv1')));
    await tester.pumpAndSettle();

    await tapDay(tester, '2026-12-27');
    expect(habits.asked, <String>['srv1 2026-12-27 1']);
  });

  testWidgets('it fits a small phone with large text', (WidgetTester tester) async {
    await show(
      tester,
      habit(more: <String, dynamic>{
        'name': 'Read a whole chapter of something worth reading',
        'goalType': 'amount',
        'targetAmount': 10000,
        'unit': 'words of French',
      }),
      size: const Size(360, 640),
      textScale: 2,
    );
    await tester.tap(find.textContaining('Read a whole'));
    await tester.pumpAndSettle();
    final Finder cell = find.byKey(const ValueKey<String>('2026-12-27'));
    await tester.scrollUntilVisible(cell, 100, scrollable: find.byType(Scrollable).last);
    expect(tester.getSize(cell).width, greaterThanOrEqualTo(40));
    expect(tester.getSize(cell).height, greaterThanOrEqualTo(40));
    await tester.scrollUntilVisible(find.byTooltip('More'), 200,
        scrollable: find.byType(Scrollable).last);
    expect(tester.takeException(), isNull);
  });

  testWidgets('archiving it goes back to the habits, where it can be undone',
      (WidgetTester tester) async {
    await show(tester, habit());
    await openRead(tester);
    await tester.tap(find.byTooltip('Edit habit'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Archive'));
    await tester.pumpAndSettle();
    expect(find.text('Habit not found'), findsNothing);
    expect(find.byTooltip('New habit'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
  });
}
