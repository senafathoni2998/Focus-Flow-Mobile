import '../core/date_format.dart';
import '../core/json.dart';

/// Where a goal with a last day would be by today to be there in time, as the
/// server works it out (`goalPace` in `goalStats.ts`).
class GoalPace {
  GoalPace({required this.expected, required this.behind, this.doneBy});

  /// In percent.
  final int expected;

  /// What is missing for that, in the goal's own measure. 0 when on pace.
  final int behind;

  /// yyyy-MM-dd at this pace, when there is enough to go by.
  final String? doneBy;

  factory GoalPace.fromJson(Map<String, dynamic> j) => GoalPace(
        expected: asInt(j['expected']),
        behind: asInt(j['behind']),
        doneBy: asStringOrNull(j['doneBy']),
      );

  Map<String, dynamic> toJson() =>
      <String, dynamic>{'expected': expected, 'behind': behind, 'doneBy': doneBy};
}

/// Server-computed goal progress (from `goalStats.ts`).
///
/// Without the days that are left: those change overnight, and this is kept.
class GoalProgress {
  GoalProgress({required this.percent, required this.isAchieved, this.pace});

  /// Null when there is none, and from an older server.
  final GoalPace? pace;

  final int percent; // 0-100
  final bool isAchieved;

  factory GoalProgress.fromJson(Map<String, dynamic> j) => GoalProgress(
        percent: asInt(j['percent']),
        isAchieved: asBool(j['isAchieved']),
        pace: j['pace'] is Map ? GoalPace.fromJson(asMap(j['pace'])) : null,
      );

  static GoalProgress empty() => GoalProgress(percent: 0, isAchieved: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'percent': percent,
        'isAchieved': isAchieved,
        if (pace != null) 'pace': pace!.toJson(),
      };
}

class Goal {
  Goal({
    required this.id,
    required this.title,
    this.description,
    required this.icon,
    required this.color,
    required this.progressType,
    this.targetValue,
    required this.currentValue,
    this.unit,
    required this.manualProgress,
    this.targetDate,
    required this.status,
    this.order,
    this.taskTotal,
    this.taskCompleted,
    required this.progress,
  });

  final String id;
  final String title;
  final String? description;
  final String icon;
  final String color;
  final String progressType; // manual | numeric | tasks
  final double? targetValue;
  final double currentValue;
  final String? unit;
  final int manualProgress;
  final DateTime? targetDate;
  final String status; // active | achieved | archived
  final int? order;
  final int? taskTotal;
  final int? taskCompleted;
  final GoalProgress progress;

  bool get isNumeric => progressType == 'numeric';
  bool get isManual => progressType == 'manual';
  bool get isTasks => progressType == 'tasks';

  factory Goal.fromJson(Map<String, dynamic> j) => Goal(
        id: asString(j['id']),
        title: asString(j['title']),
        description: asStringOrNull(j['description']),
        icon: asString(j['icon'], '🎯'),
        color: asString(j['color'], 'primary'),
        progressType: asString(j['progressType'], 'manual'),
        targetValue: asDoubleOrNull(j['targetValue']),
        currentValue: asDouble(j['currentValue']),
        unit: asStringOrNull(j['unit']),
        manualProgress: asInt(j['manualProgress']),
        targetDate: Dates.parseUtcDay(j['targetDate']),
        status: asString(j['status'], 'active'),
        order: j['order'] == null ? null : asInt(j['order']),
        taskTotal: j['taskTotal'] == null ? null : asInt(j['taskTotal']),
        taskCompleted: j['taskCompleted'] == null ? null : asInt(j['taskCompleted']),
        progress: j['progress'] is Map ? GoalProgress.fromJson(asMap(j['progress'])) : GoalProgress.empty(),
      );

  /// The inverse of [Goal.fromJson], for the offline overlay — which folds
  /// pending writes in JSON space so a PATCH body can be applied with the
  /// server's own key-presence semantics.
  ///
  /// `progress`, `taskTotal` and `taskCompleted` are emitted even though they
  /// are server-derived: [Goal.fromJson] substitutes GoalProgress.empty() when
  /// `progress` is missing, so dropping them here would show every overlaid goal
  /// at 0% the moment any edit was pending.
  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'description': description,
        'icon': icon,
        'color': color,
        'progressType': progressType,
        'targetValue': targetValue,
        'currentValue': currentValue,
        'unit': unit,
        'manualProgress': manualProgress,
        'targetDate': targetDate == null ? null : Dates.ymd(targetDate!),
        'status': status,
        'order': order,
        'taskTotal': taskTotal,
        'taskCompleted': taskCompleted,
        'progress': progress.toJson(),
      };
}
