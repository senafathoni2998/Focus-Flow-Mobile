import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/l10n.dart';
import 'package:focusflow_mobile/core/offline/goal_overlay.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/core/theme.dart';
import 'package:focusflow_mobile/features/goals/goals_screen.dart';
import 'package:focusflow_mobile/models/goal.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/goals_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';

/// Whether a goal will be there in time, as the server works it out.

Map<String, dynamic> row({
  String type = 'numeric',
  String? unit = 'books',
  Map<String, dynamic>? pace,
  String id = 'g1',
  Map<String, dynamic> more = const <String, dynamic>{},
}) =>
    <String, dynamic>{
      'id': id,
      'title': 'Read',
      'progressType': type,
      'targetValue': 20,
      'currentValue': 5,
      'manualProgress': 40,
      'taskTotal': 10,
      'taskCompleted': 2,
      'unit': unit,
      'status': 'active',
      'progress': <String, dynamic>{'percent': 25, 'isAchieved': false, 'pace': pace},
      ...more,
    };
const Map<String, dynamic> behind =
    <String, dynamic>{'expected': 40, 'behind': 3, 'doneBy': '2027-01-30'};

class _Goals extends GoalsController {
  _Goals(super.ref, this.rows);
  final List<Goal> rows;
  @override
  Future<List<Goal>> fetch() async => rows;
  @override
  Future<void> saveCopy(List<Goal> rows) async {}
}

