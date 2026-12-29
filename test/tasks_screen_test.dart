import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/horizons.dart';
import 'package:focusflow_mobile/core/theme.dart';
import 'package:focusflow_mobile/features/tasks/tasks_screen.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/session_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';

/// The title says which tasks are shown, so it has to fit beside the buttons.

class _Tasks extends TasksController {
  _Tasks(super.ref);
  @override
  Future<void> load() async => state = const AsyncValue<List<Task>>.data(<Task>[]);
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

class _Focus extends FocusController {
  _Focus(super.ref, FocusState at) {
    state = at;
  }
}

void main() {
  late ProviderContainer app;

  // The test font makes every letter a square, which says nothing about what fits.
  setUpAll(() async {
    final File roboto = File(
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf');
    await (FontLoader('Roboto')
          ..addFont(Future<ByteData>.value(ByteData.sublistView(roboto.readAsBytesSync()))))
        .load();
  });

  Future<void> show(WidgetTester tester, {FocusState focus = const FocusState()}) async {
    tester.view
      ..physicalSize = const Size(360, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        tasksControllerProvider.overrideWith((Ref ref) => _Tasks(ref)),
        listsControllerProvider.overrideWith((Ref ref) => _Lists(ref)),
        tagsControllerProvider.overrideWith((Ref ref) => _Tags(ref)),
        focusControllerProvider.overrideWith((Ref ref) => _Focus(ref, focus)),
      ],
      child: MaterialApp(theme: AppTheme.light(), home: const TasksScreen()),
    ));
    await tester.pumpAndSettle();
    app = ProviderScope.containerOf(tester.element(find.byType(TasksScreen)));
  }

  TaskFilter filter() => app.read(taskFilterProvider);

  Future<void> choose(WidgetTester tester, String item) async {
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(item));
    await tester.pumpAndSettle();
  }

  for (final (String horizon, String title) in <(String, String)>[
    ('next7days', 'Next 7 Days'),
    ('all', 'All Tasks'),
    ('nextMonth', 'Next Month'),
  ]) {
    for (final (String during, FocusState focus) in <(String, FocusState)>[
      ('', const FocusState()),
      (
        ', also during a long focus session',
        const FocusState(phase: FocusPhase.running, remaining: Duration(minutes: 239, seconds: 48)),
      ),
    ]) {
      testWidgets('"$title" is whole on a small phone$during', (WidgetTester tester) async {
        await show(tester, focus: focus);
        app.read(taskFilterProvider.notifier).state = TaskFilter(horizon: horizon);
        await tester.pumpAndSettle();
        final RenderParagraph text = tester.renderObject<RenderParagraph>(
            find.descendant(of: find.byType(AppBar), matching: find.text(title)));
        expect(text.size.width, greaterThanOrEqualTo(text.getMaxIntrinsicWidth(double.infinity)));
      });
    }
  }

  testWidgets('search and the timer are one tap away', (WidgetTester tester) async {
    await show(tester);
    expect(find.byTooltip('Focus timer'), findsOneWidget);
    expect(find.byTooltip('Search'), findsOneWidget);
  });

  testWidgets('the rest is in the menu', (WidgetTester tester) async {
    await show(tester);

    await choose(tester, 'Show completed');
    expect(filter().showCompleted, isTrue);
    await choose(tester, 'Hide completed');
    expect(filter().showCompleted, isFalse);

    final String other = kSortOptions.keys.firstWhere((String k) => k != filter().sort);
    await choose(tester, kSortOptions[other]!);
    expect(filter().sort, other);

    await choose(tester, 'Calendar');
    expect(find.byTooltip('Next month'), findsOneWidget);
    await choose(tester, 'List');
    expect(find.byTooltip('Next month'), findsNothing);

    await choose(tester, 'Filter this view');
    await tester.enterText(find.byType(TextField), 'milk');
    expect(filter().search, 'milk');
  });
}
