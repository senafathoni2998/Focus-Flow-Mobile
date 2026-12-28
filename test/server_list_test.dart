import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/models/goal.dart';
import 'package:focusflow_mobile/models/habit.dart';
import 'package:focusflow_mobile/models/saved_filter.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/providers/goals_provider.dart';
import 'package:focusflow_mobile/providers/habits_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/saved_filters_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/fake_server.dart';

/// What each list holds when a change lands around the request that loads it.
///
/// An app opened with unsent changes sends them while its lists are still on the
/// way. A list that took the first change for the whole answer showed that one
/// row and nothing else, until something made it load again.

class _Case {
  const _Case(this.collection, this.path, this.label, this.shown, this.merge, this.refresh);

  final String collection;
  final String path;

  /// The field that carries a row's name.
  final String label;
  final List<String>? Function(App app) shown;
  final void Function(App app, List<Row> rows, Set<String> deleted) merge;
  final Future<void> Function(App app) refresh;

  Row row(String id, String name) => <String, dynamic>{
        'id': id,
        label: name,
        'updatedAt': '2026-12-27T12:00:00.000Z', // later than anything the server wrote
      };
}

final List<_Case> _cases = <_Case>[
  _Case(
    'tasks', '/tasks', 'title',
    (App app) =>
        app.read(tasksControllerProvider).valueOrNull?.map((Task t) => t.title).toList(),
    (App app, List<Row> rows, Set<String> deleted) => app
        .read(tasksControllerProvider.notifier)
        .applyServerDelta(rows, deleted, full: false),
    (App app) => app.read(tasksControllerProvider.notifier).refresh(),
  ),
  _Case(
    'lists', '/lists', 'name',
    (App app) =>
        app.read(listsControllerProvider).valueOrNull?.map((TaskList l) => l.name).toList(),
    (App app, List<Row> rows, Set<String> deleted) => app
        .read(listsControllerProvider.notifier)
        .applyServerDelta(rows, deleted, full: false),
    (App app) => app.read(listsControllerProvider.notifier).refresh(),
  ),
  _Case(
    'tags', '/tags', 'name',
    (App app) =>
        app.read(tagsControllerProvider).valueOrNull?.map((Tag t) => t.name).toList(),
    (App app, List<Row> rows, Set<String> deleted) => app
        .read(tagsControllerProvider.notifier)
        .applyServerDelta(rows, deleted, full: false),
    (App app) => app.read(tagsControllerProvider.notifier).refresh(),
  ),
  _Case(
    'goals', '/goals', 'title',
    (App app) =>
        app.read(goalsControllerProvider).valueOrNull?.map((Goal g) => g.title).toList(),
    (App app, List<Row> rows, Set<String> deleted) => app
        .read(goalsControllerProvider.notifier)
        .applyServerDelta(rows, deleted, full: false),
    (App app) => app.read(goalsControllerProvider.notifier).refresh(),
  ),
  _Case(
    'habits', '/habits', 'name',
    (App app) =>
        app.read(habitsControllerProvider).valueOrNull?.map((Habit h) => h.name).toList(),
    (App app, List<Row> rows, Set<String> deleted) => app
        .read(habitsControllerProvider.notifier)
        .applyServerDelta(rows, deleted, full: false),
    (App app) => app.read(habitsControllerProvider.notifier).refresh(),
  ),
  _Case(
    'savedFilters', '/saved-filters', 'name',
    (App app) => app
        .read(savedFiltersControllerProvider)
        .valueOrNull
        ?.map((SavedFilter f) => f.name)
        .toList(),
    (App app, List<Row> rows, Set<String> deleted) => app
        .read(savedFiltersControllerProvider.notifier)
        .applyServerDelta(rows, deleted, full: false),
    (App app) => app.read(savedFiltersControllerProvider.notifier).refresh(),
  ),
];

/// What each controller shows, whatever put it there: the first load, a change
/// that crossed it on the way, or the copy on disk after a restart.
void main() {
  late FakeServer server;
  late Directory disk;

  setUp(() async {
    disk = await emptyDisk();
    server = await FakeServer.start();
  });

  for (final _Case list in _cases) {
    group(list.collection, () {
      setUp(() {
        for (final (int i, String name) in <String>['One', 'Two', 'Three'].indexed) {
          server.put(list.collection, <String, dynamic>{'id': '${i + 1}', list.label: name});
        }
      });

      int asked() => server.asked.where((String r) => r == 'GET ${list.path}').length;

      test('are all there after a plain load', () async {
        final App app = await App.open(server, disk);
        await until(() => list.shown(app) != null, 'the list');

        expect(list.shown(app), <String>['One', 'Two', 'Three']);
      });

      test('a change that comes first does not pass for the whole list', () async {
        final void Function() release = server.hold(list.path);
        final App app = await App.open(server, disk);
        expect(list.shown(app), isNull);
        await until(() => asked() == 1, 'the list to be asked for');

        list.merge(app, <Row>[list.row('2', 'Changed')], <String>{'3'});
        release();
        await until(() => list.shown(app) != null, 'the list');

        expect(list.shown(app), <String>['One', 'Changed']);
      });

      test('an answer already on its way is not thrown away for a change', () async {
        final App app = await App.open(server, disk);
        await until(() => list.shown(app) != null, 'the list');

        server.put(list.collection, <String, dynamic>{'id': '4', list.label: 'From the web'});
        final void Function() release = server.hold(list.path);
        final Future<void> refreshed = list.refresh(app);
        await until(() => asked() == 2, 'the list to be asked for again');
        server
          ..put(list.collection, list.row('2', 'Changed'))
          ..remove(list.collection, '3');
        list.merge(app, <Row>[list.row('2', 'Changed')], <String>{'3'});
        expect(list.shown(app), <String>['One', 'Changed'], reason: 'shown at once');
        release();
        await refreshed;

        expect(list.shown(app), <String>['One', 'Changed', 'From the web']);

        // Up to date as far as GET /sync goes, so closing the app pulls nothing.
        await app.read(queueFlusherProvider).advanceSyncCursor('2026-12-27T13:00:00.000Z');
        await app.close();
        server.reachable = false;
        final App again = await App.open(server, disk);
        await until(() => list.shown(again) != null, 'the copy on disk');
        expect(list.shown(again), <String>['One', 'Changed', 'From the web']);
      });

      test('a change is not applied again to a list asked for after it', () async {
        final App app = await App.open(server, disk);
        await until(() => list.shown(app) != null, 'the list');

        final void Function() release = server.hold(list.path);
        final Future<void> refreshed = list.refresh(app);
        await until(() => asked() == 2, 'the list to be asked for again');
        list.merge(app, <Row>[list.row('2', 'Changed')], <String>{});
        server.put(list.collection, <String, dynamic>{
          ...list.row('2', 'Changed once more'),
          'updatedAt': '2026-12-27T12:30:00.000Z',
        });
        await list.refresh(app);
        release();
        await refreshed;

        expect(list.shown(app), <String>['One', 'Changed once more', 'Three']);
      });
    });
  }
}
