import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/features/focus/focus_screen.dart';
import 'package:focusflow_mobile/models/focus_session.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';

void main() {
  Future<void> show(WidgetTester tester, {List<Task> tasks = const <Task>[]}) async {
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

  testWidgets('a long title stays on the screen', (WidgetTester tester) async {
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
