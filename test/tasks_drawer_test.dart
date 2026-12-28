import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/token_storage.dart';
import 'package:focusflow_mobile/features/tasks/tasks_drawer.dart';
import 'package:focusflow_mobile/models/saved_filter.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/saved_filters_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';

class _NobodySignedIn implements TokenStorage {
  @override
  dynamic noSuchMethod(Invocation i) => Future<String?>.value();
}

class _Views extends SavedFiltersController {
  _Views(super.ref, this.views);
  final List<SavedFilter> views;

  @override
  Future<void> load() async => state = AsyncValue<List<SavedFilter>>.data(views);
}

class _NoTags extends TagsController {
  _NoTags(super.ref);
  @override
  Future<void> load() async {}
}

void main() {
  Future<void> open(WidgetTester tester, List<SavedFilter> views) async {
    tester.view.physicalSize = const Size(800, 2400); // the whole drawer at once
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        tokenStorageProvider.overrideWithValue(_NobodySignedIn()),
        horizonCountsProvider.overrideWithValue(const <String, int>{}),
        allListsProvider.overrideWithValue(const []),
        tagsControllerProvider.overrideWith((Ref ref) => _NoTags(ref)),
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
}