void main() {
  Goal after(OpKind kind, Map<String, dynamic> body) => applyGoalQueue(
        <Goal>[Goal.fromJson(row(pace: behind))],
        <QueuedOp>[
          QueuedOp(id: 'o', seq: 1, kind: kind, target: 'g1', body: body, summary: 's', createdAtMs: 0),
        ],
        const <String, String>{},
      ).single;

  test('is read and kept', () {
    final GoalPace pace = Goal.fromJson(Goal.fromJson(row(pace: behind)).toJson()).progress.pace!;
    expect((pace.expected, pace.behind, pace.doneBy), (40, 3, '2027-01-30'));
    expect(Goal.fromJson(row()).progress.pace, isNull);
    // An older server says nothing of it.
    expect(Goal.fromJson(<String, dynamic>{'id': 'g', 'progress': <String, dynamic>{'percent': 3}})
        .progress
        .pace, isNull);
  });

  test('is not left next to a figure that it was not worked out from', () {
    expect(after(OpKind.adjustGoalProgress, <String, dynamic>{'delta': 1}).progress.pace, isNull);
    for (final Map<String, dynamic> edit in <Map<String, dynamic>>[
      <String, dynamic>{'targetValue': 30},
      <String, dynamic>{'currentValue': 9},
      <String, dynamic>{'targetDate': '2027-06-01'},
      <String, dynamic>{'progressType': 'manual'},
    ]) {
      expect(after(OpKind.updateGoal, edit).progress.pace, isNull, reason: '$edit');
    }
    expect(after(OpKind.setGoalStatus, <String, dynamic>{'status': 'achieved'}).progress.pace, isNull);
    // A new name changes nothing about it.
    expect(after(OpKind.updateGoal, <String, dynamic>{'title': 'Read more'}).progress.pace!.behind, 3);
  });

  Future<(ProviderContainer, _Goals)> show(WidgetTester tester, List<Map<String, dynamic>> rows,
      {double textScale = 1}) async {
    tester.view
      ..physicalSize = const Size(360, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late _Goals goals;
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        goalsControllerProvider.overrideWith(
            (Ref ref) => goals = _Goals(ref, rows.map(Goal.fromJson).toList())),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 28, 9)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? screen) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: screen!,
        ),
        home: const GoalsScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    return (ProviderScope.containerOf(tester.element(find.byType(GoalsScreen))), goals);
  }

  testWidgets('the card says how far behind, and marks where it would be', (WidgetTester tester) async {
    for (final (Map<String, dynamic> goal, String says) in <(Map<String, dynamic>, String)>[
      (row(pace: behind), '3 books behind, done by Jan 30, 2027 at this pace'),
      (row(pace: <String, dynamic>{'expected': 40, 'behind': 3, 'doneBy': '2026-12-30'}),
          '3 books behind, done by Wed, Dec 30 at this pace'),
      (row(pace: <String, dynamic>{'expected': 40, 'behind': 3, 'doneBy': null}), '3 books behind'),
      (row(pace: <String, dynamic>{'expected': 20, 'behind': 0, 'doneBy': '2027-01-30'}), 'on pace'),
      (row(type: 'tasks', pace: <String, dynamic>{'expected': 40, 'behind': 1}), '1 task behind'),
      (row(type: 'tasks', pace: <String, dynamic>{'expected': 40, 'behind': 2}), '2 tasks behind'),
      (row(type: 'manual', pace: <String, dynamic>{'expected': 40, 'behind': 7}), '7% behind'),
      (row(unit: null, pace: <String, dynamic>{'expected': 40, 'behind': 2}), '2 behind'),
    ]) {
      await show(tester, <Map<String, dynamic>>[goal]);
      expect(find.text(says), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
    await show(tester, <Map<String, dynamic>>[row(pace: behind)]);
    final Rect bar = tester.getRect(find.byType(LinearProgressIndicator));
    final Rect mark = tester.getRect(find.byKey(const ValueKey<String>('expected')));
    expect((mark.center.dx - bar.left) / bar.width, closeTo(0.4, 0.01));
  });

  testWidgets('no pace, no mark', (WidgetTester tester) async {
    await show(tester, <Map<String, dynamic>>[row()]);
    expect(find.byKey(const ValueKey<String>('expected')), findsNothing);
    expect(find.textContaining('pace'), findsNothing);
  });

  testWidgets('what the server answers to a change takes the old one along',
      (WidgetTester tester) async {
    final (ProviderContainer app, _Goals goals) =
        await show(tester, <Map<String, dynamic>>[row(pace: behind)]);
    // A write is answered without the progress.
    goals.upsertFromServer(<String, dynamic>{'id': 'g1', 'currentValue': 6});
    await tester.pumpAndSettle();
    expect(app.read(allGoalsProvider).single.progress.pace, isNull);
    // Unless the server says where it stands now.
    goals.upsertFromServer(<String, dynamic>{
      'id': 'g1',
      'currentValue': 7,
      'progress': <String, dynamic>{
        'percent': 35,
        'isAchieved': false,
        'pace': <String, dynamic>{'expected': 40, 'behind': 1},
      },
    });
    await tester.pumpAndSettle();
    expect(app.read(allGoalsProvider).single.progress.pace!.behind, 1);
    goals.upsertFromServer(<String, dynamic>{'id': 'g1', 'title': 'Read more'});
    await tester.pumpAndSettle();
    expect(app.read(allGoalsProvider).single.progress.pace!.behind, 1);
  });

  // A goal's own colour, amber for one, cannot be read on white.
  testWidgets('the percentage is in a colour for text', (WidgetTester tester) async {
    await show(tester, <Map<String, dynamic>>[
      <String, dynamic>{...row(), 'color': 'amber'},
    ]);
    expect(tester.widget<Text>(find.text('25%')).style!.color,
        AppTheme.light().colorScheme.onSurface);
  });

  testWidgets('fits with large text', (WidgetTester tester) async {
    await show(tester, <Map<String, dynamic>>[row(pace: behind)], textScale: 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a percentage that was set by hand is said once', (WidgetTester tester) async {
    await show(tester, <Map<String, dynamic>>[
      row(type: 'manual', more: <String, dynamic>{
        'progress': <String, dynamic>{'percent': 40, 'isAchieved': false},
      }),
    ]);
    expect(find.text('40%'), findsOneWidget);
  });

  group('the deadline', () {
    Future<void> open(WidgetTester tester, String date, Map<String, dynamic> more) =>
        show(tester, <Map<String, dynamic>>[
          row(more: <String, dynamic>{'targetDate': date, ...more}),
        ]);

    testWidgets('is named while there is something left to do', (WidgetTester tester) async {
      await open(tester, '2026-12-25', const <String, dynamic>{});
      expect(find.text('3d overdue'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await open(tester, '2027-01-07', const <String, dynamic>{});
      expect(find.text('10d left'), findsOneWidget);
    });

    for (final (String name, Map<String, dynamic> more) in <(String, Map<String, dynamic>)>[
      ('its measure is full', <String, dynamic>{
        'progress': <String, dynamic>{'percent': 100, 'isAchieved': true},
      }),
      ('it was marked achieved', <String, dynamic>{'status': 'achieved'}),
    ]) {
      testWidgets('is not when $name', (WidgetTester tester) async {
        for (final String date in <String>['2026-12-25', '2027-01-07']) {
          await open(tester, date, more);
          expect(find.textContaining('overdue'), findsNothing);
          expect(find.textContaining('left'), findsNothing);
          await tester.pumpWidget(const SizedBox());
        }
      });
    }
  });

  testWidgets('decimals are written as the language does', (WidgetTester tester) async {
    final Map<String, dynamic> run = row(unit: 'km', more: <String, dynamic>{
      'currentValue': 42.25,
      'targetValue': 100,
    });
    await show(tester, <Map<String, dynamic>>[run]);
    expect(find.text('42.25 / 100 km'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    L10n.choice = LanguageChoice.id;
    addTearDown(() => L10n.choice = LanguageChoice.phone);
    await show(tester, <Map<String, dynamic>>[run]);
    expect(find.text('42,25 / 100 km'), findsOneWidget);
  });
}
