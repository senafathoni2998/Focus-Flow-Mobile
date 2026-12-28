import 'package:intl/intl.dart';

/// Date helpers bridging the app's storage conventions and display.
///
/// - All-day due dates are sent to the API as bare `yyyy-MM-dd` (the calendar day
///   the user picked); the backend anchors them at its local midnight — the same
///   convention the web app uses.
/// - Reminders are absolute instants, sent as UTC ISO-8601 (`...Z`) so the server
///   resolves the exact moment regardless of its timezone.
class Dates {
  /// `yyyy-MM-dd` from a local date (for all-day due/start dates and check-ins).
  static String ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// UTC ISO-8601 (with `Z`) — for reminder trigger instants.
  static String utcIso(DateTime d) => d.toUtc().toIso8601String();

  /// Parse a server date value into a LOCAL DateTime (null-safe).
  ///
  /// A bare `yyyy-MM-dd` (how the mobile API emits all-day task due/start dates)
  /// parses as local midnight of that calendar day — timezone-independent. A full
  /// ISO instant is converted to local time.
  static DateTime? parse(dynamic iso) {
    if (iso == null) return null;
    if (iso is DateTime) return iso.toLocal();
    final s = iso.toString();
    if (s.isEmpty) return null;
    final d = DateTime.tryParse(s);
    return d?.toLocal();
  }

  /// Parse a calendar day into the LOCAL DateTime for the SAME day, regardless of
  /// the device timezone — so a deadline "July 20" never renders as July 19/21 on a
  /// phone in another zone. The server sends its UTC midnight (goal target dates),
  /// our own edits hold a bare `yyyy-MM-dd`.
  static DateTime? parseUtcDay(dynamic iso) {
    if (iso == null) return null;
    final s = iso is DateTime ? iso.toIso8601String() : iso.toString();
    if (s.isEmpty) return null;
    final d = DateTime.tryParse(s);
    // In UTC if it named a zone, and as written if it did not.
    return d == null ? null : DateTime(d.year, d.month, d.day);
  }

  static DateTime startOfDay(DateTime d) => DateTime(d.year, d.month, d.day);

  /// How many days [to] comes after [from], going by the calendar. Counted in UTC,
  /// where every day has 24 hours.
  static int daysBetween(DateTime from, DateTime to) =>
      DateTime.utc(to.year, to.month, to.day)
          .difference(DateTime.utc(from.year, from.month, from.day))
          .inDays;

  /// A friendly relative label for an all-day due date.
  static String relativeDay(DateTime due, DateTime now) {
    final diff = daysBetween(now, due);
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Tomorrow';
    if (diff == -1) return 'Yesterday';
    if (diff < 0) return DateFormat.MMMd().format(due); // overdue -> plain date
    if (diff < 7) return DateFormat.EEEE().format(due); // within a week -> weekday
    if (due.year == now.year) return DateFormat.MMMd().format(due);
    return DateFormat.yMMMd().format(due);
  }

  /// "1h 30m", "2h", "45m".
  static String minutes(int minutes) {
    final int h = minutes ~/ 60;
    final int m = minutes % 60;
    if (h > 0 && m > 0) return '${h}h ${m}m';
    return h > 0 ? '${h}h' : '${m}m';
  }

  /// "Jul 20, 2:30 PM" — for a reminder instant.
  static String dateTimeLabel(DateTime d) => DateFormat('MMM d, h:mm a').format(d);

  /// "Jul 20" / "Jul 20, 2027" — a plain date.
  static String dayLabel(DateTime d, {int? contextYear}) {
    final y = contextYear ?? DateTime.now().year;
    return d.year == y ? DateFormat.MMMd().format(d) : DateFormat.yMMMd().format(d);
  }
}
