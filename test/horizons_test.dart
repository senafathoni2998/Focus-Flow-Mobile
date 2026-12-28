import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/date_format.dart';
import 'package:focusflow_mobile/core/horizons.dart';

/// The days around "today", asked on every day of a year. Where the clocks change
/// there is one of 23 hours and one of 25 among them, and CI runs this there too.
void main() {
  final List<DateTime> year = <DateTime>[for (int n = 0; n < 365; n++) DateTime(2027, 1, 1 + n)];
  DateTime after(DateTime day, int days) => DateTime(day.year, day.month, day.day + days);

  test('what is due on which day falls in the same lists all year round', () {
    for (final DateTime day in year) {
      List<int> dueIn(String horizon) => <int>[
            for (int n = -2; n < 10; n++)
              if (matchesHorizon(horizon, after(day, n), 'todo', day)) n,
          ];
      expect(dueIn('overdue'), <int>[-2, -1], reason: 'on $day');
      expect(dueIn('today'), <int>[-2, -1, 0], reason: 'on $day');
      expect(dueIn('tomorrow'), <int>[1], reason: 'on $day');
      expect(dueIn('next7days'), <int>[0, 1, 2, 3, 4, 5, 6], reason: 'on $day');
    }
  });

  test('and has the same name', () {
    for (final DateTime day in year) {
      expect(
        <String>[for (int n = -1; n < 2; n++) Dates.relativeDay(after(day, n), day)],
        <String>['Yesterday', 'Today', 'Tomorrow'],
        reason: 'on $day',
      );
    }
  });
}
