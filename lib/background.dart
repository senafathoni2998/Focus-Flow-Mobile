import 'dart:convert';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'core/api_client.dart';
import 'core/api_exception.dart';
import 'core/config.dart';
import 'core/json.dart';
import 'core/l10n.dart';
import 'core/news.dart';
import 'core/notifications.dart';
import 'core/offline/write_queue_store.dart';
import 'core/reminders.dart';
import 'core/response_cache.dart';
import 'core/token_storage.dart';
import 'data/sync_repository.dart';
import 'data/task_repository.dart';
import 'models/task.dart';
import 'providers/language_provider.dart';

/// What Android runs about once an hour while the app is not on the screen, in an isolate
/// of its own (RefreshJob.kt).
///
/// A closed app does not hear of what happens on the web. Without this its alarms rang for
/// tasks that were finished there, and not for reminders that were set there.
@pragma('vm:entry-point')
Future<void> refreshReminders() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  try {
    await checkReminders();
  } catch (e) {
    debugPrint('[background] $e'); // no signal, most of the time: the next one will do
  }
  await const MethodChannel('focusflow/refresh').invokeMethod<void>('done');
}

/// Set the alarms as the app would, if it were opened now. Throws when the server cannot be
/// reached, and they stay as they are.
///
/// Reads what the app keeps, and changes nothing of it: the app can be there as well. What
/// it hears is for the app to put in its list (see [News]).
@visibleForTesting
Future<void> checkReminders({
  TokenStorage? storage,
  WriteQueueStore? queue,
  ResponseCache? copies,
  LanguageStore? language,
  DateTime Function() clock = DateTime.now,
}) async {
  final _Borrowed keys = _Borrowed(storage ?? TokenStorage());
  final String? user = await keys.getUserId();
  if (await keys.getAccessToken() == null || user == null) return;
  final WriteQueueStore unsent = (queue ?? WriteQueueStore())..setScope(user);
  final ResponseCache kept = (copies ?? ResponseCache())..setScope(user);
  final QueueDoc doc = await unsent.peek();
  final Object? copy = await kept.read('/tasks');
  final LanguageChoice? spoken = await (language ?? const LanguageStore()).read();
  if (spoken != null) L10n.choice = spoken;

  bool over = false;
  final ApiClient api = ApiClient(
    storage: keys,
    apiBase: AppConfig(baseUrl: await keys.getBaseUrl() ?? AppConfig.fallbackBaseUrl).apiBase,
    onSessionExpired: () => over = true,
  );
  final News news;
  try {
    news = await _ask(api, clock(), copy == null ? null : doc.syncCursor);
  } on ApiException {
    // Signed out from the web, for instance.
    if (over) await NotificationService.instance.stopReminding();
    rethrow;
  }
  // The app is there after all, and was sending what had waited. Which of it is in that
  // answer, only the app can tell.
  if (jsonEncode(await unsent.peek()) != jsonEncode(doc)) return;
  // First, for whoever sees that these alarms are newer than its list looks for it.
  await kept.write(News.key, news.toJson());
  await ringFor(
    news.over(asMapList(asMap(copy)['tasks'])),
    waiting: doc.ops,
    refused: doc.dead,
    ids: doc.idMap,
    asOf: news.asOf,
  );
}

/// What has changed since the [cursor] that goes with the list of the app. All of it when
/// there is none yet. All of it every hour would be megabytes a day.
Future<News> _ask(ApiClient api, DateTime now, String? cursor) async {
  if (cursor == null) {
    final List<Task> all = await TaskRepository(api).list();
    return News(asOf: now, tasks: <Map<String, dynamic>>[for (final Task t in all) t.toJson()], full: true);
  }
  final SyncDelta since = await SyncRepository(api).since(cursor);
  return News(asOf: now, tasks: since.tasks, deleted: <String>{
    for (final ({String id, String type}) gone in since.deleted)
      if (gone.type == 'task') gone.id,
  });
}

/// The keys of the app. A new one, for a request that the server refused, is for this check
/// alone, and the app gets its own.
class _Borrowed extends TokenStorage {
  _Borrowed(this._kept);

  final TokenStorage _kept;
  (String, String)? _new;

  @override
  Future<String?> getAccessToken() async => _new?.$1 ?? await _kept.getAccessToken();
  @override
  Future<String?> getRefreshToken() async => _new?.$2 ?? await _kept.getRefreshToken();
  @override
  Future<String?> getUserId() => _kept.getUserId();
  @override
  Future<String?> getBaseUrl() => _kept.getBaseUrl();
  @override
  Future<void> saveTokens({required String access, required String refresh}) async =>
      _new = (access, refresh);
  @override
  Future<void> clearTokens() async {}
}

/// Have Android do that from now on, or stop it.
Future<void> askNowAndThen(bool on) async {
  try {
    await const MethodChannel('focusflow/app').invokeMethod<void>('refreshReminders', on);
  } catch (e) {
    debugPrint('[background] not planned: $e'); // the open app does without
  }
}
