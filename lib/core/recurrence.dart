import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show setEquals;

import '../models/task.dart';
import 'date_format.dart';
import 'l10n.dart';

/// How a task repeats, as far as somebody can set it. The rules are the web's
/// (`recurrence.ts`): the server works out the dates.
class Repeat {
  const Repeat(
    this.freq, {
    this.interval = 1,
    this.byWeekday = const <int>[],
    this.anchorMode = 'due',
    this.until,
    this.times,
  });

  final String freq; // daily | weekly | monthly | yearly
  final int interval;

  /// 0-6, Sunday first. Weekly only; none: on the weekday of the date.
  final List<int> byWeekday;

  /// Counted from the date (`due`), or from the day it is finished (`completion`).
  final String anchorMode;

  /// The last day, as yyyy-MM-dd.
  final String? until;

  /// How many more times, this one included.
  final int? times;

  /// Whether only the end of the two can differ.
  bool comesAsOftenAs(Repeat? other) =>
      other != null &&
      (freq, interval, anchorMode) == (other.freq, other.interval, other.anchorMode) &&
      setEquals(byWeekday.toSet(), other.byWeekday.toSet());

  /// Says no more than how often, which every server understands.
  bool get isPlain =>
      interval == 1 && byWeekday.isEmpty && anchorMode == 'due' && until == null && times == null;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'freq': freq,
        'interval': interval,
        'byWeekday': byWeekday,
        'anchorMode': anchorMode,
        'until': until,
        'times': times,
      };

  /// Of what a request says in `recurrence`: the word, or all of it.
  static Repeat? of(Object? raw) => switch (raw) {
        final String freq => Repeat(freq),
        final Map<dynamic, dynamic> r => Repeat(
            r['freq'] as String,
            interval: r['interval'] as int? ?? 1,
            byWeekday: (r['byWeekday'] as List<dynamic>? ?? const <dynamic>[]).cast<int>(),
            anchorMode: r['anchorMode'] as String? ?? 'due',
            until: r['until'] as String?,
            times: r['times'] as int?,
          ),
        _ => null,
      };

  @override
  bool operator ==(Object other) => other is Repeat && jsonEncode(other) == jsonEncode(this);

  @override
  int get hashCode => jsonEncode(this).hashCode;
}

/// What to send in `recurrence` to make [was] into [now]. The word alone wherever
/// that says it, for an older server knows nothing else.
Object? wireRepeat(Repeat? now, Repeat? was) {
  if (now == null) return null;
  // The server takes the word of the rule it has as no change to it.
  final bool unheard = was != null && !was.isPlain && was.freq == now.freq;
  return now.isPlain && !unheard ? now.freq : now.toJson();
}

const Map<String, String> _units = <String, String>{
  'daily': 'day',
  'weekly': 'week',
  'monthly': 'month',
  'yearly': 'year',
};
const Map<String, String> _plainLabels = <String, String>{
  'daily': 'Daily',
  'weekly': 'Weekly',
  'monthly': 'Monthly',
  'yearly': 'Yearly',
};
const List<String> kWeekdayNames = <String>[
  'Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday',
];

/// "Weekly", "Tue, Thu", "Every 2 weeks: Mon".
String repeatLabel(String freq, int interval, List<int> byWeekday) {
  if (tr.isIndonesian) return tr.repeat(freq, interval, byWeekday);
  if (!_units.containsKey(freq)) return 'Repeats';
  final String every =
      interval > 1 ? 'Every $interval ${_units[freq]}s' : _plainLabels[freq]!;
  if (freq != 'weekly' || byWeekday.isEmpty) return every;
  final List<int> days = <int>[...byWeekday]..sort();
  final String named = days.join() == '12345'
      ? 'Weekdays'
      : days.map((int d) => kWeekdayNames[d].substring(0, 3)).join(', ');
  return interval > 1 ? '$every: $named' : named;
}

/// The first of these days of the week from [day] on, or [day] when there are none.
DateTime firstDayOf(List<int> byWeekday, DateTime day) {
  for (int i = 0; i < 7; i++) {
    final DateTime other = DateTime(day.year, day.month, day.day + i);
    if (byWeekday.contains(other.weekday % 7)) return other;
  }
  return day;
}

