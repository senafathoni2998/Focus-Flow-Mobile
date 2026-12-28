import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/task.dart';
import 'date_format.dart';

/// What the home-screen widget shows.
///
/// Deliberately tiny. The widget is redrawn by the launcher through RemoteViews
/// and must paint instantly from a stored snapshot, so this carries a count and
/// three titles — not a task list the widget would have to page through.
@immutable
class WidgetSnapshot {
  const WidgetSnapshot({required this.count, required this.titles, required this.takenAt});

  /// How many open tasks are due today or already overdue.
  final int count;

  /// The first few of them, for the body.
  final List<String> titles;

  final DateTime takenAt;

  /// When this snapshot was taken. Shown verbatim, because the widget is only
  /// ever as fresh as the last time the app had the data — implying it is live
  /// would be a lie the user cannot check.
  String get updatedLabel => 'Updated ${DateFormat('MMM d, HH:mm').format(takenAt)}';

  /// Whether [other] says the same about the same day.
  bool sameAs(WidgetSnapshot? other) =>
      other != null &&
      other.count == count &&
      listEquals(other.titles, titles) &&
      Dates.daysBetween(other.takenAt, takenAt) == 0;

  String toJson() => jsonEncode({
        'count': count,
        'titles': titles,
        'updatedLabel': updatedLabel,
      });
}

/// Maximum titles the layout has room for.
const int kWidgetTitleSlots = 3;

/// Pick what the widget should say, from the full task list.
///
/// Pure and separately tested: this is the entire content of the widget, and it
/// has to agree with what the Today smart list shows — a widget that disagrees
/// with the app it belongs to is worse than no widget.
WidgetSnapshot buildWidgetSnapshot(List<Task> tasks, DateTime now) {
  final endOfToday = DateTime(now.year, now.month, now.day + 1);

  final due = tasks
      .where((t) =>
          // Subtasks surface inside their parent, never as their own row.
          t.parentTaskId == null &&
          !t.isTerminal &&
          t.dueDate != null &&
          t.dueDate!.isBefore(endOfToday))
      .toList()
    // Overdue first, then by due date — the same ordering the Today list uses.
    ..sort((a, b) => a.dueDate!.compareTo(b.dueDate!));

  return WidgetSnapshot(
    count: due.length,
    titles: due.take(kWidgetTitleSlots).map((t) => t.title).toList(),
    takenAt: now,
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

  /// Send [snapshot] unless it is identical to the last one. Without one the
  /// widget asks to open the app, as it does before the first.
  ///
  /// Every task refresh would otherwise wake the launcher to redraw the same
  /// pixels; the time is excluded from the comparison so a redraw only happens
  /// when the CONTENT changed, or the day.
  Future<void> push(WidgetSnapshot? snapshot) async {
    if (_sent && (snapshot == null ? _last == null : snapshot.sameAs(_last))) return;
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
