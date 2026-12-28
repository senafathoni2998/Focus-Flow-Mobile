import 'date_format.dart';

/// Reads a line such as "Pay rent tomorrow 9am 45m #home !high ~Side projects", in
/// English and in Indonesian. The same as `quickAddParser.ts` on the web, without
/// the AI behind it: what is not read here stays in the title. What both are to
/// understand is in `test/quick_add_cases.json`.
///
/// Only what is unambiguous is taken out. "sun cream", "John 3:16" and "next friday"
/// stay as they were typed.

class QuickAdd {
  const QuickAdd({
    required this.title,
    this.tags = const <String>[],
    this.priority,
    this.date,
    this.time,
    this.minutes,
    this.repeat,
    this.list,
  });
  final String title;
  final List<String> tags;
  final String? priority;
  /// yyyy-MM-dd, only when the line names a day, or a time that implies one.
  final String? date;

  /// "HH:MM", to be reminded at.
  final String? time;

  /// How long it will take.
  final int? minutes;
  final String? repeat;
  /// The name of one of the lists that were given.
  final String? list;
}

/// Sunday is 0, as on the web.
const Map<String, int> _days = <String, int>{
  'sunday': 0, 'monday': 1, 'tuesday': 2, 'wednesday': 3, 'thursday': 4, 'friday': 5, 'saturday': 6,
  'ahad': 0, 'senin': 1, 'selasa': 2, 'rabu': 3, 'kamis': 4, 'jumat': 5, "jum'at": 5, 'sabtu': 6,
};
// Not "minggu": that is a week as well, unless it says "hari minggu". And no short forms:
// "sun cream", "SAT scores".
final String _day = _days.keys.join('|');

const List<String> _monthNames = <String>[
  'january|januari|jan', 'february|februari|feb', 'march|maret|mar', 'april|apr', 'may|mei', 'june|juni|jun',
  'july|juli|jul', 'august|agustus|aug|agu', 'september|sept|sep', 'october|oktober|oct|okt',
  'november|nov', 'december|desember|dec|des',
];
final String _month = _monthNames.join('|');
int _monthOf(String name) =>
    _monthNames.indexWhere((String m) => m.split('|').contains(name.toLowerCase())) + 1;

const Map<String, String> _priorities = <String, String>{
  'high': 'high', 'urgent': 'high', 'tinggi': 'high', 'penting': 'high',
  'medium': 'medium', 'med': 'medium', 'sedang': 'medium',
  'low': 'low', 'rendah': 'low',
  'none': 'none',
};

const String _every = 'every|each|setiap|tiap';

// A huge "in N days" is left in the title.
const int _maxInDays = 3650;
// A task is not planned for longer: "24 hour race".
const int _maxMinutes = 12 * 60;

/// Of a list, for "~sideprojects" to be "Side projects".
String _plain(String name) =>
    name.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

// By the parts of the date, because not every day has 24 hours.
DateTime _addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);

/// A real calendar day, so not 2026-02-30.
DateTime? _realDay(int y, int month, int d) {
  final DateTime day = DateTime(y, month, d);
  return day.year == y && day.month == month && day.day == d ? day : null;
}

/// Today counts if it already is that weekday; otherwise the next one.
DateTime _upcoming(DateTime from, int day) => _addDays(from, (day - from.weekday % 7) % 7);

/// The hour of the day for "7" and "malam", or null when that makes no sense.
int? _hourOf(int hour, String? part) {
  if (hour > 23) return null;
  if (hour == 0 || hour > 12) return hour;
  return switch (part?.toLowerCase()) {
    'am' => hour % 12,
    'pm' => hour % 12 + 12,
    'pagi' => hour < 12 ? hour : null,
    'siang' => hour >= 10 ? hour : hour + 12,
    'sore' => hour < 12 ? hour + 12 : null,
    'malam' => hour == 12 ? null : (hour < 5 ? hour : hour + 12),
    _ => hour < 7 ? hour + 12 : hour, // nobody plans for two at night without saying so
  };
}

RegExp _any(String pattern) => RegExp(pattern, caseSensitive: false);

