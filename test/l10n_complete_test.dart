import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/indonesian.dart';
import 'package:focusflow_mobile/core/l10n.dart';

/// Reads the source, so that a text that does not go through `tr()`, or that has no
/// Indonesian, is found here and not by somebody who reads Indonesian.
///
/// There is no analyzer to lean on, so this takes the source apart itself: far enough
/// to know a string from a comment, what is in one, and what it is an argument of.
///
/// - On the screens (features/, widgets/, app.dart) every string with a letter in it
///   has to be what `tr()` says, or be one of the few below that is no text.
/// - Elsewhere (core/, providers/, data/, models/) every string that reads as prose
///   has to have Indonesian, for it may end up on the screen, where `tr.said` says it.

/// No texts: what is said to the server, or what the code tells things apart by.
const Set<String> _code = <String>{
  'todo', 'completed', 'wont-do', 'pomodoro', 'inbox', 'list', 'tag', 'active', 'archived', 'achieved',
  'manual', 'numeric', 'tasks', 'daily', 'weekly', 'specific', 'achieve', 'amount', 'primary',
  'completion', 'due', 'until', 'times', 'never', 'interval', 'week', 'today', 'all',
  'low', 'high', 'medium', 'filter', 'view:', 'view:{}', 'retry', 'copy', 'discard',
  'en', 'id', 'in-progress', 'next7days', 'monthly', 'targetValue', 'targetAmount', 'currentValue', 'unit',
  'manualProgress', 'http', 'title', 'description', 'priority', 'dueDate', 'listId', 'goalId', 'tags', 'reminders',
  'startDate', 'recurrence', 'parentTaskId', 'timeEstimateMin', 'status', 'name', 'icon', 'color',
  'swipe-{}', 'account {}', 'hours {}', 'every {}', 'ends {}{}',
  'add on today', 'add on upcoming', 'add on tasks', 'add goal', 'add habit',
  'expected', 'focusMin', 'shortBreakMin', 'longBreakMin', 'focusGoalMin',
};

/// The same in both languages.
const Set<String> _same = <String>{
  'FocusFlow', 'FocusFlow Mobile', // the name
  'English', 'Bahasa Indonesia', // each language is named in itself
  'http://10.0.2.2:3000', // an address
  '{}m', '{}h', // never shown: see the colours and durations below
};

/// Tables of keys, which are translated where they are shown.
const Map<String, List<String>> _tables = <String, List<String>>{
  'core/constants.dart': <String>['kStatusLabels', 'kPriorityLabels', 'kRecurrenceLabels'],
  'core/horizons.dart': <String>['kHorizons', 'kSortOptions'],
  'providers/session_provider.dart': <String>['kFocusLabels'],
  'features/shell/shell_page.dart': <String>['enum MorePage'],
  'features/tasks/matrix_view.dart': <String>['_specs ='],
  'features/tasks/name_dialog.dart': <String>['_colours ='],
  'features/tasks/tasks_screen.dart': <String>['(TaskView view, String label, IconData icon) in const'],
  'features/tasks/task_actions.dart': <String>['item(_Choice.'],
  'features/settings/focus_settings_section.dart': <String>['_fields =', '_goal ='],
  'widgets/look_fields.dart': <String>['_colours ='],
};

/// Files whose strings are not for the screen.
const Set<String> _notShown = <String>{
  'core/indonesian.dart', // the translations themselves
  'core/material_indonesian.dart', // and those for Material
  'core/l10n.dart', // the translator, with its patterns and names of days
  'core/quick_add.dart', // words that are read from what somebody types, in both languages
};

/// Prose outside the screens that nobody reads.
const Map<String, String> _unseen = <String, String>{
  'Content-Type': 'a header of a request',
  'Authorization': 'a header of a request',
  'Bearer {}': 'a header of a request',
  'Retry-After': 'a header of a request',
  'Idempotency-Key': 'a header of a request',
  'X-UTC-Offset': 'a header of a request',
  'Invalid password': 'compared with what the server says',
  'not an object': 'written to the log, of a queue file that was set aside',
  'unknown version {}': 'the same',
  'Su': 'kWeekdayLabels: the chips say tr.weekdayChip', 'Mo': 'the same', 'Tu': 'the same',
  'We': 'the same', 'Th': 'the same', 'Fr': 'the same', 'Sa': 'the same',
  'Sunday': 'kWeekdayNames: the English of repeatLabel', 'Monday': 'the same', 'Tuesday': 'the same',
  'Wednesday': 'the same', 'Thursday': 'the same', 'Friday': 'the same', 'Saturday': 'the same',
};

class _Literal {
  _Literal(this.text, this.line);

  /// With `{}` where something is put in.
  String text;
  final int line;

