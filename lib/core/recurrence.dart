import 'dart:convert';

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
