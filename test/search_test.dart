import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/search.dart';
import 'package:focusflow_mobile/models/goal.dart';
import 'package:focusflow_mobile/models/habit.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';

/// One search over everything the phone holds.

Task task(String id, String title, {String? notes, String status = 'todo', String? parent}) =>
    Task.fromJson(<String, dynamic>{
      'id': id,
      'title': title,
      'description': notes,
      'status': status,
      'parentTaskId': parent,
    });
Goal goal(String id, String title, {String status = 'active', String? description}) =>
    Goal.fromJson(<String, dynamic>{
      'id': id,
      'title': title,
      'status': status,
      'description': description,
    });
Habit habit(String id, String name) => Habit.fromJson(<String, dynamic>{'id': id, 'name': name});

List<String> ids(List<SearchHit> hits) => <String>[for (final SearchHit h in hits) h.id];

void main() {
  List<SearchHit> search(String q,
          {List<Task> tasks = const <Task>[],
          List<Goal> goals = const <Goal>[],
          List<Habit> habits = const <Habit>[],
          List<TaskList> lists = const <TaskList>[]}) =>
      searchAll(q, tasks: tasks, goals: goals, habits: habits, lists: lists);

  test('needs two characters', () {
    final List<Task> tasks = <Task>[task('a', 'ab')];
    expect(search('a', tasks: tasks), isEmpty);
    expect(search(' a ', tasks: tasks), isEmpty);
    expect(ids(search('ab', tasks: tasks)), <String>['a']);
  });

  test('case and accents do not count, either way round', () {
    final List<Task> tasks = <Task>[
      task('a', 'Crème Brûlée'),
      task('b', 'creme caramel'),
      task('c', 'Cafe\u0301 with Zoë'), // a letter and its accent apart
    ];
    expect(ids(search('CREME', tasks: tasks)), <String>['a', 'b']);
    expect(ids(search('crème', tasks: tasks)), <String>['a', 'b']);
    expect(ids(search('café', tasks: tasks)), <String>['c']);
    expect(ids(search('cafe with', tasks: tasks)), <String>['c']);
    expect(ids(search('zoe', tasks: tasks)), <String>['c']);
  });

  test('a title comes before a note, and open before finished', () {
    final List<Task> tasks = <Task>[
      task('note-done', 'x', notes: 'milk', status: 'completed'),
      task('title-done', 'milk', status: 'wont-do'),
      task('note-open', 'y', notes: 'Milk'),
      task('title-open', 'Buy milk'),
    ];
    expect(ids(search('milk', tasks: tasks)),
        <String>['title-open', 'title-done', 'note-open', 'note-done']);
  });

  test('a step says what it is a step of', () {
    final List<SearchHit> hits = search('bag', tasks: <Task>[
      task('t', 'Buy milk'),
      task('s', 'Find the bag', parent: 't'),
    ]);
    expect(hits.single.subtitle, 'Step of Buy milk');
  });

  test('goals, habits and lists are found by name', () {
    final List<SearchHit> hits = search(
      'read',
      goals: <Goal>[
        goal('g2', 'Read more', status: 'achieved'),
        goal('g1', 'Read daily'),
        goal('g3', 'Other', description: 'read'),
        goal('g4', 'Read once', status: 'archived'),
      ],
      habits: <Habit>[habit('h', 'Reading')],
      lists: <TaskList>[TaskList(id: 'l', name: 'To read')],
    );
    expect(ids(hits), <String>['g1', 'g2', 'h', 'l']);
    expect(hits.map((SearchHit h) => h.kind), <SearchKind>[
      SearchKind.goal,
      SearchKind.goal,
      SearchKind.habit,
      SearchKind.list,
    ]);
  });

  test('at most twenty of a kind, and the best ones', () {
    final List<Task> tasks = <Task>[
      for (int i = 0; i < 25; i++) task('done$i', 'milk', status: 'completed'),
      task('open', 'milk'),
    ];
    final List<SearchHit> hits =
        search('milk', tasks: tasks, habits: <Habit>[habit('h', 'milk')]);
    expect(hits.where((SearchHit h) => h.kind == SearchKind.task), hasLength(20));
    expect(hits.first.id, 'open');
    expect(hits.last.id, 'h');
  });
}
