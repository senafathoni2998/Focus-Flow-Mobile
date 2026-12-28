import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/models/goal.dart';
import 'package:focusflow_mobile/models/habit.dart';
import 'package:focusflow_mobile/models/saved_filter.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/dashboard_provider.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/goals_provider.dart';
import 'package:focusflow_mobile/providers/habits_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/saved_filters_provider.dart';
import 'package:focusflow_mobile/providers/server_pull.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';
import 'package:focusflow_mobile/providers/write_queue_provider.dart';

import 'support/fake_server.dart';

/// Hearing about what was changed somewhere else, and keeping it.

void main() {
  late FakeServer server;
  late Directory disk;

  setUp(() async {
    disk = await emptyDisk();
    server = await FakeServer.start();
    server
      ..put('lists', <String, dynamic>{'id': 'l1', 'name': 'Work'})
      ..put('tags', <String, dynamic>{'id': 'g1', 'name': 'errands'})
      ..put('savedFilters', <String, dynamic>{'id': 'f1', 'name': 'This week', 'query': 'due=next7days'})
      ..put('tasks', <String, dynamic>{
        'id': 't1',
        'title': 'Buy milk',
        'listId': 'l1',
        'tags': <Row>[
          <String, dynamic>{'id': 'g1', 'name': 'errands'},
          <String, dynamic>{'id': 'g2', 'name': 'home'},
        ],
      })
      ..put('tasks', <String, dynamic>{'id': 't2', 'title': 'Call the bank'});
  });

  List<Task>? tasksIn(App app) => app.read(tasksControllerProvider).valueOrNull;
  List<String>? titles(App app) =>
      tasksIn(app)?.map((Task t) => t.title).toList();
  List<String>? lists(App app) =>
      app.read(listsControllerProvider).valueOrNull?.map((TaskList l) => l.name).toList();
  List<String>? tags(App app) =>
      app.read(tagsControllerProvider).valueOrNull?.map((Tag t) => t.name).toList();
  List<String>? views(App app) => app
      .read(savedFiltersControllerProvider)
      .valueOrNull
      ?.map((SavedFilter f) => f.name)
      .toList();

  bool hasLoaded(App app) => ![
        titles(app),
        lists(app),
        tags(app),
        views(app),
        app.read(habitsControllerProvider).valueOrNull,
        app.read(goalsControllerProvider).valueOrNull,
      ].contains(null);

  /// Open the app and wait for its lists.
  Future<App> open() async {
    final App app = await App.open(server, disk);
    await until(() => hasLoaded(app), 'the lists');
    return app;
  }

  /// What the app does when it comes back to the front.
  Future<void> pull(App app) => app.read(serverPullProvider).pull();

  /// Until nothing on screen is waiting to be sent any more.
  Future<void> sent(App app) =>
      until(() => app.read(pendingOpsProvider).isEmpty, 'the queue to empty');

  List<String> syncs() => server.asked.where((String r) => r.startsWith('GET /sync')).toList();

  test('what was added, changed and deleted elsewhere is there after a pull', () async {
    final App app = await open();
    await pull(app);
    server
      ..put('tasks', <String, dynamic>{'id': 't2', 'title': 'Call the bank today'})
      ..put('tasks', <String, dynamic>{'id': 't3', 'title': 'Water the plants'})
      ..remove('tasks', 't1')
      ..put('lists', <String, dynamic>{'id': 'l2', 'name': 'Home'})
      ..remove('lists', 'l1')
      ..remove('savedFilters', 'f1');
    await pull(app);

    expect(titles(app), <String>['Call the bank today', 'Water the plants']);
    expect(lists(app), <String>['Home']);
    expect(views(app), isEmpty);
    expect(server.asked.where((String r) => r == 'GET /tasks'), hasLength(1));
  });

  test('the first pull changes neither the lists nor their order', () async {
    server.put('lists', <String, dynamic>{'id': 'l2', 'name': 'Home'});
    server.put('lists', <String, dynamic>{'id': 'l1', 'name': 'Office'}); // changed last
    server.rows('lists').sort((Row a, Row b) => (a['id'] as String).compareTo(b['id'] as String));
    final App app = await open();
    server.rows('lists').sort( // GET /sync goes by when a row was changed
        (Row a, Row b) => (a['updatedAt'] as String).compareTo(b['updatedAt'] as String));
    await pull(app);

    expect(syncs(), <String>['GET /sync']);
    expect(lists(app), <String>['Office', 'Home']);
  });

  test('nor does an answer that was asked for before it', () async {
    final App app = await open();
    final void Function() release = server.hold('/tasks');
    final Future<void> refreshed = app.read(tasksControllerProvider.notifier).refresh();
    await until(() => server.asked.last == 'GET /tasks', 'the question');
    server.remove('tasks', 't1');
    await pull(app);
    release();
    await refreshed;

    expect(titles(app), <String>['Call the bank']);
  });

  test('what was archived elsewhere leaves the list, though nothing says it is gone', () async {
    server
      ..put('habits', <String, dynamic>{'id': 'h1', 'name': 'Drink water'})
      ..put('goals', <String, dynamic>{'id': 'o1', 'title': 'Read twelve books'});
    final App app = await open();
    expect(app.read(habitsControllerProvider).value, hasLength(1));
    expect(app.read(goalsControllerProvider).value, hasLength(1));
    await pull(app);
    server
      ..put('habits', <String, dynamic>{'id': 'h1', 'archived': true})
      ..put('goals', <String, dynamic>{'id': 'o1', 'status': 'archived'});
    await pull(app);

    expect(app.read(habitsControllerProvider).value, isEmpty);
    expect(app.read(goalsControllerProvider).value, isEmpty);
  });

  test('a focus session finished elsewhere renews what is worked out from it', () async {
    final App app = await open();
    app.read(dashboardControllerProvider);
    await pull(app);
    await until(() => server.asked.contains('GET /analytics'), 'the figures');
    server.asked.clear();
    await pull(app);
    expect(server.asked, hasLength(1), reason: 'GET /sync, and nothing changed');

    server.put('focusSessions', <String, dynamic>{'id': 's1', 'status': 'completed'});
    await pull(app);
    await until(
      () => server.asked.toSet().containsAll(<String>['GET /analytics', 'GET /tasks']),
      'the figures and the tasks',
    );
  });

  test('a deleted task takes its subtasks along', () async {
    server.put('tasks', <String, dynamic>{'id': 't3', 'title': 'Oat, not cow', 'parentTaskId': 't1'});
    final App app = await open();
    final void Function() release = server.hold('/sync'); // before the server gets to say so
    await app.read(tasksControllerProvider.notifier).delete('t1');

    expect(titles(app), <String>['Call the bank']);
    release();
  });

  group('a label', () {
    test('deleted here is off its tasks at once', () async {
      final App app = await open();
      await app.read(tagsControllerProvider.notifier).delete('g1');

      expect(tags(app), isEmpty);
      expect(tasksIn(app)!.first.tags.map((Tag t) => t.name), <String>['home']);
    });

    test('deleted on another phone is off them after a pull', () async {
      final App app = await open();
      await pull(app);
      server.remove('tags', 'g1'); // from a phone: its tasks do not count as changed
      await pull(app);

      expect(tags(app), isEmpty);
      expect(tasksIn(app)!.first.tags.map((Tag t) => t.name), <String>['home']);
    });

    test('already deleted elsewhere can be deleted here without an error', () async {
      final App app = await open();
      server.remove('tags', 'g1');
      await app.read(tagsControllerProvider.notifier).delete('g1');

      expect(tags(app), isEmpty);
    });
  });

  group('a list and a goal', () {
    setUp(() {
      server
        ..put('goals', <String, dynamic>{'id': 'o1', 'title': 'Move house'})
        ..put('tasks', <String, dynamic>{'id': 't1', 'goalId': 'o1'});
    });

    test('deleted here are off their tasks at once', () async {
      final App app = await open();
      server.cut.add('/sync'); // before the server gets to say so
      await app.read(listsControllerProvider.notifier).delete('l1');
      await app.read(goalsControllerProvider.notifier).delete('o1');
      await sent(app);

      expect(tasksIn(app)!.first.listId, isNull);
      expect(tasksIn(app)!.first.goalId, isNull);
    });

    test('deleted elsewhere are off them after a pull', () async {
      final App app = await open();
      await pull(app);
      server // up to v0.2.0 their tasks do not count as changed
        ..remove('lists', 'l1')
        ..remove('goals', 'o1');
      await pull(app);

      expect(tasksIn(app)!.first.listId, isNull);
      expect(tasksIn(app)!.first.goalId, isNull);
    });
  });

  test('a saved view is there once, however the answers cross', () async {
    final App app = await open();
    final void Function() releaseNew = server.hold('/saved-filters');
    final Future<SavedFilter> made = app
        .read(savedFiltersControllerProvider.notifier)
        .create(name: 'Errands', query: 'tag=errands');
    await until(() => server.asked.last == 'POST /saved-filters', 'the new view');
    final void Function() releaseAll = server.hold('/saved-filters');
    final Future<void> refreshed = app.read(savedFiltersControllerProvider.notifier).refresh();
    await until(() => server.asked.last == 'GET /saved-filters', 'the question');
    releaseNew();
    await made;
    releaseAll(); // has it already
    await refreshed;

    expect(views(app), <String>['This week', 'Errands']);
  });

  test('a saved view already deleted elsewhere can be deleted here without an error', () async {
    final App app = await open();
    server.remove('savedFilters', 'f1');
    await app.read(savedFiltersControllerProvider.notifier).delete('f1');

    expect(views(app), isEmpty);
  });

  test('a saved view does not come back while it is being deleted', () async {
    final App app = await open();
    final void Function() release = server.hold('/saved-filters/f1');
    final Future<void> deleted = app.read(savedFiltersControllerProvider.notifier).delete('f1');
    expect(views(app), isEmpty);
    // As the list looked before the deletion reached the server.
    app.read(savedFiltersControllerProvider.notifier).upsertFromServer(
        <String, dynamic>{'id': 'f1', 'name': 'This week', 'query': 'due=next7days'});
    release();
    await deleted;

    expect(views(app), isEmpty);
  });

  test('a list being looked at that is gone makes way for all tasks', () async {
    final App app = await open();
    await pull(app);
    app.read(taskFilterProvider.notifier).state = const TaskFilter(listId: 'l1');
    server.remove('lists', 'l1');
    await pull(app);

    expect(app.read(taskFilterProvider).listId, isNull);
  });

  test('and so does a label', () async {
    final App app = await open();
    await pull(app);
    app.read(taskFilterProvider.notifier).state = const TaskFilter(tagId: 'g1');
    server.remove('tags', 'g1');
    await pull(app);

    expect(app.read(taskFilterProvider).tagId, isNull);
  });

  test('one that is still there stays selected', () async {
    final App app = await open();
    await pull(app);
    app.read(taskFilterProvider.notifier).state = const TaskFilter(listId: 'l1');
    server.remove('tasks', 't2');
    await pull(app);

    expect(app.read(taskFilterProvider).listId, 'l1');
  });

  group('the copy on disk', () {
    test('has the last edit when the app is opened without a signal', () async {
      final App app = await open();
      final SubmitOutcome sent = await app
          .read(tasksControllerProvider.notifier)
          .update('t2', <String, dynamic>{'title': 'Call the bank today'});
      expect(sent, SubmitOutcome.sent);
      await until(() => syncs().length == 1, 'the pull after it');
      await pull(app);
      await app.close();

      server.reachable = false;
      expect(titles(await open()), <String>['Buy milk', 'Call the bank today']);
    });

    test('has what the first pull brought', () async {
      final App app = await open();
      server.put('tasks', <String, dynamic>{'id': 't3', 'title': 'Water the plants'});
      await pull(app);
      await app.close();

      server.reachable = false;
      expect(titles(await open()), hasLength(3));
    });

    test('has what a pull brought, and what it took away', () async {
      final App app = await open();
      await pull(app);
      server
        ..put('tasks', <String, dynamic>{'id': 't3', 'title': 'Water the plants'})
        ..remove('tasks', 't2')
        ..remove('savedFilters', 'f1');
      await pull(app);
      await app.close();

      server.reachable = false;
      final App again = await open();
      expect(titles(again), <String>['Buy milk', 'Water the plants']);
      expect(views(again), isEmpty);
    });

    test('and the pull after it leave nothing out', () async {
      final App app = await open();
      await pull(app);
      server.put('tasks', <String, dynamic>{'id': 't3', 'title': 'Water the plants'});
      await pull(app);
      await app.close();

      server.reachable = false;
      final App again = await open();
      server
        ..reachable = true
        ..put('tasks', <String, dynamic>{'id': 't4', 'title': 'Post the letter'});
      await pull(again);

      expect(titles(again), server.rows('tasks').map((Row r) => r['title']).toList());
    });

    test('is not put back by an answer that was overtaken', () async {
      final App app = await open();
      await pull(app);
      final void Function() release = server.hold('/tasks');
      final Future<void> slow = app.read(tasksControllerProvider.notifier).refresh();
      await until(() => server.asked.last == 'GET /tasks', 'the question');
      server.remove('tasks', 't1');
      await app.read(tasksControllerProvider.notifier).refresh();
      await pull(app); // from here on, nothing says again that it is gone
      release();
      await slow;
      await app.close();

      server.reachable = false;
      expect(titles(await open()), <String>['Call the bank']);
    });

    test('never holds an answer from GET /sync', () async {
      final App app = await open();
      await pull(app);
      await pull(app);
      await app.read(responseCacheProvider).idle;

      expect(syncs(), hasLength(2));
      expect(disk.listSync(recursive: true).where((FileSystemEntity f) => f.path.contains('_sync')), isEmpty);
    });
  });

  /// The signal is back for as long as it takes to send, and gone before the pull.
  /// What is on screen, and on disk, is then all there is to go by.
  group('made without a signal and then sent,', () {
    late App app;

    setUp(() async {
      server
        ..put('goals', <String, dynamic>{
          'id': 'o1',
          'title': 'Read twelve books',
          'progressType': 'manual',
          'manualProgress': 40,
          'taskTotal': 3,
          'progress': <String, dynamic>{'percent': 40},
        })
        ..put('habits', <String, dynamic>{
          'id': 'h1',
          'name': 'Drink water',
          'stats': <String, dynamic>{'currentStreak': 12},
        })
        ..cut.add('/sync');
      app = await open();
      server.reachable = false;
    });

    Future<void> send() async {
      server.reachable = true;
      await app.read(queueFlusherProvider).flush(force: true);
      await sent(app);
      expect(app.read(deadOpsProvider), isEmpty);
    }

    /// Now, and when the app is opened again without a signal.
    Future<void> expectNowAndLater(void Function() check) async {
      check();
      await app.close();
      server.reachable = false;
      app = await open();
      check();
    }

    List<Goal> goals() => app.read(goalsControllerProvider).value!;
    List<Habit> habits() => app.read(habitsControllerProvider).value!;

    test('a deletion does not come undone', () async {
      await app.read(tasksControllerProvider.notifier).delete('t1');
      await app.read(listsControllerProvider.notifier).delete('l1');
      await app.read(goalsControllerProvider.notifier).delete('o1');
      await app.read(habitsControllerProvider.notifier).delete('h1');
      await send();

      await expectNowAndLater(() {
        expect(titles(app), <String>['Call the bank']);
        expect(lists(app), isEmpty);
        expect(goals(), isEmpty);
        expect(habits(), isEmpty);
      });
    });

    test('nor does archiving', () async {
      await app.read(goalsControllerProvider.notifier).setStatus('o1', 'archived');
      await app.read(habitsControllerProvider.notifier).archive('h1');
      await send();

      await expectNowAndLater(() {
        expect(goals(), isEmpty);
        expect(habits(), isEmpty);
      });
    });

    test('something new stays in sight', () async {
      await app.read(goalsControllerProvider.notifier).create(<String, dynamic>{
        'title': 'Run ten kilometres',
        'progressType': 'manual',
        'manualProgress': 60,
      });
      await app
          .read(habitsControllerProvider.notifier)
          .create(<String, dynamic>{'name': 'Stretch'});
      await send();

      await expectNowAndLater(() {
        expect(goals().last.title, 'Run ten kilometres');
        expect(goals().last.progress.percent, 60);
        expect(habits().last.name, 'Stretch');
      });
    });

    test('so does an edit, and what the server worked out before it', () async {
      await app
          .read(goalsControllerProvider.notifier)
          .update('o1', <String, dynamic>{'manualProgress': 80});
      await app
          .read(habitsControllerProvider.notifier)
          .update('h1', <String, dynamic>{'name': 'Drink more water'});
      await send();

      await expectNowAndLater(() {
        expect(goals().single.progress.percent, 80);
        expect(goals().single.taskTotal, 3);
        expect(habits().single.name, 'Drink more water');
        expect(habits().single.stats.currentStreak, 12);
      });
    });

    test('a step of progress is not guessed at', () async {
      // Sent once before, with the answer lost: what the server holds, and what is
      // held here, may have it already.
      await app.read(goalsControllerProvider.notifier).adjustProgress('o1', 5);
      await send();

      expect(goals().single.progress.percent, 40);
    });
  });

  test('back in range, what came off the disk is brought up to date by itself', () async {
    final App app = await open();
    await pull(app);
    await app.close();
    server.reachable = false;
    final App again = await open();
    expect(again.read(servingCacheProvider), isTrue);

    server
      ..reachable = true
      ..put('tasks', <String, dynamic>{'id': 't3', 'title': 'Water the plants'});
    await again.read(reminderRepositoryProvider).due(); // polled every minute
    await until(() => titles(again)!.length == 3, 'the new task');

    expect(again.read(servingCacheProvider), isFalse);
  });

  test('a pull that finds no signal says so, and is made up for later', () async {
    final App app = await open();
    server.reachable = false;
    await pull(app);
    expect(app.read(servingCacheProvider), isTrue);
    expect(titles(app), <String>['Buy milk', 'Call the bank']);

    server
      ..reachable = true
      ..remove('tasks', 't1');
    await app.read(reminderRepositoryProvider).due();
    await until(() => titles(app)!.length == 1, 'the deletion');
  });

  test('and the next one that gets through takes it back', () async {
    final App app = await open();
    server.reachable = false;
    await pull(app);
    server.reachable = true;
    await pull(app);

    expect(app.read(servingCacheProvider), isFalse);
  });

  test('a list that never came is asked for again', () async {
    final void Function() release = server.hold('/tasks');
    final App app = await App.open(server, disk);
    expect(titles(app), isNull);
    await until(() => server.asked.contains('GET /tasks'), 'the question');
    server.reachable = false;
    release();
    await until(() => app.read(tasksControllerProvider).hasError, 'the error');

    server.reachable = true;
    // From the last run: with it, GET /sync leaves out what did not change.
    await app.read(queueFlusherProvider).advanceSyncCursor('2026-12-27T09:59:00.000Z');
    await pull(app);
    await until(() => titles(app) != null, 'the list');

    expect(titles(app), <String>['Buy milk', 'Call the bank']);
  });

  test('a server that cannot answer GET /sync is asked for the lists instead', () async {
    final App app = await open();
    server
      ..syncFailsWith = 500
      ..remove('tasks', 't1')
      ..remove('savedFilters', 'f1');
    await pull(app);
    await until(() => titles(app)!.length == 1 && views(app)!.isEmpty, 'the lists');
  });

  test('and not over and over when one of them does not come', () async {
    final App app = await open();
    server
      ..syncFailsWith = 404 // up to v0.1.4
      ..cut.add('/tags');
    await pull(app);
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(syncs(), hasLength(1));
  });

  group('the next pull starts where', () {
    test('the last one ended', () async {
      final App app = await open();
      await pull(app);
      final String? cursor = app.read(queueFlusherProvider).syncCursor;
      await pull(app);

      expect(syncs(), <String>['GET /sync', 'GET /sync?since=$cursor']);
    });

    test('it did, as long as a list has not arrived to apply it to', () async {
      final App app = await open();
      await pull(app);
      final String? cursor = app.read(queueFlusherProvider).syncCursor;
      final void Function() release = server.hold('/tasks');
      unawaited(app.read(tasksControllerProvider.notifier).load());
      server.put('tasks', <String, dynamic>{'id': 't3', 'title': 'Water the plants'});
      await pull(app);
      expect(app.read(queueFlusherProvider).syncCursor, cursor);

      release();
      await until(() => titles(app)?.length == 3, 'the list');
      await pull(app);
      expect(app.read(queueFlusherProvider).syncCursor, isNot(cursor));
    });
  });

  test('two at once go one after the other', () async {
    final App app = await open();
    final void Function() release = server.hold('/sync');
    final Future<void> both = Future.wait(<Future<void>>[pull(app), pull(app)]);
    await until(() => syncs().length == 1, 'the first');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(syncs(), hasLength(1));
    release();
    await both;

    expect(syncs().last, startsWith('GET /sync?since='));
    expect(syncs(), hasLength(2));
  });

  group('somebody else signing in while an answer is on its way', () {
    setUp(() {
      server.put('tasks', <String, dynamic>{'id': 'x1', 'title': 'Of the other one'}, account: 'u2');
    });

    Future<void> switchAccounts(App app) async {
      await app.read(authControllerProvider.notifier).logout();
      await app.read(authControllerProvider.notifier).login('u2', 'secret');
      await until(() => hasLoaded(app), 'their lists');
    }

    /// What is on screen and on disk for them once the late answer has landed.
    Future<void> expectOnlyTheirs(App app) async {
      await app.read(responseCacheProvider).idle;

      expect(titles(app), <String>['Of the other one']);
      expect(tags(app), isEmpty);
      expect(views(app), isEmpty);
      for (final File f in disk.listSync(recursive: true).whereType<File>()) {
        if (!f.path.contains('u2__')) continue;
        expect(f.readAsStringSync(), isNot(anyOf(contains('milk'), contains('home'))));
      }
    }

    test('sees nothing of a pull', () async {
      final App app = await open();
      await pull(app);
      server.put('tasks', <String, dynamic>{'id': 't3', 'title': 'Buy more milk'});
      final void Function() release = server.hold('/sync');
      final Future<void> pulled = pull(app);
      await until(() => syncs().length == 2, 'the question');
      await switchAccounts(app);
      release();
      await pulled;

      await expectOnlyTheirs(app);
      expect(app.read(queueFlusherProvider).syncCursor, isNull);
    });

    test('nor of a list', () async {
      final App app = await open();
      final void Function() release = server.hold('/tasks');
      final Future<void> refreshed = app.read(tasksControllerProvider.notifier).refresh();
      await until(() => server.asked.last == 'GET /tasks', 'the question');
      await switchAccounts(app);
      release();
      await refreshed;

      await expectOnlyTheirs(app);
    });

    test('nor of a label being deleted', () async {
      server.put('tags', <String, dynamic>{'id': 'g2', 'name': 'home'});
      final App app = await open();
      final void Function() release = server.hold('/tags/g1');
      final Future<void> deleted = app.read(tagsControllerProvider.notifier).delete('g1');
      await until(() => server.asked.last == 'DELETE /tags/g1', 'the question');
      await switchAccounts(app);
      release();
      await deleted;

      await expectOnlyTheirs(app);
    });
  });

  group('an edit', () {
    late App app;
    late Task onScreen; // what the editor was opened with

    setUp(() async {
      app = await open();
      onScreen = tasksIn(app)!.last;
      await pull(app);
    });

    Future<SubmitOutcome> save(String title) => app
        .read(tasksControllerProvider.notifier)
        .update('t2', <String, dynamic>{'title': title}, basedOn: onScreen.updatedAt);

    /// Back in range: send what is waiting, and let the pull after it finish.
    Future<void> send() async {
      server.reachable = true;
      await app.read(queueFlusherProvider).flush(force: true);
      await sent(app);
      await pull(app);
    }

    String title() => server.row('tasks', 't2')!['title'] as String;
    int refused() => app.read(queueFlusherProvider).deadCount;

    test('is held to the version it started from', () async {
      server.put('tasks', <String, dynamic>{'id': 't2', 'title': 'Call the bank today'});
      await pull(app); // back to the app, form still open
      expect(titles(app)!.last, 'Call the bank today');

      await expectLater(save('Bank'), throwsA(isA<ApiException>()));
      expect(title(), 'Call the bank today');
    });

    test('is not refused because of the one before it', () async {
      server.reachable = false;
      expect(await save('Bank'), SubmitOutcome.deferred);
      expect(await save('Bank, before noon'), SubmitOutcome.deferred);
      expect(await save('Bank, before ten'), SubmitOutcome.deferred);
      await send();

      expect(title(), 'Bank, before ten');
      expect(refused(), 0);
    });

    test('is not refused because of one sent while its form was open', () async {
      server.reachable = false;
      await save('Bank');
      await send();
      expect(await save('Bank, before noon'), SubmitOutcome.sent);

      expect(title(), 'Bank, before noon');
    });

    test('goes out as soon as anything else gets through', () async {
      server.reachable = false;
      await save('Bank');
      for (int i = 0; i < 5; i++) {
        await app.read(queueFlusherProvider).flush(force: true); // each wait longer than the last
      }
      server.reachable = true;
      await app.read(reminderRepositoryProvider).due(); // polled every minute

      await until(() => title() == 'Bank', 'the edit to arrive');
    });

    test('is still refused when somebody else came first', () async {
      server.reachable = false;
      await save('Bank');
      await save('Bank, before noon');
      server.put('tasks', <String, dynamic>{'id': 't2', 'title': 'Call the bank today'});
      await send();

      expect(title(), 'Call the bank today');
      expect(refused(), 2);
    });

    test('is still refused when somebody else came in between', () async {
      server.reachable = false;
      await save('Bank');
      await send();
      server.put('tasks', <String, dynamic>{'id': 't2', 'title': 'Call the bank today'});

      await expectLater(save('Bank, before noon'), throwsA(isA<ApiException>()));
      expect(title(), 'Call the bank today');
    });

    for (final (String what, Future<void> Function() tick) in <(String, Future<void> Function())>[
      ('ticking it off', () => app.read(tasksControllerProvider.notifier).complete('t2')),
      (
        'unticking it',
        () => app
            .read(tasksControllerProvider.notifier)
            .update('t2', <String, dynamic>{'status': 'todo'})
      ),
    ]) {
      test('is not refused because of $what just before', () async {
        server.reachable = false;
        await tick();
        await save('Bank');
        await send();

        expect(title(), 'Bank');
        expect(refused(), 0);
      });

      test('is still refused when somebody else came before $what', () async {
        server.reachable = false;
        await tick();
        await save('Bank');
        server.put('tasks', <String, dynamic>{'id': 't2', 'title': 'Call the bank today'});
        await send();

        expect(title(), 'Call the bank today');
        expect(refused(), 1);
      });
    }

    test('that only unticks a task goes through, and leaves the rest alone', () async {
      server.put('tasks', <String, dynamic>{'id': 't2', 'title': 'Call the bank today'});
      final SubmitOutcome sent = await app
          .read(tasksControllerProvider.notifier)
          .update('t2', <String, dynamic>{'status': 'todo'});

      expect(sent, SubmitOutcome.sent);
      expect(title(), 'Call the bank today');
    });
  });
}
