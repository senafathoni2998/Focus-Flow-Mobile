import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/features/focus/focus_button.dart';
import 'package:focusflow_mobile/features/focus/focus_screen.dart';
import 'package:focusflow_mobile/features/focus/spiral.dart';
import 'package:focusflow_mobile/models/focus_session.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/user.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';

/// From version 14, Android lets an app ring on the second only after the user has
/// said so, on a page of its own settings. Nobody would find that by themselves.

class _At extends FocusController {
  _At(super.ref, FocusState at) {
    state = at;
  }
}

void main() {
  late bool allowed;

  Future<void> show(WidgetTester tester,
      {List<Task> tasks = const <Task>[],
      Size size = const Size(360, 1200),
      double textScale = 1,
      int focusMin = 25,
      FocusState? state,
      DateTime? now,
      List<FocusSession> sessions = const <FocusSession>[],
      Widget home = const FocusScreen()}) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        (MethodCall c) async => switch (c.method) {
              'canScheduleExactNotifications' => allowed,
              'requestExactAlarmsPermission' => allowed = true,
              _ => null,
            });
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        allTasksProvider.overrideWith((Ref ref) => tasks),
        recentSessionsProvider.overrideWith((Ref ref) async => sessions),
        if (now != null) clockProvider.overrideWithValue(() => now),
        focusSettingsProvider.overrideWith((Ref ref) => FocusSettings(focusMin: focusMin)),
        if (state != null) focusControllerProvider.overrideWith((Ref ref) => _At(ref, state)),
      ],
      child: MaterialApp(
        builder: (BuildContext context, Widget? screen) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: screen!,
        ),
        home: home,
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('asks for leave to ring on time, until it has it', (WidgetTester tester) async {
    allowed = false;
    await show(tester);
    expect(find.textContaining('minutes late'), findsOneWidget);

    await tester.tap(find.text('Allow alarms'));
    await tester.pumpAndSettle();
    expect(find.textContaining('minutes late'), findsNothing);
    expect(find.text('Allow alarms'), findsNothing);
  });

  testWidgets('does not bother who gave it already', (WidgetTester tester) async {
    allowed = true;
    await show(tester);
    expect(find.text('Allow alarms'), findsNothing);
  });

  testWidgets('a long title stays on the screen', (WidgetTester tester) async {
    allowed = true;
    final Task task = Task.fromJson(<String, dynamic>{
      'id': 't1',
      'title': 'Write to the tax office about the letter that came back in November',
    });
    await show(tester, tasks: <Task>[task]);
    await tester.tap(find.text('Nothing in particular'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(task.title).last);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull); // "A RenderFlex overflowed by 311 pixels on the right"
    expect(tester.getRect(find.byIcon(Icons.arrow_drop_down)).right, lessThan(360));
  });

  SpiralPainter painter(WidgetTester tester) =>
      tester.widget<CustomPaint>(find.byKey(const ValueKey<String>('spiral'))).painter!
          as SpiralPainter;

  testWidgets('is called what the menu calls it, and shows the spiral of the mark',
      (WidgetTester tester) async {
    allowed = true;
    await show(tester);
    expect(find.widgetWithText(AppBar, 'Focus timer'), findsOneWidget);
    expect(find.text('25:00'), findsOneWidget);
    expect(painter(tester).part, 0);
    expect(tester.getTopLeft(find.text('25:00')).dy,
        greaterThan(tester.getBottomLeft(find.byKey(const ValueKey<String>('spiral'))).dy - 1));
  });

  testWidgets('fits a small phone with large text', (WidgetTester tester) async {
    allowed = true;
    await show(tester, size: const Size(320, 1600), textScale: 2);
    expect(tester.takeException(), isNull);
  });

  test('the spiral is drawn from the outside in, and again only for another time', () {
    const SpiralPainter half = SpiralPainter(part: 0.5, line: Colors.grey, done: Colors.blue);
    expect(
        half.shouldRepaint(
            const SpiralPainter(part: 0.5, line: Colors.grey, done: Colors.blue)),
        isFalse);
    expect(
        half.shouldRepaint(
            const SpiralPainter(part: 0.4, line: Colors.grey, done: Colors.blue)),
        isTrue);
    expect(SpiralPainter.path(0).getBounds(), Rect.zero);
    // It starts on the left, at 0.43 of the square from the middle of its 288.
    final Rect start = SpiralPainter.path(0.02).getBounds();
    expect(start.center.dx, lessThan(40));
    // The whole line stays inside the square (the bounds of an arc are generous).
    final Rect whole = SpiralPainter.path(1).getBounds();
    expect(whole.left, greaterThanOrEqualTo(-1));
    expect(whole.top, greaterThanOrEqualTo(0));
    expect(whole.right, lessThanOrEqualTo(288));
    expect(whole.bottom, lessThanOrEqualTo(288));
    // Inside the line where it starts, and neither in a corner nor between two turns.
    // Points of the web's `spiralPath`: its first one, and the way from there inwards.
    expect(SpiralPainter.path(1).contains(const Offset(20.2, 144)), isTrue);
    expect(SpiralPainter.path(1).contains(const Offset(10, 10)), isFalse);
    expect(SpiralPainter.path(1).contains(const Offset(45, 144)), isFalse);
  });

  // Up to four hours. The hours used to be left out, so an hour was "00:00".
  for (final (int minutes, String says) in <(int, String)>[(25, '25:00'), (60, '60:00'), (90, '90:00'), (240, '240:00')]) {
    testWidgets('a session of $minutes minutes is $says', (WidgetTester tester) async {
      allowed = true;
      await show(tester, focusMin: minutes);
      expect(find.text(says), findsOneWidget);
    });
  }

  group('the button to the timer', () {
    Future<void> bar(WidgetTester tester, FocusState state) async {
      allowed = true;
      await show(tester, state: state, home: Scaffold(appBar: AppBar(actions: const <Widget>[FocusButton()])));
    }

    testWidgets('is only that while no session is under way', (WidgetTester tester) async {
      await bar(tester, const FocusState(remaining: Duration(minutes: 25)));
      expect(find.byTooltip('Focus timer'), findsOneWidget);
      expect(find.textContaining(':'), findsNothing);
    });

    for (final (FocusPhase phase, IconData icon) in <(FocusPhase, IconData)>[
      (FocusPhase.running, Icons.timer_outlined),
      (FocusPhase.paused, Icons.pause),
    ]) {
      testWidgets('says what is left of one that is ${phase.name}', (WidgetTester tester) async {
        await bar(tester, FocusState(phase: phase, remaining: const Duration(minutes: 74, seconds: 8)));
        expect(find.text('74:08'), findsOneWidget);
        expect(find.byIcon(icon), findsOneWidget);
        expect(tester.getSize(find.byType(IconButton)), const Size(48, 48));
        await tester.tap(find.byType(FocusButton));
        await tester.pumpAndSettle();
        expect(find.byType(FocusScreen), findsOneWidget);
      });
    }
  });

  // As many as Overview counts. The server sends those of seven times 24 hours.
  testWidgets('seven days are today and the six before it', (WidgetTester tester) async {
    allowed = true;
    FocusSession done(DateTime from) => FocusSession(
          id: '$from',
          type: 'pomodoro',
          duration: 1500,
          status: 'completed',
          startTime: from,
          endTime: from.add(const Duration(minutes: 25)),
        );
    await show(tester, now: DateTime(2026, 12, 28, 18), sessions: <FocusSession>[
      done(DateTime(2026, 12, 28, 9)),
      done(DateTime(2026, 12, 22, 0, 5)),
      done(DateTime(2026, 12, 21, 23, 50)),
    ]);
    expect(find.text('2 pomodoros · 50 min'), findsOneWidget);
  });
}
