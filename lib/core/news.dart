import '../models/task.dart';
import 'json.dart';

/// What the check in the background has heard from the server about the tasks, for the app.
///
/// The files of the app are for the app alone, which can be running as well. So the check
/// leaves what it heard in one of its own, and the app puts it in its list before it sets
/// alarms by an older one.
class News {
  const News({
    required this.asOf,
    required this.tasks,
    this.deleted = const <String>{},
    this.full = false,
  });

  /// When the server was asked.
  final DateTime asOf;

  /// Those that have changed since the app had its list, or all of them when it is [full].
  final List<Map<String, dynamic>> tasks;
  final Set<String> deleted;
  final bool full;

  /// Where it is, among the copies of what the server has said.
  static const String key = 'news';

  static News? of(Object? json) => switch (json) {
        {'asOf': final int asOf, 'tasks': final Object? tasks} => News(
            asOf: DateTime.fromMillisecondsSinceEpoch(asOf),
            tasks: asMapList(tasks),
            deleted: (json['deleted'] as List<Object?>? ?? const <Object?>[]).whereType<String>().toSet(),
            full: json['full'] == true,
          ),
        _ => null,
      };

  Map<String, dynamic> toJson() => <String, dynamic>{
        'asOf': asOf.millisecondsSinceEpoch,
        'tasks': tasks,
        'deleted': deleted.toList(),
        'full': full,
      };

  /// The tasks as the server has them, by this and by the [rows] that the app has.
  List<Task> over(List<Map<String, dynamic>> rows) => <String, Task>{
        for (final Task t in <Map<String, dynamic>>[if (!full) ...rows, ...tasks].map(Task.fromJson))
          if (!deleted.contains(t.id)) t.id: t,
      }.values.toList();
}
