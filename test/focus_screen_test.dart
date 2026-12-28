import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/features/focus/focus_screen.dart';
import 'package:focusflow_mobile/models/focus_session.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';

/// From version 14, Android lets an app ring on the second only after the user has
/// said so, on a page of its own settings. Nobody would find that by themselves.

void main() {
  late bool allowed;

  Future<void> show(WidgetTester tester, {List<Task> tasks = const <Task>[]}) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        (MethodCall c) async => switch (c.method) {
              'canScheduleExactNotifications' => allowed,
              'requestExactAlarmsPermission' => allowed = true,
              _ => null,
            });
    tester.view
      ..physicalSize = const Size(360, 1200)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        allTasksProvider.overrideWith((Ref ref) => tasks),
        recentSessionsProvider.overrideWith((Ref ref) async => <FocusSession>[]),
      ],
      child: const MaterialApp(home: FocusScreen()),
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
}