// By the parts of the date, because not every day has 24 hours.
DateTime _addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);

/// The same day so many months on, or the last one of that month.
DateTime _addMonths(DateTime d, int n) {
  final DateTime end = DateTime(d.year, d.month + n + 1, 0);
  return d.day < end.day ? DateTime(end.year, end.month, d.day) : end;
}

/// The most days that one of each can take.
const Map<String, int> _longest = <String, int>{'daily': 1, 'weekly': 7, 'monthly': 31, 'yearly': 366};

/// The next day strictly after [from] that the rule says, or null when there is
/// none any more. `computeNextOccurrence` of the web's `recurrence.ts`; with
/// [today], a daily one that is late goes on after it.
({DateTime date, int number})? nextOccurrence(RecurrenceSummary rule, DateTime from,
    {DateTime? today}) {
  if (rule.count != null && rule.completedCount + 1 >= rule.count!) return null;
  final int interval = (rule.interval ?? 0) > 0 ? rule.interval! : 1;
  final DateTime? first = Dates.parseUtcDay(rule.anchorDate);
  final bool anchored = rule.anchorMode != 'completion' && first != null;
  final DateTime anchor = anchored ? first : from;
  int number = rule.completedCount + 1;

  DateTime inSeries(DateTime Function(DateTime, int) add, DateTime after) {
    if (!anchored) return add(after, interval);
    DateTime date;
    while (!(date = add(anchor, interval * number)).isAfter(after)) {
      // Put off past the next one. By centuries, if the year was mistyped: as many at once
      // as are over for certain.
      number += max(1, Dates.daysBetween(date, after) ~/ (interval * _longest[rule.freq]!));
    }
    return date;
  }

  final DateTime next;
  switch (rule.freq) {
    case 'daily':
      final DateTime after = today != null && today.isAfter(from) ? today : from;
      next = interval == 1 ? _addDays(after, 1) : inSeries(_addDays, after);
    case 'weekly':
      next = rule.byWeekday.isEmpty
          ? inSeries((DateTime d, int n) => _addDays(d, 7 * n), from)
          : _nextWeekday(from, rule.byWeekday, interval, anchor);
    case 'monthly':
      next = inSeries(_addMonths, from);
    case 'yearly':
      next = inSeries((DateTime d, int n) => _addMonths(d, 12 * n), from);
    default:
      return null;
  }

  final DateTime? until = Dates.parseUtcDay(rule.until);
  if (until != null && next.isAfter(until)) return null;
  return (date: next, number: number);
}

/// The days after [from] on which it will be due, up to [until]: the first 999. One that
/// is late at [today] goes on as if it were done then, as the server has it.
List<DateTime> laterOccurrences(RecurrenceSummary rule, DateTime from, DateTime until,
    {DateTime? today}) {
  final List<DateTime> dates = <DateTime>[];
  RecurrenceSummary at = rule;
  DateTime day =
      rule.anchorMode == 'completion' && today != null && today.isAfter(from) ? today : from;
  while (dates.length < 999) {
    final ({DateTime date, int number})? next = nextOccurrence(at, day, today: today);
    if (next == null || next.date.isAfter(until)) break;
    dates.add(next.date);
    day = next.date;
    at = at.after(next.number);
  }
  return dates;
}

/// The next day after [from] with one of these weekdays, in every [interval]th week
/// from that of [first] on. A week begins on Sunday, as in the calendar.
DateTime _nextWeekday(DateTime from, List<int> weekdays, int interval, DateTime first) {
  DateTime sunday(DateTime d) => _addDays(d, -(d.weekday % 7));
  for (int i = 1; i <= 7 * (interval + 1); i++) {
    final DateTime other = _addDays(from, i);
    final int weeks = Dates.daysBetween(sunday(first), sunday(other)) ~/ 7;
    if (weekdays.contains(other.weekday % 7) && weeks.remainder(interval) == 0) return other;
  }
  return _addDays(from, 7 * max(1, interval));
}
