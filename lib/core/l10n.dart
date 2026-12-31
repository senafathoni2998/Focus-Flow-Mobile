import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';

import 'indonesian.dart';

/// What the app says, in the language of whoever reads it. The way of the web's
/// `i18n`: the English text is its own key, `tr('Settings')`, so the code can be read,
/// and what has no translation yet is still something to read. (The web calls it `t`,
/// which here is what a task or a tag is called.)
///
/// There is no `BuildContext` in it, so that notifications, the home-screen widget
/// and the like can use it. The app rebuilds what is on the screen when the language
/// changes (see `FocusFlowApp`).

/// What was chosen in Settings.
enum LanguageChoice { phone, en, id }

/// The choice, kept here for who has no providers. `languageProvider` sets it.
class L10n {
  static LanguageChoice choice = LanguageChoice.phone;

  static Translator get now => switch (choice) {
        LanguageChoice.en => Translator.english,
        LanguageChoice.id => Translator.indonesian,
        LanguageChoice.phone => _isIndonesian(_phone()) ? Translator.indonesian : Translator.english,
      };

  static Locale _phone() {
    try {
      return WidgetsBinding.instance.platformDispatcher.locale;
    } catch (_) {
      return PlatformDispatcher.instance.locale; // no binding, as in a plain test
    }
  }

  // Android still says "in" here and there, the old code of the language.
  static bool _isIndonesian(Locale l) => l.languageCode == 'id' || l.languageCode == 'in';
}

/// The one of the moment.
Translator get tr => L10n.now;

/// A word that English has one of and Indonesian two, is told apart by what follows a
/// bar: `tr('More|amount')`. In English that is left off again.
final RegExp _context = RegExp(r'\|[a-z]+$');

final RegExp _blank = RegExp(r'\{(\w+)\}');

/// What comes with a number, a day or a name in it, and so is no key as it stands.
/// From the server, or from where a text is made before it is known who reads it.
const List<String> kSaidShapes = <String>[
  'A tag can have at most {n} characters.',
  'A task can have at most {n} tags.',
  'A task can have at most {n} reminders.',
  'This was finished already. It is on {day} now.',
  'Export failed ({status})',
  '{provider} no longer offers the model {model}. Pick another provider in Settings, or set {name} on the server.',
  '{provider} takes no more questions for now. Try again in a little while.',
  '{provider} takes no more questions for the next {n} minutes.',
  'This is too long for {provider}. Make it shorter, or pick another provider in Settings.',
  '{provider} does not accept the key on the server.',
  '{provider} does not answer. Try again in a little while.',
  'The server redirected the request ({status}). Check the server URL in Settings.',
  'The server redirected to {location} — use that address in Settings instead.',
  'Request failed ({status}).',
  'This waited more than {n} days without a connection.',
  'This is not on the server yet ({why}). Open it and save it first.',
];

/// The summary of a queued change, as `summaryFor` writes it. `{x}` is the name in
/// quotes, or "a task" and the like, and `{d}` how much.
const List<String> kSummaryShapes = <String>[
  'New task {x}',
  'Edit {x}',
  'Complete {x}',
  'Delete {x}',
  'Move {x}',
  'Reopen {x}',
  'Restore {x}',
  'New list {x}',
  'Delete list {x}',
  'New goal {x}',
  'Edit goal {x}',
  'Delete goal {x}',
  'Change goal status {x}',
  'New habit {x}',
  'Edit habit {x}',
  'Delete habit {x}',
  'Restore habit {x}',
  'Archive habit {x}',
  'Progress {d} on goal {x}',
  'Check in {d} on habit {x}',
  'Make it {d} on habit {x}',
];

const Map<String, String> _nameless = <String, String>{
  'a task': 'tugas',
  'a list': 'daftar',
  'a goal': 'tujuan',
  'a habit': 'kebiasaan',
  'a focus session': 'sesi fokus',
};

