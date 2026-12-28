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
    this.interval,
    this.byWeekday,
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

  /// Every so many of those, if that is not every one.
  final int? interval;

  /// For "every monday and thursday": 0-6, Sunday first.
  final List<int>? byWeekday;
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

/// But in "every mon, wed and fri" they are clear, and "minggu" is a day there.
const Map<String, int> _shortDays = <String, int>{
  ..._days, 'minggu': 0,
  'sun': 0, 'mon': 1, 'tue': 2, 'tues': 2, 'wed': 3, 'thu': 4, 'thur': 4, 'thurs': 4, 'fri': 5, 'sat': 6,
  'sen': 1, 'sel': 2, 'rab': 3, 'kam': 4, 'jum': 5, 'sab': 6,
};
final String _anyDay =
    (_shortDays.keys.toList()..sort((String a, String b) => b.length - a.length)).join('|');

const List<String> _monthNames = <String>[
  'january|januari|jan', 'february|februari|feb', 'march|maret|mar', 'april|apr', 'may|mei', 'june|juni|jun',
  'july|juli|jul', 'august|agustus|aug|agu', 'september|sept|sep', 'october|oktober|oct|okt',
  'november|nov', 'december|desember|dec|des',
];
final String _month = _monthNames.join('|');
/// Without "mar", which may be a bar, and "may", which it may be.
final String _clearMonth =
    _month.split('|').where((String n) => n != 'mar' && n != 'may').join('|');
int _monthOf(String name) =>
    _monthNames.indexWhere((String m) => m.split('|').contains(name.toLowerCase())) + 1;

const Map<String, String> _priorities = <String, String>{
  'high': 'high', 'urgent': 'high', 'tinggi': 'high', 'penting': 'high',
  'medium': 'medium', 'med': 'medium', 'sedang': 'medium',
  'low': 'low', 'rendah': 'low',
  'none': 'none',
};

const String _every = 'every|each|setiap|tiap';
const Map<String, int> _some = <String, int>{
  'other': 2, 'two': 2, 'dua': 2, 'three': 3, 'tiga': 3, 'four': 4, 'empat': 4,
};
final String _number = '\\d{1,2}|${_some.keys.join('|')}';
const String _span = 'days?|weeks?|months?|years?|hari|minggu|bulan|tahun';
String _spanOf(String word) => _any('^(day|hari)').hasMatch(word)
    ? 'daily'
    : _any('^(week|minggu)').hasMatch(word)
        ? 'weekly'
        : _any('^(month|bulan)').hasMatch(word)
            ? 'monthly'
            : 'yearly';

const String _part = 'subuh|pagi|siang|sore|malam';

