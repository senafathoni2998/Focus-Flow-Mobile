import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/fake_server.dart';

/// A list and a tag can be given another name and colour, with a connection.

void main() {
  late FakeServer server;
  late Directory disk;

  setUp(() async {
    disk = await emptyDisk();
    server = await FakeServer.start();
    server
      ..put('lists', <String, dynamic>{'id': 'l1', 'name': 'Home', 'color': '#2563eb'})
      ..put('tags', <String, dynamic>{'id': 'g1', 'name': 'shop'})
      ..put('tags', <String, dynamic>{'id': 'g2', 'name': 'work'})
      ..put('tasks', <String, dynamic>{
        'id': 't1',
        'title': 'Buy milk',
        'tags': <Row>[<String, dynamic>{'id': 'g1', 'name': 'shop'}],
      });
  });

  Future<App> open() async {
    final App app = await App.open(server, disk);
    await until(
        () =>
            app.read(tasksControllerProvider).hasValue &&
            app.read(listsControllerProvider).hasValue &&
            app.read(tagsControllerProvider).hasValue,
        'the lists');
    return app;
  }

  List<String> tagsShown(App app) =>
      <String>[for (final Tag t in app.read(allTasksProvider).first.tags) t.name];

  test('a list gets what was changed, and nothing else is sent', () async {
    final App app = await open();
    await app.read(listsControllerProvider.notifier).update('l1', name: 'House');
    await until(() => app.read(allListsProvider).single.name == 'House', 'the new name');
    expect(app.read(allListsProvider).single.color, '#2563eb');
    expect(server.row('lists', 'l1')!['name'], 'House');
  });

  test('a tag has its new name on its tasks at once, and after a restart', () async {
    final App first = await open();
    await first.read(tagsControllerProvider.notifier).rename('g1', name: 'errands', color: '#dc2626');
    expect(tagsShown(first), <String>['errands']);
    expect(first.read(allTasksProvider).first.tags.single.color, '#dc2626');
    await until(
        () => first.read(tagsControllerProvider).value!.any((Tag t) => t.name == 'errands'),
        'the drawer');
    await first.close();
    server.reachable = false;
    expect(tagsShown(await open()), <String>['errands']);
  });

  // The server counts the new name as a change of the tasks that have the tag.
  test('a task with a renamed tag can be edited at once', () async {
    server.counts = true;
    final App app = await open();
    final DateTime before = app.read(allTasksProvider).first.updatedAt!;
    await app.read(tagsControllerProvider.notifier).rename('g1', name: 'errands');
    await until(() => app.read(allTasksProvider).first.updatedAt!.isAfter(before), 'the pull');
    await app.read(tasksControllerProvider.notifier).update(
        't1', <String, dynamic>{'title': 'Renamed'},
        basedOn: app.read(allTasksProvider).first.updatedAt);
    // It may wait a moment for a queue that another answer has just woken.
    await until(() => app.read(pendingOpsProvider).isEmpty, 'the edit to go out');
    expect(app.read(deadOpsProvider), isEmpty);
    expect(server.row('tasks', 't1')!['title'], 'Renamed');
  });

  test('a name that another tag has is refused with what the server says', () async {
    final App app = await open();
    await expectLater(
      app.read(tagsControllerProvider.notifier).rename('g1', name: 'work'),
      throwsA(isA<ApiException>().having((ApiException e) => e.message, 'message',
          'You already have a tag with that name')),
    );
    expect(tagsShown(app), <String>['shop']);
  });

  test('without a connection nothing is changed or queued', () async {
    final App app = await open();
    server.reachable = false;
    for (final Future<void> Function() change in <Future<void> Function()>[
      () => app.read(listsControllerProvider.notifier).update('l1', name: 'House'),
      () => app.read(tagsControllerProvider.notifier).rename('g1', name: 'errands'),
    ]) {
      await expectLater(change(),
          throwsA(isA<ApiException>().having((ApiException e) => e.hadResponse, 'answered', false)));
    }
    expect(app.read(allListsProvider).single.name, 'Home');
    expect(tagsShown(app), <String>['shop']);
    expect(app.read(pendingOpsProvider), isEmpty);
  });

  test('a tag that unsent changes name is not renamed under them', () async {
    final App app = await open();
    server.cut.add('/tasks');
    await app
        .read(tasksControllerProvider.notifier)
        .create(<String, dynamic>{'title': 'Bread', 'tags': <String>['shop']});
    await expectLater(
      app.read(tagsControllerProvider.notifier).rename('g1', name: 'errands'),
      throwsA(isA<ApiException>().having(
          (ApiException e) => e.message, 'message', contains('unsent changes'))),
    );
    expect(server.row('tags', 'g1')!['name'], 'shop');
    // The colour alone changes nothing that they say.
    await app.read(tagsControllerProvider.notifier).rename('g1', color: '#dc2626');
    expect(server.row('tags', 'g1')!['color'], '#dc2626');
  });
}
