import '../models/goal.dart';
import '../models/habit.dart';
import '../models/task.dart';
import '../models/task_list.dart';
import 'constants.dart';
import 'l10n.dart';

/// One search over what the phone holds, so nothing is asked of the server. What a
/// hit says is as on the web (`actions/search.ts`).

const int kMinSearch = 2;
const int _perKind = 20;

enum SearchKind { task, goal, habit, list }

class SearchHit {
  const SearchHit(this.kind, this.id, this.title, {this.subtitle, this.icon});
  final SearchKind kind;
  final String id;
  final String title;
  final String? subtitle;
  final String? icon;
}

/// Each letter with what it is without its accent. Dart has no way to take a letter
/// apart, so these are the Latin ones that are written.
const Map<String, String> _accented = <String, String>{
  'a': 'àáâãäåāăą', 'c': 'çćĉċč', 'd': 'ďđ', 'e': 'èéêëēĕėęě', 'g': 'ĝğġģ', 'h': 'ĥħ',
  'i': 'ìíîïĩīĭįı', 'j': 'ĵ', 'k': 'ķ', 'l': 'ĺļľŀł', 'n': 'ñńņňǹ', 'o': 'òóôõöøōŏő',
  'r': 'ŕŗř', 's': 'śŝşšș', 't': 'ţťŧț', 'u': 'ùúûüũūŭůűų', 'w': 'ŵ', 'y': 'ýÿŷ',
  'z': 'źżž',
};

final Map<int, String> _plainLetters = <int, String>{
  for (final MapEntry<String, String> e in _accented.entries)
    for (final int accented in e.value.runes) accented: e.key,
};

/// [text] as it is compared: without case and accents.
String _fold(String text) {
  final StringBuffer out = StringBuffer();
  for (final int letter in text.toLowerCase().runes) {
    // An accent written after its letter.
    if (letter >= 0x300 && letter <= 0x36f) continue;
    out.write(_plainLetters[letter] ?? String.fromCharCode(letter));
  }
  return out.toString();
}

/// Those of [rows] that have [words] in their title, or else in their note. Titles
/// first, and of each the open before the finished.
List<SearchHit> _best<T>(
  Iterable<T> rows,
  String words, {
  required String Function(T) title,
  required SearchHit Function(T) hit,
  String? Function(T)? note,
  bool Function(T)? finished,
}) {
  final List<List<SearchHit>> ranks = <List<SearchHit>>[[], [], [], []];
  for (final T row in rows) {
    final bool named = _fold(title(row)).contains(words);
    if (!named && !_fold(note?.call(row) ?? '').contains(words)) continue;
    ranks[(named ? 0 : 2) + ((finished?.call(row) ?? false) ? 1 : 0)].add(hit(row));
  }
  return ranks.expand((List<SearchHit> r) => r).take(_perKind).toList();
}

List<SearchHit> searchAll(
  String query, {
  required List<Task> tasks,
  required List<Goal> goals,
  required List<Habit> habits,
  required List<TaskList> lists,
}) {
  final String words = _fold(query.trim());
  if (words.length < kMinSearch) return const <SearchHit>[];
  final Map<String, String> titles = <String, String>{for (final Task t in tasks) t.id: t.title};
  return <SearchHit>[
    ..._best<Task>(
      tasks,
      words,
      title: (Task t) => t.title,
      note: (Task t) => t.description,
      finished: (Task t) => t.isTerminal,
      hit: (Task t) => SearchHit(SearchKind.task, t.id, t.title,
          subtitle: titles[t.parentTaskId] != null
              ? tr('Step of {title}', {'title': titles[t.parentTaskId]})
              : switch (kStatusLabels[t.status]) {
                  final String status => tr(status),
                  null => null,
                }),
    ),
    ..._best<Goal>(
      goals.where((Goal g) => g.status != 'archived'),
      words,
      title: (Goal g) => g.title,
      finished: (Goal g) => g.status == 'achieved',
      hit: (Goal g) => SearchHit(SearchKind.goal, g.id, g.title,
          subtitle: tr(g.status == 'achieved' ? 'Achieved' : 'Active'), icon: g.icon),
    ),
    ..._best<Habit>(
      habits,
      words,
      title: (Habit h) => h.name,
      hit: (Habit h) => SearchHit(SearchKind.habit, h.id, h.name, icon: h.icon),
    ),
    ..._best<TaskList>(
      lists,
      words,
      title: (TaskList l) => l.name,
      hit: (TaskList l) => SearchHit(SearchKind.list, l.id, l.name),
    ),
  ];
}
