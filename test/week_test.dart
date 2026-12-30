import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/recurrence.dart';
import 'package:focusflow_mobile/core/week.dart';
import 'package:focusflow_mobile/models/task.dart';

/// A week as time. The cases are those of the web's `week.test.ts` and, for what
/// comes round again, `recurrence.test.ts`.

const String mon = '2026-12-28';
const String tue = '2026-12-29';
const String wed = '2026-12-30';
const String thu = '2026-12-31';
const String fri = '2027-01-01';
const String sat = '2027-01-02';
const String sun = '2027-01-03';
DateTime d(String day) => DateTime.parse(day);

int made = 0;
Task task(String title, String? due, [int? min = 60, Map<String, dynamic> given = const <String, dynamic>{}]) =>
    Task.fromJson(<String, dynamic>{
      'id': title,
      'title': title,
      'status': 'todo',
      'priority': 'none',
      'order': made += 10,
      'dueDate': due,
      'timeEstimateMin': min,
      ...given,
    });

/// Two hours a day, and Sunday off.
const List<int> hours = <int>[0, 120, 120, 120, 120, 120, 120];
Week week(List<Task> tasks,
        {int left = 120,
        String from = mon,
        String today = mon,
        Map<String, List<String>> later = const <String, List<String>>{}}) =>
    planWeek(
      from: d(from),
      today: d(today),
      tasks: tasks,
      dayMinutes: hours,
      leftToday: left,
      later: <String, List<DateTime>>{
        for (final MapEntry<String, List<String>> e in later.entries) e.key: e.value.map(d).toList(),
      },
    );
List<String> titles(List<Task> tasks) => <String>[for (final Task t in tasks) t.title];
Map<String, String> moves(List<Task> tasks, {int left = 120}) => <String, String>{
      for (final Move m in arrange(week(tasks, left: left)))
        m.task.title: m.to!.toIso8601String().substring(0, 10),
    };

const Map<String, dynamic> high = <String, dynamic>{'priority': 'high'};
const Map<String, dynamic> low = <String, dynamic>{'priority': 'low'};
Map<String, dynamic> every(String freq) => <String, dynamic>{'recurrence': <String, dynamic>{'freq': freq}};

