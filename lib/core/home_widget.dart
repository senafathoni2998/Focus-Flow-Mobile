import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/task.dart';
import 'date_format.dart';
import 'l10n.dart';
import 'today.dart';

/// What the home-screen widget shows.
///
/// Deliberately tiny. The widget is redrawn by the launcher through RemoteViews
/// and must paint instantly from a stored snapshot, so this carries a count and
/// three titles — not a task list the widget would have to page through.
@immutable
class WidgetSnapshot {
  const WidgetSnapshot({
    required this.count,
    required this.titles,
    required this.takenAt,
    this.later = const <WidgetDay>[],
  });

  /// How many open tasks are due today or already overdue.
  final int count;

  /// The first few of them, for the body.
  final List<String> titles;

  final DateTime takenAt;

  /// What it is to say on the days to come. It is drawn again at midnight without the
  /// app, and would still say what was due yesterday.
  final List<WidgetDay> later;

  /// When this snapshot was taken. Shown verbatim, because the widget is only
  /// ever as fresh as the last time the app had the data — implying it is live
  /// would be a lie the user cannot check.
  String get updatedLabel => tr('Updated {time}', {'time': tr.stamp(takenAt)});

  /// The first line of the widget. Android cannot know which language was chosen.
  String get headline => _headline(count);

  /// All but the time.
  Map<String, Object> get _said => <String, Object>{
        'count': count,
        'headline': headline,
        'titles': titles,
        'later': <Map<String, Object>>[
          for (final WidgetDay d in later)
            <String, Object>{
              'day': Dates.ymd(d.day),
              'headline': _headline(d.count),
              'titles': d.titles,
            },
        ],
      };

  /// Whether [other] says the same about the same days.
  bool sameAs(WidgetSnapshot? other) =>
      other != null &&
      jsonEncode(other._said) == jsonEncode(_said) &&
      Dates.daysBetween(other.takenAt, takenAt) == 0;

  String toJson() => jsonEncode(<String, Object>{..._said, 'updatedLabel': updatedLabel});
}

/// What the widget says on [day], and on those after it until the next one.
@immutable
class WidgetDay {
  const WidgetDay(this.day, this.count, this.titles);
  final DateTime day;
  final int count;
  final List<String> titles;
}

String _headline(int count) =>
    count == 0 ? tr('Nothing due today') : tr('{n} due today', {'n': count});

/// How many of the days to come are written down.
const int kWidgetDaysAhead = 14;

/// Maximum titles the layout has room for.
const int kWidgetTitleSlots = 3;

/// Pick what the widget should say, from the full task list.
///
/// Pure and separately tested: this is the entire content of the widget, and it
/// has to agree with what the Today page shows — a widget that disagrees
/// with the app it belongs to is worse than no widget.
WidgetSnapshot buildWidgetSnapshot(List<Task> tasks, DateTime now) {
  // Most of them are done, and would be gone through for every day.
  final List<Task> open =
      tasks.where((Task t) => t.dueDate != null && !t.isTerminal).toList();
  WidgetDay on(DateTime day) {
    // What the Today page lists, in its order.
    final DayPlan plan = planFor(day, open);
    final List<Task> due = <Task>[...plan.overdue, ...plan.today];
    return WidgetDay(
        day, due.length, due.take(kWidgetTitleSlots).map((Task t) => t.title).toList());
  }

  final WidgetDay today = on(DateTime(now.year, now.month, now.day));
  // Those on which something is added.
  final List<DateTime> ahead = open
      .map((Task t) => DateTime(t.dueDate!.year, t.dueDate!.month, t.dueDate!.day))
      .where((DateTime day) => day.isAfter(today.day))
      .toSet()
      .toList()
    ..sort();

  return WidgetSnapshot(
    count: today.count,
    titles: today.titles,
    takenAt: now,
    later: ahead.take(kWidgetDaysAhead).map(on).toList(),
  );
}

/// Pushes snapshots to the Android widget.
class HomeWidgetService {
  HomeWidgetService({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('focusflow/widget');

  final MethodChannel _channel;
  WidgetSnapshot? _last;

  /// Whether [_last] was sent, or only stands for not knowing what is there.
  bool _sent = false;

  /// The language of what was sent.
  String? _language;

  /// Send [snapshot] unless it is identical to the last one. Without one the
  /// widget asks to open the app, as it does before the first.
  ///
  /// Every task refresh would otherwise wake the launcher to redraw the same
  /// pixels; the time is excluded from the comparison so a redraw only happens
  /// when the CONTENT changed, or the day.
  Future<void> push(WidgetSnapshot? snapshot) async {
    if (_sent &&
        _language == tr.code &&
        (snapshot == null ? _last == null : snapshot.sameAs(_last))) {
      return;
    }
    _language = tr.code;
    _last = snapshot;
    _sent = true;

    try {
      await _channel.invokeMethod<void>('updateWidget', snapshot?.toJson());
    } on MissingPluginException {
      // No host side (tests, another platform) — the widget is an extra, not a
      // dependency of the app working.
    } catch (e) {
      debugPrint('[widget] update failed: $e');
    }
  }
}