QuickAdd parseQuickAdd(String input, DateTime now, [List<String> lists = const <String>[]]) {
  final DateTime today = DateTime(now.year, now.month, now.day);
  String text = ' $input ';

  // 1) Tags. Without any letter it is a number: "Review PR #123".
  final List<String> tags = <String>[];
  text = text.replaceAllMapped(
      RegExp(r'(?:^|\s)#((?=[\p{N}_-]*\p{L})[\p{L}\p{N}_-]+)', unicode: true), (Match m) {
    final String tag = m[1]!;
    if (!tags.any((String t) => t.toLowerCase() == tag.toLowerCase())) tags.add(tag);
    return ' ';
  });

  // 2) Priority, "!high" or "!!!". The last one wins.
  String? priority;
  text = text.replaceAllMapped(
      _any('(?<=\\s)(?:!(${_priorities.keys.join('|')})\\b|(!{1,3})(?=\\s))'), (Match m) {
    priority = m[1] != null
        ? _priorities[m[1]!.toLowerCase()]
        : const <String>['low', 'medium', 'high'][m[2]!.length - 1];
    return ' ';
  });

  // 3) A list, if there is one of that name. Otherwise it stays in the title, where it is seen.
  String? list;
  text = text.replaceAllMapped(RegExp(r'(?<=\s)~([\p{L}\p{N}_-]+)', unicode: true), (Match m) {
    final String? found = lists.where((String l) => _plain(l) == _plain(m[1]!)).firstOrNull;
    list = found ?? list;
    return found != null ? ' ' : m[0]!;
  });

  text = text.replaceAll(RegExp(r'\s+'), ' ');

  /// Cuts [pattern] out of the line, unless [read] says that it is not what it looked
  /// like. At the place of the match, not by its text.
  bool take(String pattern, bool Function(RegExpMatch m) read) {
    final RegExpMatch? m = _any(pattern).firstMatch(text);
    if (m == null || !read(m)) return false;
    text = '${text.substring(0, m.start)} ${text.substring(m.end)}'.replaceAll(RegExp(r'\s+'), ' ');
    return true;
  }

  DateTime? due;
  bool on(DateTime? day) {
    if (day == null) return false;
    due = day;
    return true;
  }

  String? time;
  int? minutes;
  String? repeat;
  bool Function(RegExpMatch) every(String freq) => (RegExpMatch _) {
        repeat = freq;
        return true;
      };
  String two(int n) => '$n'.padLeft(2, '0');

  // 4) So long from now.
  const String min = 'minutes?|mins?|menit|mnt';
  const String hours = 'hours?|hrs?|jam';
  bool soon(RegExpMatch m) {
    final int? count = int.tryParse(m[1]!);
    if (count == null || count > 24 * 60) return false;
    final int n = count * (_any('^(?:$hours)\$').hasMatch(m[2]!) ? 60 : 1);
    if (n > 24 * 60) return false;
    final DateTime at = now.add(Duration(minutes: n));
    time = '${two(at.hour)}:${two(at.minute)}';
    return on(DateTime(at.year, at.month, at.day));
  }

  if (!take('\\b(?:in|dalam) (\\d+) ($hours|$min)\\b', soon)) {
    take('\\b(\\d+) ($hours|$min) lagi\\b', soon);
  }

  // 5) Repeats. The day in "every monday" is left for the date below.
  take('\\b(?:$_every) (?:hari )?(?=(?:$_day)\\b)', every('weekly')) ||
      take('\\b(?:$_every) (?=hari minggu\\b)', every('weekly')) ||
      take('\\b(?:$_every) (?=(?:tanggal|tgl) \\d)', every('monthly')) ||
      take('\\b(?:$_every) (?:day|morning|evening|night|hari|pagi|siang|sore|malam)\\b', every('daily')) ||
      take('\\b(?:$_every) (?:week|minggu)\\b', every('weekly')) ||
      take('\\b(?:$_every) (?:month|bulan)\\b', every('monthly')) ||
      take('\\b(?:$_every) (?:year|tahun)\\b', every('yearly')) ||
      take('\\b(?:$_every) (?=\\d{1,2} (?:$_month)\\b)', every('yearly'));

  // 6) The date: at most one, most specific first.
  const String before = '(?:(?:on|by|pada) )?';
  bool inDays(RegExpMatch m) {
    final int? n = int.tryParse(m[1]!);
    if (n == null || n > _maxInDays) return false;
    return on(_addDays(today, _any('^(week|minggu)').hasMatch(m[2]!) ? n * 7 : n));
  }

  // That day of the month, in the year that was given or the next that has it.
  bool inYear(String d, String name, String? year) {
    final int month = _monthOf(name);
    final DateTime? day = _realDay(int.parse(year ?? '${today.year}'), month, int.parse(d));
    if (year != null || day == null || !day.isBefore(today)) return on(day);
    // 29 February becomes the 28th, not 1 March.
    return on(_realDay(day.year + 1, month, day.day) ?? DateTime(day.year + 1, month + 1, 0));
  }

  final RegExpMatch? other = _any('\\bevery other ($_day)\\b').firstMatch(text);
  final bool matched = due != null ||
      // More than the date says, so there it stays.
      (other != null && on(_upcoming(today, _days[other[1]!.toLowerCase()]!))) ||
      take('\\b$before(\\d{4})-(\\d{2})-(\\d{2})\\b',
          (RegExpMatch m) => on(_realDay(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!)))) ||
      // An explicit year is required: "1/2 gallon", "score 3/4".
      take('\\b$before(\\d{1,2})/(\\d{1,2})/(\\d{2,4})\\b', (RegExpMatch m) {
        final int y = int.parse(m[3]!);
        final int year = y < 100 ? y + 2000 : y;
        final int a = int.parse(m[1]!);
        final int b = int.parse(m[2]!);
        return on(_realDay(year, a, b) ?? _realDay(year, b, a));
      }) ||
      take('\\b$before(\\d{1,2})(?:st|nd|rd|th)? ($_month)(?: (\\d{4}))?\\b',
          (RegExpMatch m) => inYear(m[1]!, m[2]!, m[3])) ||
      take('\\b$before($_month) (\\d{1,2})(?:st|nd|rd|th)?(?:,? (\\d{4}))?\\b(?![:/.]\\d)',
          (RegExpMatch m) => inYear(m[2]!, m[1]!, m[3])) ||
      take('\\b(?:pada )?(?:tanggal|tgl) (\\d{1,2})\\b', (RegExpMatch m) {
        // In this month or the next that has such a day.
        for (int i = 0; i < 3; i++) {
          final DateTime first = DateTime(today.year, today.month + i);
          final DateTime? day = _realDay(first.year, first.month, int.parse(m[1]!));
          if (day != null && !day.isBefore(today)) return on(day);
        }
        return false;
      }) ||
      take('\\b(?:in|dalam) (\\d+) (days?|weeks?|hari|minggu)\\b', inDays) ||
      take('\\b(\\d+) (hari|minggu) lagi\\b', inDays) ||
      take('\\b(?:today|tonight|hari ini|malam ini|nanti malam)\\b', (_) => on(today)) ||
      take('\\b(?:besok lusa|lusa)\\b', (_) => on(_addDays(today, 2))) ||
      take('\\b(?:tomorrow|tmr|tmrw|besok)\\b', (_) => on(_addDays(today, 1))) ||
      take('\\b(?:next week|minggu depan)\\b', (_) => on(_addDays(today, 7))) ||
      take('\\b(?:(?:this )?weekend|akhir pekan(?: ini)?)\\b', (_) => on(_upcoming(today, 6))) ||
      take('\\b${before}hari minggu\\b(?! (?:depan|lalu))', (_) => on(_upcoming(today, 0))) ||
      // Not "next friday", nor "senin depan": people mean different days by it.
      take('\\b$before(?:hari )?(?<!(?:next|other) )($_day)\\b(?! (?:depan|lalu|kemarin))',
          (RegExpMatch m) => on(_upcoming(today, _days[m[1]!.toLowerCase()]!)));

  // 7) How long it takes. "2 jam 15 menit", but "gate 3 jam 9" is a gate and a time.
  bool takes(String h, [String m = '0']) {
    final int n = (double.parse(h.replaceAll(',', '.')) * 60).round() + int.parse(m);
    if (n < 1 || n > _maxMinutes) return false;
    minutes = n;
    return true;
  }

  take('\\b(\\d{1,2})(?:h|j| ?(?:$hours)) ?(\\d{1,2})(?:m| (?:$min))\\b',
          (RegExpMatch m) => takes(m[1]!, m[2]!)) ||
      take('\\b(\\d{1,2}(?:[.,]\\d)?)(?:h|j| ?(?:$hours))\\b(?! (?:\\d|tangan|dinding))',
          (RegExpMatch m) => takes(m[1]!)) ||
      take('\\b(\\d{1,3})(?:m| ?(?:$min))\\b', (RegExpMatch m) => takes('0', m[1]!));

  // 8) When.
  bool at(RegExpMatch m) {
    final int? hour = _hourOf(int.parse(m[1]!), m[3]);
    if (hour == null || int.parse(m[2] ?? '0') > 59) return false;
    time = '${two(hour)}:${m[2] ?? '00'}';
    return true;
  }

  bool plainly(RegExpMatch m) {
    if (int.parse(m[1]!) >= 24 || int.parse(m[2]!) >= 60) return false;
    time = '${m[1]!.padLeft(2, '0')}:${m[2]}';
    return true;
  }

  if (time == null) {
    take('\\b(?:at )?(\\d{1,2})(?:[:.](\\d{2}))? ?(am|pm)\\b', at) ||
        take('\\b(?:jam|pukul) (\\d{1,2})(?:[:.](\\d{2}))?(?: (pagi|siang|sore|malam))?\\b(?! malam| ?-)', at) ||
        take('\\bat (\\d{1,2}):(\\d{2})\\b', plainly) ||
        take('(?<![\\d.:])\\b([01]\\d|2[0-3]):([0-5]\\d)\\b(?! ?-)', plainly);
  }

  final String title = text.trim();

  // A time without a day is the next one, unless the line names a day some other way.
  if (!matched && time != null && !hasDateHint(title)) {
    final List<int> parts = time!.split(':').map(int.parse).toList();
    final DateTime next = DateTime(today.year, today.month, today.day, parts[0], parts[1]);
    due = next.isAfter(now) ? today : _addDays(today, 1);
  }
  if (repeat != null) due ??= today;

  return QuickAdd(
    title: title,
    tags: tags,
    priority: priority,
    date: due == null ? null : Dates.ymd(due!),
    time: time,
    minutes: minutes,
    repeat: repeat,
    list: list,
  );
}