  /// Where it starts and ends in the source without comments.
  int start = 0, end = 0;

  /// Written inside `${…}` of another one.
  bool nested = false;
}

/// The strings of [source], and the source with comments and strings blanked out, so
/// that brackets and names can be counted in it.
(List<_Literal>, String) _read(String source) {
  final List<_Literal> found = <_Literal>[];
  final List<String> bare = source.split('');
  void blank(int from, int to) {
    for (int i = from; i < to; i++) {
      if (bare[i] != '\n') bare[i] = ' ';
    }
  }

  int line(int at) => '\n'.allMatches(source.substring(0, at)).length + 1;

  // Where the code from [i] on ends: at the end, or at the brace that closes `${`.
  int code(int i, {bool inside = false, bool nested = false}) {
    int depth = 0;
    while (i < source.length) {
      if (source.startsWith('//', i)) {
        final int end = source.indexOf('\n', i);
        blank(i, end < 0 ? source.length : end);
        i = end < 0 ? source.length : end;
      } else if (source.startsWith('/*', i)) {
        final int end = source.indexOf('*/', i) + 2;
        blank(i, end);
        i = end;
      } else if (source[i] == "'" || source[i] == '"') {
        final bool raw = i > 0 && source[i - 1] == 'r';
        final String quote = source.startsWith(source[i] * 3, i) ? source[i] * 3 : source[i];
        final int start = raw ? i - 1 : i;
        final _Literal literal = _Literal('', line(i));
        final StringBuffer text = StringBuffer();
        // What of it is code, and so is not blanked.
        final List<(int, int)> put = <(int, int)>[];
        int j = i + quote.length;
        while (!source.startsWith(quote, j)) {
          if (!raw && source[j] == r'\') {
            text.write(source[j + 1] == 'n' ? '\n' : source[j + 1]);
            j += 2;
          } else if (!raw && source.startsWith(r'${', j)) {
            final int from = j + 2;
            j = code(from, inside: true, nested: true) + 1;
            put.add((from, j - 1));
            text.write('{}');
          } else if (!raw && source[j] == r'$') {
            final Match name = RegExp(r'[A-Za-z_]\w*').matchAsPrefix(source, j + 1)!;
            j = name.end;
            text.write('{}');
          } else {
            text.write(source[j++]);
          }
        }
        j += quote.length;
        literal
          ..text = text.toString()
          ..start = start
          ..end = j
          ..nested = nested;
        found.add(literal);
        int at = start;
        for (final (int from, int to) in put) {
          blank(at, from);
          at = to;
        }
        blank(at, j);
        bare[start] = '"'; // one mark where a string was
        i = j;
      } else {
        if (source[i] == '{') depth++;
        if (source[i] == '}') {
          if (inside && depth == 0) return i;
          depth--;
        }
        i++;
      }
    }
    return i;
  }

  code(0);
  final String without = bare.join();
  // 'one ' 'and the rest' is one string.
  found.sort((_Literal a, _Literal b) => a.start.compareTo(b.start));
  final List<_Literal> joined = <_Literal>[];
  for (final _Literal l in found) {
    final _Literal? before = joined.where((_Literal b) => b.nested == l.nested).lastOrNull;
    if (before != null && before.end <= l.start && without.substring(before.end, l.start).trim().isEmpty) {
      before
        ..text = before.text + l.text
        ..end = l.end;
    } else {
      joined.add(l);
    }
  }
  return (joined, without);
}

/// The nearest bracket that is open at [at], and where it is.
(String, int)? _open(String bare, int at) {
  int depth = 0;
  for (int i = at - 1; i >= 0; i--) {
    final String c = bare[i];
    if (')]}'.contains(c)) depth++;
    if ('([{'.contains(c)) {
      if (depth == 0) return (c, i);
      depth--;
    }
  }
  return null;
}

/// What the bracket at [at] is the call of: "tr", "Text", "debugPrint", ''.
String _callee(String bare, int at) {
  final Match? name = RegExp(r'([A-Za-z_][\w.]*)\s*(<[\w<>?, ]*>)?\s*$').firstMatch(bare.substring(0, at));
  return name?[1] ?? '';
}

/// Which argument of `tr(…)` or `tr.count(…)` this is, or null when it is none.
({String call, int argument})? _said(String bare, _Literal l) {
  final (String, int)? open = _open(bare, l.start);
  if (open == null || open.$1 != '(') return null;
  final String call = _callee(bare, open.$2);
  if (call != 'tr' && call != 'tr.count') return null;
  int argument = 0, depth = 0;
  for (int i = open.$2 + 1; i < l.start; i++) {
    if ('([{'.contains(bare[i])) depth++;
    if (')]}'.contains(bare[i])) depth--;
    if (bare[i] == ',' && depth == 0) argument++;
  }
  return (call: call, argument: argument);
}

