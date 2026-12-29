import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/token_storage.dart';
import 'package:focusflow_mobile/features/tasks/tasks_drawer.dart';
import 'package:focusflow_mobile/models/saved_filter.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/saved_filters_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

class _NobodySignedIn implements TokenStorage {
  @override
  dynamic noSuchMethod(Invocation i) => Future<String?>.value();
}

class _Views extends SavedFiltersController {
  _Views(super.ref, this.views);
  final List<SavedFilter> views;

  @override
  Future<void> load() async => state = AsyncValue<List<SavedFilter>>.data(views);

  final List<String> saved = <String>[];
  @override
  Future<SavedFilter> create({required String name, required String query}) async {
    saved.add(query);
    return SavedFilter(id: 'v9', name: name, query: query);
  }
}

class _NoTags extends TagsController {
  _NoTags(super.ref);
  @override
  Future<void> load() async {}
}

class _OneTag extends TagsController {
  _OneTag(super.ref);
  @override
  Future<void> load() async =>
      state = AsyncValue<List<Tag>>.data(<Tag>[Tag(id: 'g1', name: 'shop')]);
}

void main() {
  Future<void> open(
    WidgetTester tester,
    List<SavedFilter> views, {
    List<TaskList> lists = const <TaskList>[],
    TagsController Function(Ref ref) tags = _NoTags.new,
  }) async {
    tester.view.physicalSize = const Size(800, 2400); // the whole drawer at once
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        tokenStorageProvider.overrideWithValue(_NobodySignedIn()),
        horizonCountsProvider.overrideWithValue(const <String, int>{}),
        allListsProvider.overrideWithValue(lists),
        tagsControllerProvider.overrideWith(tags),
        savedFiltersControllerProvider.overrideWith((Ref ref) => _Views(ref, views)),
      ],
      child: const MaterialApp(home: Scaffold(body: TasksDrawer())),
    ));
    await tester.pumpAndSettle();
  }

  const SavedFilter week = SavedFilter(id: 'v1', name: 'This week', query: 'horizon=next7days&sort=due');

  testWidgets('a saved view is asked about by its name before it is deleted', (WidgetTester tester) async {
    await open(tester, <SavedFilter>[week]);
    await tester.longPress(find.text('This week'));
    await tester.pumpAndSettle();
    expect(find.text('Delete "This week"? Your tasks are not affected.'), findsOneWidget);
  });

  testWidgets('a list that was made without a signal still stands out once it was sent', (WidgetTester tester) async {
    await open(tester, <SavedFilter>[const SavedFilter(id: 'v2', name: 'At work', query: 'list=l1')],
        lists: <TaskList>[TaskList(id: 'l1', name: 'Work')]);
    final ProviderContainer app = ProviderScope.containerOf(tester.element(find.byType(TasksDrawer)));
    app.read(taskFilterProvider.notifier).state = const TaskFilter(listId: 'local_1');
    app.read(queueIdMapProvider.notifier).state = const <String, String>{'local_1': 'l1'};
    await tester.pump();
    // The view is compared by what would be saved now, so this is about that as well.
    for (final String name in <String>['Work', 'At work']) {
      expect(tester.widget<ListTile>(find.widgetWithText(ListTile, name)).selected, isTrue, reason: name);
    }
  });

  testWidgets('a view of a list is not saved under an id that is about to change', (WidgetTester tester) async {
    await open(tester, <SavedFilter>[]);
    final ProviderContainer app = ProviderScope.containerOf(tester.element(find.byType(TasksDrawer)));
    final _Views views = app.read(savedFiltersControllerProvider.notifier) as _Views;
    Future<void> save() async {
      await tester.tap(find.text('Save current view'));
      await tester.pumpAndSettle();
      if (find.byType(AlertDialog).evaluate().isEmpty) return;
      await tester.enterText(find.byType(TextField), 'At work');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
    }

    app.read(taskFilterProvider.notifier).state = const TaskFilter(listId: 'local_1');
    await tester.pump();
    await save();
    expect(views.saved, isEmpty);
    expect(find.text('This list has not been sent yet, so a view of it cannot be saved.'), findsOneWidget);

    app.read(queueIdMapProvider.notifier).state = const <String, String>{'local_1': 'l1'};
    await tester.pump();
    await save();
    expect(views.saved.single, contains('list=l1'));
  });

  testWidgets('the saved view being looked at stands out', (WidgetTester tester) async {
    await open(tester, <SavedFilter>[week]);
    bool standsOut() =>
        tester.widget<ListTile>(find.widgetWithText(ListTile, 'This week')).selected;
    expect(standsOut(), isFalse);

    final ProviderContainer app = ProviderScope.containerOf(tester.element(find.byType(TasksDrawer)));
    app.read(taskFilterProvider.notifier).state = const TaskFilter(horizon: 'next7days', sort: 'due');
    await tester.pump();
    expect(standsOut(), isTrue);
  });

  // Holding a chip is not something a screen reader says, or anybody guesses.
  testWidgets('a tag has a button to rename or delete it', (WidgetTester tester) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await open(tester, <SavedFilter>[], tags: _OneTag.new);
    final Finder edit = find.byTooltip('Edit tag shop');
    expect(tester.getSemantics(edit), isSemantics(tooltip: 'Edit tag shop', hasTapAction: true));
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(find.text('Edit tag'), findsOneWidget);
    expect(find.text('Delete tag'), findsOneWidget);
    semantics.dispose();
  });

  // Holding it did, and nothing said so.
  testWidgets('a saved view has a button to delete it', (WidgetTester tester) async {
    await open(tester, <SavedFilter>[week]);
    await tester.tap(find.byTooltip('Delete saved view This week'));
    await tester.pumpAndSettle();
    expect(find.text('Delete "This week"? Your tasks are not affected.'), findsOneWidget);
  });
}