RegExp _like(String shape) => RegExp(
      '^${RegExp.escape(shape).replaceAll(r'\{x\}', '(".*"|a (?:task|list|goal|habit|focus session))').replaceAll(r'\{d\}', r'([+\-.\d]*)').replaceAll(RegExp(r'\\\{\w+\\\}'), '(.+?)')}\$',
      dotAll: true,
    );

const Map<String, String> _dayNames = <String, String>{
  'Sun': 'Min', 'Mon': 'Sen', 'Tue': 'Sel', 'Wed': 'Rab', 'Thu': 'Kam', 'Fri': 'Jum', 'Sat': 'Sab',
};
const Map<String, String> _monthNames = <String, String>{'May': 'Mei', 'Aug': 'Agu', 'Oct': 'Okt', 'Dec': 'Des'};

/// "Mon, Dec 28" -> "Sen, 28 Des", for the days that the server writes out.
String _serverDay(String day) => day.replaceFirstMapped(
    RegExp(r'^(\w{3}), (\w{3}) (\d+)$'),
    (Match m) => '${_dayNames[m[1]] ?? m[1]}, ${m[3]} ${_monthNames[m[2]] ?? m[2]}');

class Translator {
  const Translator._(this.isIndonesian);

  static const Translator english = Translator._(false);

  static Translator get indonesian {
    // Fills in its tables at once; nothing to wait for.
    if (!_dates) {
      initializeDateFormatting('id');
      _dates = true;
    }
    return const Translator._(true);
  }

  static bool _dates = false;

  final bool isIndonesian;

  String get code => isIndonesian ? 'id' : 'en';

  String call(String text, [Map<String, Object?>? values]) {
    final String said =
        (isIndonesian ? kIndonesian[text] : null) ?? text.replaceFirst(_context, '');
    return values == null
        ? said
        : said.replaceAllMapped(_blank, (Match m) => values[m[1]]?.toString() ?? m[0]!);
  }

  /// One of two texts, by number: `tr.count(n, '1 task', '{n} tasks')`. In Indonesian
  /// there is only the second.
  String count(int n, String one, String many, [Map<String, Object?>? values]) =>
      call(n == 1 && !isIndonesian ? one : many, <String, Object?>{'n': n, ...?values});

  /// What came from elsewhere, in English: an error of the server, or one that was
  /// written down in the queue. It is put into Indonesian here, where it is shown.
  /// What is not known stays as it is.
  String said(String text) {
    if (!isIndonesian) return text;
    final String? known = kIndonesian[text];
    if (known != null) return known;
    for (final String shape in kSaidShapes) {
      final RegExpMatch? found = _like(shape).firstMatch(text);
      if (found == null) continue;
      final List<String> names = <String>[for (final Match m in _blank.allMatches(shape)) m[1]!];
      return call(shape, <String, Object?>{
        for (int i = 0; i < names.length; i++)
          names[i]: switch (names[i]) {
            'day' => _serverDay(found[i + 1]!),
            'why' => said(found[i + 1]!),
            _ => found[i + 1],
          },
      });
    }
    return text;
  }

  /// The summary of a queued change. It is written down in English, so that the file
  /// of the queue says the same whoever reads it, and translated when it is shown.
  /// The name in it is what somebody typed, and stays.
  String summary(String text) {
    if (!isIndonesian) return text;
    for (final String shape in kSummaryShapes) {
      final RegExpMatch? found = _like(shape).firstMatch(text);
      if (found == null) continue;
      final List<String> names = <String>[for (final Match m in _blank.allMatches(shape)) m[1]!];
      return call(shape, <String, Object?>{
        for (int i = 0; i < names.length; i++)
          names[i]: names[i] == 'd'
              ? found[i + 1]!.replaceFirst('.', ',')
              : _nameless[found[i + 1]] ?? found[i + 1],
      });
    }
    return said(text);
  }

  /// "8", "0.25" / "0,25" and "2,500,000" / "2.500.000": no more than two decimals,
  /// unless it is to be [exact].
  String number(num value, {bool exact = false}) =>
      NumberFormat(exact ? '#,##0.######' : '#,##0.##', isIndonesian ? 'id' : 'en').format(value);

