import 'focus_session.dart';

/// The focus session under way, as it is kept on disk so that it outlives the app.
///
/// What is kept is when it ENDS, not how much was left: nobody counts while the
/// app is closed.
class KeptFocus {
  const KeptFocus({required this.session, this.taskId, this.endsAt, this.left = Duration.zero});

  final FocusSession session;

  /// The task chosen on the screen.
  final String? taskId;

  /// Null while it is paused.
  final DateTime? endsAt;

  /// How much was left when it was paused.
  final Duration left;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'session': <String, dynamic>{
          'id': session.id,
          'type': session.type,
          'duration': session.duration,
          'startTime': session.startTime.toUtc().toIso8601String(),
          if (session.taskId != null) 'taskId': session.taskId,
        },
        if (taskId != null) 'taskId': taskId,
        if (endsAt != null) 'endsAt': endsAt!.toUtc().toIso8601String(),
        'leftMs': left.inMilliseconds,
      };

  /// Null for anything it can't make sense of.
  static KeptFocus? fromJson(Object? raw) {
    if (raw is! Map || raw['session'] is! Map) return null;
    final FocusSession session =
        FocusSession.fromJson(Map<String, dynamic>.from(raw['session'] as Map));
    if (session.id.isEmpty) return null;
    final Object? left = raw['leftMs'];
    return KeptFocus(
      session: session,
      taskId: raw['taskId'] is String ? raw['taskId'] as String : null,
      endsAt: DateTime.tryParse('${raw['endsAt']}')?.toLocal(),
      left: Duration(milliseconds: left is int ? left : 0),
    );
  }
}