// Words about a day that the parser does not resolve. A time next to one of these gets
// no day: it may well be that one.
const String _months = 'jan(uary)?|feb(ruary)?|mar(ch)?|apr(il)?|may|jun(e)?|jul(y)?|aug(ust)?|'
    'sep(t|tember)?|oct(ober)?|nov(ember)?|dec(ember)?';
const String _weekdays = 'monday|tuesday|wednesday|thursday|friday|saturday|sunday';

final List<RegExp> _dateHints = <RegExp>[
  _any('\\b(?:$_months)\\s+\\d{1,2}\\b'), // "aug 1"
  _any('\\b\\d{1,2}\\s+(?:$_months)\\b'), // "1 aug"
  _any(r'\b\d{1,2}(st|nd|rd|th)\b'), // "the 15th"
  _any('\\b(?:this|next|last)\\s+(?:week|month|year|quarter|weekend|$_weekdays)\\b'),
  _any(r'\b(?:end|start|beginning)\s+of\s+(?:the\s+)?(?:week|month|quarter|year)\b'),
  _any(r'\b(?:tomorrow|today|tonight|tmr|tmrw|payday)\b'),
  _any(r'\bin\s+\d+\s+(?:days?|weeks?|months?|years?)\b'),
  _any('\\b(?:$_day|bulan|tahun)\\s+depan\\b'),
  _any(r'\b(?:awal|pertengahan|akhir)\s+(?:minggu|bulan|tahun)\b'),
  _any(r'\b(?:gajian|\d+\s+(?:bulan|tahun)\s+lagi)\b'),
];

bool hasDateHint(String text) => _dateHints.any((RegExp re) => re.hasMatch(text));
