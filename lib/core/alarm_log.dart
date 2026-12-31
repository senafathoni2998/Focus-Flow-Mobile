import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// The alarm for the reminder at [of] of the task [task], which is called [title]. It rings
/// at [at], which is later when it was put off, and on the second if it is [exact]. The
/// times are in milliseconds.
typedef SetAlarm = ({String task, int of, int at, String title, bool exact});

/// Which alarms were set for reminders, and by news of when.
///
/// Android forgets an alarm once it has rung, and does not say that it did. Without this
/// the app would show again what came while it was closed.
///
/// Read from disk each time. With the app closed, another isolate writes here as well.
class AlarmLog {
  AlarmLog({Directory? directory}) : _directory = directory;

  final Directory? _directory;

  Future<File> get _file async =>
      File('${(_directory ?? await getApplicationDocumentsDirectory()).path}/alarms.json');

  /// [asOf]: when the server was asked for what they were set by. Null: it never was.
  Future<({DateTime? asOf, List<SetAlarm> set})> read() async {
    try {
      final Map<String, dynamic> all =
          jsonDecode(await (await _file).readAsString()) as Map<String, dynamic>;
      final int? asOf = all['asOf'] as int?;
      return (
        asOf: asOf == null ? null : DateTime.fromMillisecondsSinceEpoch(asOf),
        set: <SetAlarm>[
          for (final Object? a in all['set'] as List<Object?>)
            if (setAlarmOf(a) case final SetAlarm it) it,
        ],
      );
    } catch (_) {
      return (asOf: null, set: const <SetAlarm>[]); // none yet, or nothing that can be read
    }
  }

  /// Beside the old one first: half a file would say that nothing was ever set. Under a name
  /// of its own, for the other isolate can be at it too.
  Future<void> write({required DateTime? asOf, required Iterable<SetAlarm> set}) async {
    final File file = await _file;
    final File half = File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    await half.writeAsString(
        jsonEncode(<String, Object?>{
          'asOf': asOf?.millisecondsSinceEpoch,
          'set': <Map<String, Object>>[for (final SetAlarm a in set) jsonOfAlarm(a)],
        }),
        flush: true);
    await half.rename(file.path);
  }
}

Map<String, Object> jsonOfAlarm(SetAlarm a) =>
    <String, Object>{'task': a.task, 'of': a.of, 'at': a.at, 'body': a.title, if (a.exact) 'exact': true};

/// Null for what an older version wrote down, which did not say for which reminder it was.
SetAlarm? setAlarmOf(Object? json) => switch (json) {
      {'task': final String task, 'of': final int of, 'at': final int at, 'body': final String title} =>
        (task: task, of: of, at: at, title: title, exact: json['exact'] == true),
      _ => null,
    };