bool _isCompared(String bare, _Literal l) {
  final String before = bare.substring(0, l.start).trimRight();
  final String after = bare.substring(l.end).trimLeft();
  return before.endsWith('==') || before.endsWith('!=') || after.startsWith('==') || after.startsWith('!=');
}

/// Where a string says what something is, and not something to whoever reads.
bool _isCode(String bare, _Literal l) {
  final String before = bare.substring(0, l.start).trimRight();
  final String after = bare.substring(l.end).trimLeft();
  if (RegExp(r'(\bcase|\bimport|\bexport|\bpart|\bshow)$').hasMatch(before)) return true;
  if (_isCompared(bare, l)) return true;
  // The key of a map: `'title': title`. Not the first side of `a ? 'x' : 'y'`.
  if (after.startsWith(':') && RegExp(r'[{,]$').hasMatch(before)) return true;
  final (String, int)? open = _open(bare, l.start);
  if (open == null) return false;
  final String callee = _callee(bare, open.$2);
  // `op.body['title']`, and not the list `[ 'a', 'b' ]`.
  if (open.$1 == '[') return RegExp(r'[\w)\]?]$').hasMatch(bare.substring(0, open.$2));
  return open.$1 == '(' &&
      <String>['ValueKey', 'RegExp', 'debugPrint', 'MethodChannel', 'DateFormat', 'startsWith'].any(
          (String name) => callee == name || callee.endsWith('.$name'));
}

bool _inTable(String file, String bare, _Literal l) {
  for (final String start in _tables[file] ?? const <String>[]) {
    for (int at = bare.indexOf(start); at >= 0; at = bare.indexOf(start, at + 1)) {
      // To the semicolon or the closing bracket that ends it.
      int depth = 0, i = at;
      for (; i < bare.length; i++) {
        if ('([{'.contains(bare[i])) depth++;
        if (')]}'.contains(bare[i])) depth--;
        if (depth < 0 || bare[i] == ';' && depth == 0) break;
        if (start.startsWith('enum') && bare[i] == ';') break;
      }
      if (l.start > at && l.end <= i) return true;
    }
  }
  return false;
}

final RegExp _letter = RegExp(r'[A-Za-z]');
/// Two words, whatever stands between them ("Next 7 Days", "Focus (minutes)"), or one
/// with a capital.
final RegExp _prose = RegExp(r'[A-Za-z]{2,}[^A-Za-z{}/]* [^A-Za-z{}/]*[A-Za-z]|^[A-Z][a-z]+[.!?…]?$');
final RegExp _blank = RegExp(r'\{(\w*)\}');

Set<String> _blanks(String text) => <String>{for (final Match m in _blank.allMatches(text)) m[1]!};

/// Whether a string with something put into it has Indonesian by way of `tr.said`.
bool _isSaid(String text) {
  if (kIndonesian.containsKey(text) || kIndonesian.containsKey(text.replaceAll('{}', ''))) return true;
  final String like = text.replaceAll('{}', '\u0000');
  return <String>[...kSaidShapes, ...kSummaryShapes]
      .any((String shape) => shape.replaceAll(_blank, '\u0000') == like);
}

