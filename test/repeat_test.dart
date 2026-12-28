import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/horizons.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/core/offline/task_overlay.dart';
import 'package:focusflow_mobile/core/recurrence.dart';
import 'package:focusflow_mobile/models/task.dart';

/// How a task repeats, as the web has it (`recurrence.ts`), and when it can start.

Map<String, dynamic> rule(Map<String, dynamic> more) =>
    <String, dynamic>{'freq': 'weekly', 'interval': 1, 'byWeekday': <int>[], ...more};

void main() {
  test('is called what the web calls it', () {
    expect(repeatLabel('weekly', 1, const <int>[]), 'Weekly');
    expect(repeatLabel('weekly', 1, const <int>[5, 2]), 'Tue, Fri');
    expect(repeatLabel('weekly', 1, const <int>[1, 2, 3, 4, 5]), 'Weekdays');
    expect(repeatLabel('weekly', 2, const <int>[]), 'Every 2 weeks');
    expect(repeatLabel('weekly', 2, const <int>[1]), 'Every 2 weeks: Mon');
    expect(repeatLabel('daily', 3, const <int>[1]), 'Every 3 days');
    expect(repeatLabel('hourly', 1, const <int>[]), 'Repeats');
  });

  test('is read from what the server sends, and kept', () {
    final Task task = Task.fromJson(<String, dynamic>{
      'id': 't',
      'title': 'x',
      'recurrence': rule(<String, dynamic>{
        'interval': 2,
        'byWeekday': <int>[2, 5],
        'anchorMode': 'completion',
        'until': '2027-03-01',
        'anchorDate': '2026-12-29',
        'count': 10,
        'completedCount': 3,
      }),
    });
    final Repeat again = Task.fromJson(task.toJson()).recurrence!.repeat!;
    expect(again.toJson(), <String, dynamic>{
      'freq': 'weekly',
      'interval': 2,
      'byWeekday': <int>[2, 5],
      'anchorMode': 'completion',
      'until': '2027-03-01',
      'times': 7,
    });
    // A server that says no more than how often.
    final Repeat plain = RecurrenceSummary.fromJson(<String, dynamic>{'freq': 'daily'}).repeat!;
    expect((plain.freq, plain.interval, plain.times, plain.isPlain), ('daily', 1, null, true));
  });

  test('a plain rule is sent as the bare word, unless the server would take that as no change', () {
    const Repeat daily = Repeat('daily');
    const Repeat weekly = Repeat('weekly');
    const Repeat fortnightly = Repeat('weekly', interval: 2);
    expect(wireRepeat(weekly, null), 'weekly');
    expect(wireRepeat(daily, fortnightly), 'daily');
    expect(wireRepeat(null, weekly), isNull);
    expect(wireRepeat(fortnightly, weekly), fortnightly.toJson());
    // "weekly" alone would leave it at every two weeks.
    expect(wireRepeat(weekly, fortnightly), weekly.toJson());
  });

  test('its first day is one of its days', () {
    final DateTime monday = DateTime(2026, 12, 28);
    expect(firstDayOf(const <int>[2, 5], monday), DateTime(2026, 12, 29));
    expect(firstDayOf(const <int>[1], monday), monday);
    expect(firstDayOf(const <int>[0], monday), DateTime(2027, 1, 3));
    expect(firstDayOf(const <int>[], monday), monday);
  });

  group('what is still to be sent', () {
    Task shown(Map<String, dynamic> server, Map<String, dynamic> body) => applyQueue(
          <Task>[Task.fromJson(<String, dynamic>{'id': 't', 'title': 'x', ...server})],
          <QueuedOp>[
            QueuedOp(
                id: 'o',
                seq: 1,
                kind: OpKind.updateTask,
                target: 't',
                body: body,
                summary: 's',
                createdAtMs: 0),
          ],
          const <String, String>{},
        ).single;

    test('shows a whole rule', () {
      final RecurrenceSummary r = shown(<String, dynamic>{}, <String, dynamic>{
        'recurrence': rule(<String, dynamic>{'interval': 2, 'byWeekday': <int>[1], 'times': 4}),
      }).recurrence!;
      expect((r.interval, r.byWeekday.single, r.count, r.completedCount), (2, 1, 4, 0));
    });

    test('the bare word of what it is already leaves the rest, as on the server', () {
      final Task task = shown(<String, dynamic>{
        'recurrence': rule(<String, dynamic>{'interval': 3}),
      }, <String, dynamic>{'recurrence': 'weekly'});
      expect(task.recurrence!.interval, 3);
    });

    test('a date before the start takes the start along', () {
      final Task task = shown(
          <String, dynamic>{'startDate': '2026-12-30', 'dueDate': '2026-12-31'},
          <String, dynamic>{'dueDate': '2026-12-29'});
      expect(task.startDate, DateTime(2026, 12, 29));
    });

    test('a start can be taken off', () {
      expect(shown(<String, dynamic>{'startDate': '2026-12-30'}, <String, dynamic>{'startDate': ''})
          .startDate, isNull);
    });
  });

  test('what cannot start yet', () {
    final DateTime today = DateTime(2026, 12, 28);
    bool later(String? start, {String? due, String status = 'todo'}) => startsLater(
        Task.fromJson(<String, dynamic>{
          'id': 't',
          'title': 'x',
          'startDate': start,
          'dueDate': due,
          'status': status,
        }),
        today);
    expect(later('2026-12-29'), isTrue);
    expect(later('2026-12-28'), isFalse);
    expect(later(null), isFalse);
    expect(later('2026-12-29', due: '2027-01-05'), isTrue);
    // What is due by today is never hidden.
    expect(later('2026-12-29', due: '2026-12-28'), isFalse);
    expect(later('2026-12-29', status: 'completed'), isFalse);
  });
}
