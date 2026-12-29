import '../core/json.dart';

/// How long a session of each kind is, and how much focus is enough for a day.
/// In minutes. An older server says none of it, and then it is what follows.
class FocusSettings {
  const FocusSettings({
    this.focusMin = 25,
    this.shortBreakMin = 5,
    this.longBreakMin = 15,
    this.goalMin,
    this.dayMinutes = _fourHours,
  });

  static const List<int> _fourHours = <int>[240, 240, 240, 240, 240, 240, 240];

  /// Time for tasks on each day of the week, Sunday first.
  final List<int> dayMinutes;

  final int focusMin;
  final int shortBreakMin;
  final int longBreakMin;

  /// Null: no goal.
  final int? goalMin;

  int seconds(String type) =>
      60 *
      switch (type) {
        'short-break' => shortBreakMin,
        'long-break' => longBreakMin,
        _ => focusMin,
      };

  factory FocusSettings.fromJson(Map<String, dynamic> j) => FocusSettings(
        focusMin: asInt(j['focusMin'], 25),
        shortBreakMin: asInt(j['shortBreakMin'], 5),
        longBreakMin: asInt(j['longBreakMin'], 15),
        goalMin: j['focusGoalMin'] == null ? null : asInt(j['focusGoalMin']),
        dayMinutes: asIntList(j['dayMinutes']).length == 7
            ? asIntList(j['dayMinutes'])
            : _fourHours,
      );
}

class User {
  User({required this.id, required this.email, this.name, this.focus = const FocusSettings()});

  final FocusSettings focus;

  final String id;
  final String email;
  final String? name;

  factory User.fromJson(Map<String, dynamic> j) => User(
        id: asString(j['id']),
        email: asString(j['email']),
        name: asStringOrNull(j['name']),
        focus: FocusSettings.fromJson(j),
      );

  String get displayName => (name != null && name!.isNotEmpty) ? name! : email;
}

class AuthTokens {
  AuthTokens({required this.accessToken, required this.refreshToken});
  final String accessToken;
  final String refreshToken;
}

/// The register/login/refresh response: a user plus a bearer token pair.
class AuthSession {
  AuthSession({required this.user, required this.tokens});
  final User user;
  final AuthTokens tokens;

  factory AuthSession.fromJson(Map<String, dynamic> j) => AuthSession(
        user: User.fromJson(asMap(j['user'])),
        tokens: AuthTokens(
          accessToken: asString(j['accessToken']),
          refreshToken: asString(j['refreshToken']),
        ),
      );
}