  // ---- Days and times --------------------------------------------------------

  String _date(String english, String indonesian, DateTime d) =>
      DateFormat(isIndonesian ? indonesian : english, isIndonesian ? 'id' : null).format(d);

  /// "Mon, Dec 28" / "Sen, 28 Des"
  String day(DateTime d) => _date('EEE, MMM d', 'EEE, d MMM', d);

  /// "Monday, December 28" / "Senin, 28 Desember"
  String longDay(DateTime d) => _date('EEEE, MMMM d', 'EEEE, d MMMM', d);

  /// "Dec 28" / "28 Des"
  String date(DateTime d) => _date('MMM d', 'd MMM', d);

  /// "Dec 28, 2027" / "28 Des 2027"
  String dateWithYear(DateTime d) => _date('MMM d, y', 'd MMM y', d);

  /// "28 December" / "28 Desember"
  String dayMonth(DateTime d) => _date('d MMMM', 'd MMMM', d);

  String monthName(int month) => _date('MMMM', 'MMMM', DateTime(2000, month));

  /// "Mon" / "Sen"
  String shortWeekday(DateTime d) => _date('EEE', 'EEE', d);

  /// "Monday" / "Senin"
  String weekday(DateTime d) => _date('EEEE', 'EEEE', d);

  /// 0-6, Sunday first, as the server counts them. 2023-01-01 was a Sunday.
  String weekdayName(int day) => weekday(DateTime(2023, 1, 1 + day));

  /// "Su" / "Min", on a chip.
  String weekdayChip(int day) => call(const <String>[
        'Su|day', 'Mo|day', 'Tu|day', 'We|day', 'Th|day', 'Fr|day', 'Sa|day',
      ][day]);

  /// The letters above a calendar, Sunday first.
  List<String> get narrowWeekdays => isIndonesian
      ? const <String>['M', 'S', 'S', 'R', 'K', 'J', 'S']
      : const <String>['S', 'M', 'T', 'W', 'T', 'F', 'S'];

  /// "14:05" / "14.05"
  String clock(int hour, int minute) =>
      '${'$hour'.padLeft(2, '0')}${isIndonesian ? '.' : ':'}${'$minute'.padLeft(2, '0')}';

  /// "Jul 20, 2:30 PM" / "20 Jul, 14.30"
  String dateTime(DateTime d) => _date('MMM d, h:mm a', 'd MMM, HH.mm', d);

  /// "Jul 20, 14:30" / "20 Jul, 14.30"
  String stamp(DateTime d) => _date('MMM d, HH:mm', 'd MMM, HH.mm', d);

  /// "1h 30m" / "1 j 30 m"
  String minutes(int minutes) {
    final int h = minutes ~/ 60;
    final int m = minutes % 60;
    if (h > 0 && m > 0) return call('{h}h {m}m', <String, Object?>{'h': h, 'm': m});
    return h > 0 ? call('{h}h', <String, Object?>{'h': h}) : call('{m}m', <String, Object?>{'m': m});
  }

  /// "Tiap 2 minggu: Sen". The Indonesian side of `repeatLabel`.
  String repeat(String freq, int interval, List<int> byWeekday) {
    final String? unit = const <String, String>{
      'daily': 'hari',
      'weekly': 'minggu',
      'monthly': 'bulan',
      'yearly': 'tahun',
    }[freq];
    if (unit == null) return call('Repeats');
    final String every = 'Tiap ${interval > 1 ? '$interval ' : ''}$unit';
    if (freq != 'weekly' || byWeekday.isEmpty) return every;
    final List<int> days = <int>[...byWeekday]..sort();
    final String named = days.join() == '12345'
        ? 'hari kerja'
        : days.map((int d) => weekdayName(d).substring(0, 3)).join(', ');
    return interval > 1 ? '$every: $named' : 'Tiap $named';
  }
}