/// What the hours of "every morning" are like.
const Map<String, String> _partOf = <String, String>{
  'morning': 'pagi', 'evening': 'malam', 'night': 'malam', 'tonight': 'malam',
};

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
    'subuh' => hour < 7 ? hour : null,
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
  // Of the day: "besok malam jam 8", where the hour alone would be one in the morning.
  String? part;
  bool during(String word) {
    part = _partOf[word.toLowerCase()] ?? (_any('^(?:$_part)\$').hasMatch(word) ? word : part);
    return true;
  }

  // A date, with the part of that day if an hour comes after it.
  bool takeDate(String pattern, bool Function(RegExpMatch m) read) => take(
      '$pattern(?: ($_part)(?= (?:jam|pukul) ))?',
      (RegExpMatch m) => read(m) && during(m[m.groupCount] ?? ''));

  int? minutes;
  String? repeat;
  int? interval;
  List<int>? byWeekday;
  bool every(String freq, [int n = 1]) {
    repeat = freq;
    if (n > 1) interval = n;
    return true;
  }

  bool Function(RegExpMatch) just(String freq) => (RegExpMatch _) => every(freq);
  bool everyFew(RegExpMatch m) {
    final int n = _some[m[1]!.toLowerCase()] ?? int.parse(m[1]!);
    return n > 0 && every(_spanOf(m[2]!), n);
  }

  // The first of them is the date.
  bool onDays(Iterable<int> named) {
    final List<int> days = named.toSet().toList()..sort();
    byWeekday = days.length < 2 ? null : days;
    for (int n = 0; n < 7 && days.isNotEmpty; n++) {
      final DateTime d = _addDays(today, n);
      if (days.contains(d.weekday % 7)) {
        due = d;
        break;
      }
    }
    return every('weekly');
  }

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
  take(
          '\\b(?:$_every) (?:hari )?((?:$_anyDay)(?:(?: ?[,&/] ?| )(?:(?:and|dan|or|atau) )?(?:$_anyDay))+)\\b',
          (RegExpMatch m) => onDays(<int>[
                for (final String w
                    in m[1]!.toLowerCase().split(RegExp(r"[^\p{L}']+", unicode: true)))
                  if (_shortDays[w] != null) _shortDays[w]!,
              ])) ||
      take('\\b(?:$_every) (?:weekdays?|workdays?|work days?|hari kerja)\\b',
          (_) => onDays(<int>[1, 2, 3, 4, 5])) ||
      take('\\b(?:$_every) ($_number) ($_span)\\b', everyFew) ||
      take('\\b($_number) (hari|minggu|bulan|tahun) sekali\\b', everyFew) ||
      take('\\bse(hari|minggu|bulan|tahun) sekali\\b',
          (RegExpMatch m) => every(_spanOf(m[1]!))) ||
      take('\\b(?:$_every) other (?=(?:$_day)\\b)', (_) => every('weekly', 2)) ||
      take('\\b(?:$_every) (?=(?:weekend|akhir pekan)\\b)', just('weekly')) ||
      take('\\b(?:$_every) (?:hari )?(?=(?:$_day)\\b)', just('weekly')) ||
      take('\\b(?:$_every) (?=hari minggu\\b)', just('weekly')) ||
      take('\\b(?:$_every) (?=(?:tanggal|tgl) \\d)', just('monthly')) ||
      take('\\b(?:$_every) (day|morning|evening|night|hari|$_part)\\b',
          (RegExpMatch m) => during(m[1]!) && every('daily')) ||
      take('\\bon the (?=\\d{1,2}(?:st|nd|rd|th) of (?:$_every) month\\b)', just('monthly')) ||
      take('\\b(?:$_every) (?:week|minggu)\\b', just('weekly')) ||
      take('\\b(?:$_every) (?:month|bulan)\\b', just('monthly')) ||
      take('\\b(?:$_every) (?:year|tahun)\\b', just('yearly')) ||
      take('\\b(?:$_every) (?=\\d{1,2} (?:$_month)\\b)', just('yearly'));

  // 6) The date: at most one, most specific first.
  const String before = '(?:(?:on|by|pada) )?';
  const String th = '(?:st|nd|rd|th)?';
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

  // In this month or the next that has such a day.
  bool ofMonth(String d) {
    for (int i = 0; i < 3; i++) {
      final DateTime first = DateTime(today.year, today.month + i);
      final DateTime? day = _realDay(first.year, first.month, int.parse(d));
      if (day != null && !day.isBefore(today)) return on(day);
    }
    return false;
  }

  final bool matched = due != null ||
      takeDate('\\b$before(\\d{4})-(\\d{2})-(\\d{2})\\b',
          (RegExpMatch m) => on(_realDay(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!)))) ||
      // An explicit year is required: "1/2 gallon", "score 3/4".
      takeDate('\\b$before(\\d{1,2})/(\\d{1,2})/(\\d{2,4})\\b', (RegExpMatch m) {
        final int y = int.parse(m[3]!);
        final int year = y < 100 ? y + 2000 : y;
        final int a = int.parse(m[1]!);
        final int b = int.parse(m[2]!);
        return on(_realDay(year, a, b) ?? _realDay(year, b, a));
      }) ||
      takeDate('\\b$before(\\d{1,2})$th ($_clearMonth)(?: (\\d{4}))?\\b',
          (RegExpMatch m) => inYear(m[1]!, m[2]!, m[3])) ||
      // The others only where they can't be anything else: "2 mar bars".
      takeDate('\\b(?:on|by|pada) (\\d{1,2})$th ($_month)(?: (\\d{4}))?\\b',
          (RegExpMatch m) => inYear(m[1]!, m[2]!, m[3])) ||
      takeDate('\\b(\\d{1,2})$th ($_month) (\\d{4})\\b',
          (RegExpMatch m) => inYear(m[1]!, m[2]!, m[3])) ||
      takeDate('\\b(\\d{1,2})$th ($_month)(?= \$| \\d| (?:at|jam|pukul|$_part)\\b)',
          (RegExpMatch m) => inYear(m[1]!, m[2]!, null)) ||
      takeDate('\\b$before($_month) (\\d{1,2})(?:st|nd|rd|th)?(?:,? (\\d{4}))?\\b(?![:/.]\\d)',
          (RegExpMatch m) => inYear(m[2]!, m[1]!, m[3])) ||
      takeDate('\\b(?:pada )?(?:tanggal|tgl) (\\d{1,2})\\b', (RegExpMatch m) => ofMonth(m[1]!)) ||
      takeDate('\\b(\\d{1,2})(?:st|nd|rd|th) of (?:$_every) month\\b',
          (RegExpMatch m) => ofMonth(m[1]!)) ||
      // "On the 1st" alone may be a floor.
      takeDate('\\bon the (\\d{1,2})(?:st|nd|rd|th)\\b',
          (RegExpMatch m) => repeat == 'monthly' && ofMonth(m[1]!)) ||
      takeDate('\\b(?:in|dalam) (\\d+) (days?|weeks?|hari|minggu)\\b', inDays) ||
      takeDate('\\b(\\d+) (hari|minggu) lagi\\b', inDays) ||
      takeDate('\\b(?:nanti ($_part)|($_part) ini|(tonight))\\b',
          (RegExpMatch m) => during(m[1] ?? m[2] ?? m[3]!) && on(today)) ||
      takeDate('\\b(?:today|hari ini)\\b', (_) => on(today)) ||
      takeDate('\\b(?:besok lusa|lusa)\\b', (_) => on(_addDays(today, 2))) ||
      takeDate('\\b(?:tomorrow|tmr|tmrw|besok)\\b', (_) => on(_addDays(today, 1))) ||
      takeDate('\\b(?:next week|minggu depan)\\b', (_) => on(_addDays(today, 7))) ||
      takeDate('\\b(?:(?:this )?weekend|akhir pekan(?: ini)?)\\b', (_) => on(_upcoming(today, 6))) ||
      takeDate('\\b${before}hari minggu\\b(?! (?:depan|lalu))', (_) => on(_upcoming(today, 0))) ||
      // Not "next friday", nor "senin depan": people mean different days by it.
      takeDate('\\b$before(?:hari )?(?<!next )($_day)\\b(?! (?:depan|lalu|kemarin))',
          (RegExpMatch m) => on(_upcoming(today, _days[m[1]!.toLowerCase()]!)));

  // 7) How long it takes. "2 jam 15 menit", but "gate 3 jam 9" is a gate and a time.
  bool takes(String h, [String m = '0']) {
    final int n = (double.parse(h.replaceAll(',', '.')) * 60).round() + int.parse(m);
    if (n < 1 || n > _maxMinutes) return false;
    minutes = n;
    return true;
  }

  take('\\b(\\d{1,2}) ?(?:$hours) ?(\\d{1,2}) ?(?:$min)\\b',
          (RegExpMatch m) => takes(m[1]!, m[2]!)) ||
      take('\\b(\\d{1,2}(?:[.,]\\d)?) ?(?:$hours)\\b(?! (?:\\d|tangan|dinding))',
          (RegExpMatch m) => takes(m[1]!)) ||
      take('\\b(\\d{1,3}) ?(?:$min)\\b', (RegExpMatch m) => takes('0', m[1]!));

  // 8) When.
  bool at(RegExpMatch m) {
    final int? hour = _hourOf(
        int.parse(m[1]!), m[3] ?? (m.groupCount > 3 ? m[4] : null) ?? part);
    if (hour == null || int.parse(m[2] ?? '0') > 59) return false;
    time = '${two(hour)}:${m[2] ?? '00'}';
    return true;
  }

  bool plainly(RegExpMatch m) {
    final int? hour =
        m[1]!.length == 1 && part != null ? _hourOf(int.parse(m[1]!), part) : int.parse(m[1]!);
    if (hour == null || hour >= 24 || int.parse(m[2]!) >= 60) return false;
    time = '${two(hour)}:${m[2]}';
    return true;
  }

  if (time == null) {
    take('\\b(?:at )?(\\d{1,2})(?:[:.](\\d{2}))? ?(am|pm)\\b', at) ||
        // "Makan malam jam 7" is at 19:00, and stays "Makan malam".
        take(
            '\\b(?:jam|pukul) (\\d{1,2})(?:[:.](\\d{2}))?(?: ($_part))?(?<=\\b(?:($_part) )?(?:jam|pukul) [\\d:.]+(?: \\w+)?)\\b(?! malam| ?-)',
            at) ||
        take('\\bat (\\d{1,2}):(\\d{2})\\b', plainly) ||
        take('(?<![\\d.:])\\b([01]\\d|2[0-3]):([0-5]\\d)\\b(?! ?-)', plainly);
  }

  // 9) How long, in short: "45m", "1j30m". Only at either end, for "10m cable" is a
  //    cable, and 100 m are run.
  const String short = '(?:(\\d{1,2})[hj] ?(\\d{1,2})m|(\\d{1,2}(?:[.,]\\d)?)[hj]|(\\d{1,3})m)';
  bool inShort(RegExpMatch m) =>
      int.parse(m[4] ?? '1') % 100 != 0 &&
      (m[4] != null ? takes('0', m[4]!) : takes(m[1] ?? m[3]!, m[2] ?? '0'));
  if (minutes == null && !take('(?<= )$short \$', inShort)) take('^ $short(?= )', inShort);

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
    interval: interval,
    byWeekday: byWeekday,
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