/// All that is wrong with [source], a file of lib/.
List<String> problems(String file, String source) {
  final (List<_Literal> literals, String bare) = _read(source);
  final bool screen =
      file.startsWith('features/') || file.startsWith('widgets/') || file == 'app.dart' || file == 'main.dart';
  final List<String> wrong = <String>[];
  void bad(_Literal l, String why) => wrong.add('lib/$file:${l.line}: $why: ${l.text.replaceAll('\n', r'\n')}');

  if (file != 'core/l10n.dart' && !_notShown.contains(file)) {
    for (final Match m in RegExp(r'\bDateFormat\b').allMatches(bare)) {
      wrong.add('lib/$file:${'\n'.allMatches(bare.substring(0, m.start)).length + 1}: '
          'a date that is formatted past the translator (use tr.day and the like)');
    }
  }
  if (_notShown.contains(file)) return wrong;

  for (final _Literal l in literals) {
    final ({String call, int argument})? said = _said(bare, l);
    // `tr(status == 'achieved' ? …)`: what is compared with is not said.
    if (said != null && !_isCompared(bare, l)) {
      // The one of `count` is English alone: Indonesian has only the other.
      if (said.call == 'tr.count' && said.argument == 1) continue;
      final String? indonesian = kIndonesian[l.text];
      if (l.text.contains('{}')) {
        bad(l, 'something is put into the key itself; use {name} and give the value');
      } else if (indonesian == null) {
        bad(l, 'no Indonesian');
      } else {
        // What the call gives has to be what the text asks for.
        final (String, int) open = _open(bare, l.start)!;
        int end = open.$2 + 1;
        for (int depth = 0; end < bare.length; end++) {
          if ('([{'.contains(bare[end])) depth++;
          if (')]}'.contains(bare[end]) && depth-- == 0) break;
        }
        final Set<String> given = <String>{
          if (said.call == 'tr.count') 'n',
          for (final _Literal k in literals)
            if (k.start > l.end && k.end < end && bare.substring(k.end).trimLeft().startsWith(':')) k.text,
        };
        final Set<String> missing = _blanks(l.text).difference(given);
        if (missing.isNotEmpty) bad(l, 'no value is given for ${missing.join(', ')}');
      }
      continue;
    }
    if (!_letter.hasMatch(l.text.replaceAll('{}', '')) || _isCode(bare, l)) continue;
    // What is said where it is shown, with a text to fall back on.
    final (String, int)? within = _open(bare, l.start);
    if (within != null && within.$1 == '(' && _callee(bare, within.$2) == 'tr.said') {
      if (!_isSaid(l.text)) bad(l, 'no Indonesian');
      continue;
    }
    if (_inTable(file, bare, l)) {
      // Words, not the values that stand beside them.
      if (RegExp(r'^[A-Z]| ').hasMatch(l.text) && !kIndonesian.containsKey(l.text) && !_same.contains(l.text)) {
        bad(l, 'no Indonesian');
      }
      continue;
    }
    if (screen) {
      if (!_code.contains(l.text) && !_same.contains(l.text)) bad(l, 'not said by tr()');
    } else if (_prose.hasMatch(l.text) && !_unseen.containsKey(l.text) && !_isSaid(l.text)) {
      bad(l, 'no Indonesian');
    }
  }
  return wrong;
}

void main() {
  final Map<String, String> sources = <String, String>{
    for (final FileSystemEntity f in Directory('lib').listSync(recursive: true))
      if (f is File && f.path.endsWith('.dart')) f.path.substring(4): f.readAsStringSync(),
  };

  test('every text is said in the language of the reader', () {
    final List<String> wrong = <String>[
      for (final MapEntry<String, String> s in sources.entries) ...problems(s.key, s.value),
    ]..sort();
    expect(wrong, isEmpty, reason: '\n${wrong.join('\n')}\n');
  });

  test('the Indonesian asks for the same values as the English', () {
    final List<String> wrong = <String>[
      for (final MapEntry<String, String> e in kIndonesian.entries)
        if (_blanks(e.key).difference(_blanks(e.value)).isNotEmpty ||
            _blanks(e.value).difference(_blanks(e.key)).isNotEmpty ||
            e.value.trim().isEmpty)
          '${e.key} -> ${e.value}',
    ];
    expect(wrong, isEmpty);
  });

  test('every shape has its Indonesian', () {
    expect(<String>[...kSaidShapes, ...kSummaryShapes].where((String s) => !kIndonesian.containsKey(s)), isEmpty);
  });

  group('and it does see a text that is not', () {
    List<String> of(String source, [String file = 'features/x.dart']) => problems(file, source);

    test('wherever it is put', () {
      for (final String source in <String>[
        "Text('Hello there')",
        "IconButton(tooltip: 'Hello')",
        "InputDecoration(labelText: done ? 'done' : 'gone')",
        "showError(context, 'No good')",
        "Semantics(label: 'Open ' '\${task.title}')",
        "tr('{n} due today', {'n': 'some day'})",
        "return 'Half (past) 9 nine';",
        "final x = <String>['hello', 'there']",
      ]) {
        expect(of(source), isNotEmpty, reason: source);
      }
      expect(of("throw ApiException('Something went badly.');", 'providers/x.dart'), isNotEmpty);
      expect(of("return 'Half past nine';", 'core/x.dart'), isNotEmpty);
      expect(of("DateFormat('MMM d').format(day)"), isNotEmpty);
    });

    test('a key without Indonesian, or without its value', () {
      expect(of("tr('Hello there')"), <String>['lib/features/x.dart:1: no Indonesian: Hello there']);
      expect(of("\n\nText(tr('{n} tasks'))"), <String>['lib/features/x.dart:3: no value is given for n: {n} tasks']);
      expect(of("tr('Hello \$name')"), isNotEmpty);
    });

    test('and not where there is nothing to say', () {
      expect(of("// Text('Hello there')\nif (status == 'todo') body['title'] = '\${n}/\${m}';"), isEmpty);
      expect(of("Text(tr(done ? 'Save' : 'Cancel'))"), isEmpty);
    });
  });
}
