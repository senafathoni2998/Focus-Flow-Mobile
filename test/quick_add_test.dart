import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/quick_add.dart';

/// What the web reads in a line, the phone reads too. The cases are a copy of the
/// web's `src/__tests__/lib/quickAdd.cases.json`.

void main() {
  final Map<String, dynamic> shared =
      jsonDecode(File('test/quick_add_cases.json').readAsStringSync()) as Map<String, dynamic>;
  final DateTime now = DateTime.parse(shared['now'] as String);
  final List<String> lists = (shared['lists'] as List<dynamic>).cast<String>();

  group('reads', () {
    for (final Map<String, dynamic> given
        in (shared['cases'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      test(given['text'] as String, () {
        final QuickAdd read = parseQuickAdd(given['text'] as String, now, lists);
        expect(<String, Object?>{
          'title': read.title,
          'tags': read.tags,
          'priority': read.priority,
          'date': read.date,
          'time': read.time,
          'minutes': read.minutes,
          'repeat': read.repeat,
          'interval': read.interval,
          'byWeekday': read.byWeekday,
          'list': read.list,
        }, <String, Object?>{
          'title': given['title'],
          'tags': given['tags'] ?? <String>[],
          'priority': given['priority'],
          'date': given['date'],
          'time': given['time'],
          'minutes': given['minutes'],
          'repeat': given['repeat'],
          'interval': given['interval'],
          'byWeekday': given['byWeekday'],
          'list': given['list'],
        });
        if (given['date'] == null) expect(hasDateHint(read.title), given['ask'] ?? false);
      });
    }
  });

  test('"next friday" stays as it was typed', () {
    final QuickAdd read = parseQuickAdd('Lunch next friday', now);
    expect((read.title, read.date), ('Lunch next friday', null));
  });

  test('a time next to a day that is not read gets none', () {
    final QuickAdd read = parseQuickAdd('Rapat Senin depan jam 9', now);
    expect((read.title, read.date, read.time), ('Rapat Senin depan', null, '09:00'));
  });

  test('a number too large for anything is only a number', () {
    const String line = 'Wait in 99999999999999999999 days';
    expect(parseQuickAdd(line, now).title, line);
    expect(parseQuickAdd('Wait in 99999999999999999999 hours', now).time, isNull);
  });

  test('a day that only a leap year has is not moved into March', () {
    expect(parseQuickAdd('Party 29 feb', DateTime(2028, 3, 1)).date, '2029-02-28');
  });
}
