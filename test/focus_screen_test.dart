import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/features/focus/focus_screen.dart';
import 'package:focusflow_mobile/features/focus/spiral.dart';
import 'package:focusflow_mobile/models/focus_session.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';

/// From version 14, Android lets an app ring on the second only after the user has
/// said so, on a page of its own settings. Nobody would find that by themselves.

void main() {
  late bool allowed;

  Future<void> show(WidgetTester tester,
      {List<Task> tasks = const <Task>[],
      Size size = const Size(360, 1200),
      double textScale = 1}) async {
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
        recentSessionsProvider.overrideWith((Ref ref) async => <FocusSession>[]),
      ],
      child: MaterialApp(
        builder: (BuildContext context, Widget? screen) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: screen!,
        ),
        home: const FocusScreen(),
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
}