void main() {
  group('what a week holds', () {
    test('has seven days from the first on, over the end of a year, each with its room', () {
      final List<PlannedDay> days = week(<Task>[]).days;
      expect(days.map((PlannedDay p) => p.day),
          <DateTime>[d(mon), d(tue), d(wed), d(thu), d(fri), d(sat), d(sun)]);
      expect(days.map((PlannedDay p) => p.room), <int>[120, 120, 120, 120, 120, 120, 0]);
    });

    test('puts a task on its day, a late one on today, and one without a day aside', () {
      final Week w = week(<Task>[
        task('late', '2026-12-20'),
        task('mon', mon),
        task('tue', tue),
        task('later', '2027-01-04'),
        task('some day', null),
      ]);
      expect(titles(w.days[0].tasks), <String>['late', 'mon']);
      expect(titles(w.days[1].tasks), <String>['tue']);
      expect(titles(w.waiting), <String>['some day']);
      expect(w.days.expand((PlannedDay p) => titles(p.tasks)), isNot(contains('later')));
    });

    test('does not show late ones in a week that comes after this one', () {
      final Week w = week(<Task>[task('late', '2026-12-20'), task('next', '2027-01-05')], from: '2027-01-04');
      expect(w.days.expand((PlannedDay p) => titles(p.tasks)), <String>['next']);
    });

    test('adds up the time that is left, and what comes round again takes its time too', () {
      final Week w = week(<Task>[
        task('half done', mon, 90, <String, dynamic>{'actualMin': 50}),
        task('nobody knows', mon, null),
        task('daily', mon, 15, every('daily')),
      ], later: <String, List<String>>{'daily': <String>[tue, wed]});
      expect(w.days.map((PlannedDay p) => p.minutes), <int>[55, 15, 15, 0, 0, 0, 0]);
      expect(titles(w.days[1].again), <String>['daily']);
      expect(w.days[1].tasks, isEmpty);
    });

    test('has a late one only once today, also when it is due again', () {
      final Week w = week(<Task>[task('daily', '2026-12-26', 15, every('daily'))],
          later: <String, List<String>>{'daily': <String>['2026-12-27', mon, tue]});
      expect(w.days.take(3).map((PlannedDay p) => p.minutes), <int>[15, 15, 0]);
    });

    test('starts with what matters most', () {
      final Week w = week(<Task>[task('b', mon), task('a', mon, 60, high), task('c', mon, 60, low)]);
      expect(titles(w.days[0].tasks), <String>['a', 'c', 'b']);
    });
  });

  test('the time a task takes', () {
    for (final (Map<String, dynamic> given, int? minutes) in <(Map<String, dynamic>, int?)>[
      (<String, dynamic>{'timeEstimateMin': null}, null),
      (<String, dynamic>{'timeEstimateMin': 90}, 90),
      (<String, dynamic>{'timeEstimateMin': 90, 'actualMin': 50}, 40),
      (<String, dynamic>{'timeEstimateMin': 90, 'actualMin': 100}, 0),
      // What was spent on it is of all the times before.
      (<String, dynamic>{'timeEstimateMin': 15, 'actualMin': 400, ...every('daily')}, 15),
    ]) {
      expect(timeLeft(task('x', mon, 60, given)), minutes, reason: '$given');
    }
  });

  test('what is left of today', () {
    DateTime at(int hour, [int minute = 0]) => DateTime(2026, 12, 28, hour, minute);
    for (final (DateTime now, int done, int minutes) in <(DateTime, int, int)>[
      (at(7), 0, 240), // all of it in the morning
      (at(15), 0, 120), // half of it when half the day is over
      (at(9), 180, 60), // no more than what was not used yet
      (at(14, 50), 0, 135), // in quarters of an hour, rounded up
      (at(23), 0, 0),
      (at(9), 300, 0),
    ]) {
      expect(leftToday(240, now, done), minutes, reason: '$now, $done done');
    }
  });

  group('arranging', () {
    test('moves what matters least to the next day with room, and no more than it has to', () {
      expect(
          moves(<Task>[
            task('high', mon, 60, high),
            task('medium', mon, 60, <String, dynamic>{'priority': 'medium'}),
            task('low', mon, 60, low),
            task('tuesday', tue, 90),
          ]),
          <String, String>{'low': wed});
    });

    test('moves the longest of those that matter the same, so that fewer have to move', () {
      expect(moves(<Task>[task('short', mon, 30), task('long', mon, 90), task('middle', mon)]),
          <String, String>{'long': tue});
    });

    test('leaves alone what was put there for a reason', () {
      expect(
          moves(<Task>[
            task('high', mon, 60, high),
            task('under way', mon, 60, <String, dynamic>{'status': 'in-progress'}),
            task('weekly', mon, 60, every('weekly')),
            task('at nine', mon, 60, <String, dynamic>{
              'reminders': <Map<String, dynamic>>[
                <String, dynamic>{'id': 'r', 'triggerAt': '2026-12-28T09:00:00Z'},
              ],
            }),
          ]),
          isEmpty);
    });

    test('moves another one when the first fits nowhere', () {
      expect(moves(<Task>[task('whole day', mon, 200), task('small', mon, 30)]),
          <String, String>{'small': tue});
    });

    test('counts what it has moved already, and days off have no room', () {
      expect(moves(<Task>[for (final String t in <String>['a', 'b', 'c']) task(t, fri, 100)]),
          <String, String>{'a': sat});
      expect(moves(<Task>[task('x', sat, 100), task('y', sat, 100)]), isEmpty);
    });

    test('gives a day to what has none, what matters most first, and takes today while there is room',
        () {
      expect(
          moves(<Task>[
            task('idea', null),
            task('urgent', null, 60, high),
            task('long', null, 120),
            task('monday', mon, 30),
          ], left: 90),
          <String, String>{'urgent': mon, 'idea': tue, 'long': wed});
    });

    test('does not put a task before the day it can start', () {
      expect(
          moves(<Task>[
            task('part to come', null, 60, <String, dynamic>{'startDate': thu}),
            task('late start', mon, 200, <String, dynamic>{'startDate': wed}),
          ]),
          <String, String>{'part to come': thu});
    });

    test('does not guess how long something takes', () {
      expect(moves(<Task>[task('idea', null, null), task('spent', null, 30, <String, dynamic>{'actualMin': 30})]),
          isEmpty);
    });

    test('moves a late one like the others of today', () {
      expect(moves(<Task>[task('late', '2026-12-20'), task('today', mon, 90, low)]),
          <String, String>{'late': tue});
    });

    test('has nothing to do when all fits', () {
      expect(moves(<Task>[task('a', mon, 120), task('b', tue, 120)]), isEmpty);
    });
  });

  group('what comes round again', () {
    DateTime day(int y, int m, int n) => DateTime(y, m, n);
    RecurrenceSummary rule(String freq,
            {int? interval,
            List<int> byWeekday = const <int>[],
            String? mode,
            String? anchor,
            String? until,
            int? count,
            int done = 0}) =>
        RecurrenceSummary(
            freq: freq,
            interval: interval,
            byWeekday: byWeekday,
            anchorMode: mode,
            anchorDate: anchor,
            until: until,
            count: count,
            completedCount: done);
    DateTime? next(RecurrenceSummary r, DateTime from, [DateTime? today]) =>
        nextOccurrence(r, from, today: today)?.date;
    List<String> days(RecurrenceSummary r, DateTime from, DateTime until) => <String>[
          for (final DateTime x in laterOccurrences(r, from, until)) '${x.month}/${x.day}',
        ];

    test('has every date after this one, the last day included', () {
      expect(days(rule('weekly', anchor: mon), d(mon), day(2027, 1, 25)),
          <String>['1/4', '1/11', '1/18', '1/25']);
      expect(days(rule('daily'), d(mon), day(2026, 12, 31)), <String>['12/29', '12/30', '12/31']);
    });

    test('goes on with the series after one that was put off', () {
      expect(days(rule('weekly', anchor: mon), d(wed), day(2027, 1, 25)),
          <String>['1/4', '1/11', '1/18', '1/25']);
    });

    group('of one that is late, as if it were done today:', () {
      final DateTime due = day(2026, 12, 20);
      final DateTime today = day(2026, 12, 29);
      List<String> late(RecurrenceSummary r, [DateTime? from]) => <String>[
            for (final DateTime x
                in laterOccurrences(r, from ?? due, day(2027, 1, 6), today: today))
              '${x.month}/${x.day}',
          ];
      const String first = '2026-12-20';

      test('it still has as many times left as it had', () {
        expect(late(rule('daily', anchor: first, count: 3)), <String>['12/30', '12/31']);
      });

      test('what is counted from the day it is finished is counted from today', () {
        expect(late(rule('daily', interval: 3, mode: 'completion', anchor: first)),
            <String>['1/1', '1/4']);
        expect(late(rule('weekly', mode: 'completion', anchor: first)), <String>['1/5']);
        // Not late: it will be done on its day.
        expect(
            late(rule('daily', interval: 3, mode: 'completion', anchor: first), day(2026, 12, 31)),
            <String>['1/3', '1/6']);
      });

      test('a week stays where it is', () {
        expect(late(rule('weekly', anchor: first)), <String>['12/27', '1/3']);
      });
    });

    test('ends with the series', () {
      expect(days(rule('weekly', anchor: mon, count: 3), d(mon), day(2027, 1, 25)), <String>['1/4', '1/11']);
      expect(days(rule('weekly', anchor: mon, until: '2027-01-11'), d(mon), day(2027, 1, 25)),
          <String>['1/4', '1/11']);
      expect(days(rule('nonsense'), d(mon), day(2027, 1, 25)), isEmpty);
    });

    test('a year that was mistyped does not take for ever', () {
      final Stopwatch clock = Stopwatch()..start();
      for (final RecurrenceSummary r in <RecurrenceSummary>[
        rule('weekly', anchor: '0202-12-28'),
        rule('daily', interval: 2, anchor: '0202-12-28'),
        rule('weekly', byWeekday: <int>[1], anchor: '0202-12-28'),
        rule('daily', mode: 'completion', anchor: '0202-12-28'),
      ]) {
        final List<DateTime> found =
            laterOccurrences(r, day(202, 12, 28), day(2027, 1, 25), today: day(2026, 12, 28));
        expect(found.length, lessThanOrEqualTo(999), reason: r.freq);
      }
      expect(clock.elapsedMilliseconds, lessThan(3000));
    });

    test('a short month clamps and the next long one recovers', () {
      RecurrenceSummary monthly(int done) => rule('monthly', interval: 1, anchor: '2026-01-31', done: done);
      expect(next(monthly(0), day(2026, 1, 31)), day(2026, 2, 28));
      expect(next(monthly(1), day(2026, 2, 28)), day(2026, 3, 31));
      expect(next(monthly(2), day(2026, 3, 31)), day(2026, 4, 30));
      RecurrenceSummary yearly(int done) => rule('yearly', anchor: '2024-02-29', done: done);
      expect(next(yearly(0), day(2024, 2, 29)), day(2025, 2, 28));
      expect(next(yearly(3), day(2027, 2, 28)), day(2028, 2, 29));
    });

    test('counted from the finish, the first date does not matter', () {
      expect(next(rule('monthly', mode: 'completion', anchor: '2026-01-31', done: 5), day(2026, 3, 10)),
          day(2026, 4, 10));
    });

    test('one that was put on another day stays with the series', () {
      final RecurrenceSummary mondays = rule('weekly', interval: 1, anchor: '2026-12-07', done: 3);
      final RecurrenceSummary the25th = rule('monthly', interval: 1, anchor: '2026-11-25', done: 1);
      final RecurrenceSummary every2nd = rule('weekly', interval: 2, anchor: '2026-12-07', done: 1);
      for (final (RecurrenceSummary r, DateTime from, DateTime then) in <(RecurrenceSummary, DateTime, DateTime)>[
        (mondays, day(2026, 12, 28), day(2027, 1, 4)),
        (mondays, day(2026, 12, 30), day(2027, 1, 4)),
        (mondays, day(2026, 12, 26), day(2027, 1, 4)),
        (mondays, day(2027, 1, 5), day(2027, 1, 11)),
        (mondays, day(2027, 1, 4), day(2027, 1, 11)),
        (every2nd, day(2026, 12, 22), day(2027, 1, 4)),
        (the25th, day(2026, 12, 28), day(2027, 1, 25)),
        (the25th, day(2026, 12, 20), day(2027, 1, 25)),
        (the25th, day(2027, 1, 27), day(2027, 2, 25)),
        (rule('daily', anchor: '2026-12-07', done: 3), day(2026, 12, 28), day(2026, 12, 29)),
      ]) {
        expect(next(r, from), then, reason: '${r.freq} from $from');
      }
    });

    test('on days of the week', () {
      const List<int> tueThu = <int>[4, 2];
      final RecurrenceSummary both = rule('weekly', byWeekday: tueThu, anchor: '2026-12-29');
      final RecurrenceSummary other = rule('weekly', interval: 2, byWeekday: tueThu, anchor: '2026-12-29');
      for (final (RecurrenceSummary r, DateTime from, DateTime then) in <(RecurrenceSummary, DateTime, DateTime)>[
        (both, day(2026, 12, 29), day(2026, 12, 31)),
        (both, day(2026, 12, 31), day(2027, 1, 5)),
        (both, day(2026, 12, 30), day(2026, 12, 31)),
        (other, day(2026, 12, 29), day(2026, 12, 31)),
        (other, day(2026, 12, 31), day(2027, 1, 12)),
        (other, day(2027, 1, 6), day(2027, 1, 12)),
        (rule('weekly', interval: 2, byWeekday: <int>[0, 2], anchor: '2026-12-29'), day(2026, 12, 29),
            day(2027, 1, 10)),
        (rule('weekly', interval: 2, byWeekday: tueThu), day(2026, 12, 31), day(2027, 1, 12)),
      ]) {
        expect(next(r, from), then, reason: '$from');
      }
    });

    test('a late daily one goes on after today, and a late rent is still to be paid', () {
      final RecurrenceSummary daily = rule('daily', anchor: '2026-12-01', done: 19);
      final DateTime today = day(2026, 12, 28);
      expect(nextOccurrence(daily, day(2026, 12, 20), today: today), (date: day(2026, 12, 29), number: 20));
      expect(next(rule('daily', interval: 3, anchor: '2026-12-01', done: 6), day(2026, 12, 19), today),
          day(2026, 12, 31));
      expect(next(daily, day(2026, 12, 30), today), day(2026, 12, 31));
      expect(next(rule('monthly', anchor: '2026-10-01'), day(2026, 10, 1), today), day(2026, 11, 1));
    });

    test('what an older server does not say is not made up', () {
      expect(next(rule('monthly'), day(2026, 1, 31)), day(2026, 2, 28));
      expect(next(rule('daily', interval: 0), day(2026, 7, 15)), day(2026, 7, 16));
    });
  });
}
