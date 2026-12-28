import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/config.dart';
import '../core/response_cache.dart';
import '../core/token_storage.dart';
import '../data/analytics_repository.dart';
import '../data/auth_repository.dart';
import '../data/goal_repository.dart';
import '../data/habit_repository.dart';
import '../data/list_repository.dart';
import '../data/reminder_repository.dart';
import '../data/chat_repository.dart';
import '../data/saved_filter_repository.dart';
import '../data/session_repository.dart';
import '../data/sync_repository.dart';
import '../data/tag_repository.dart';
import '../data/task_repository.dart';
import 'auth_provider.dart';
import 'server_pull.dart';

/// Secure on-device storage for tokens + the base-URL override.
final tokenStorageProvider = Provider<TokenStorage>((ref) => TokenStorage());

/// The API origin (scheme+host+port). Seeded from the compile-time default and
/// overridden at startup (from storage) or via Settings.
final apiBaseProvider = StateProvider<String>((ref) => AppConfig.fallbackBaseUrl);

/// The Dio-backed client. Rebuilds whenever the base URL changes. On a refresh
/// failure it flips auth to unauthenticated via the auth controller.
final responseCacheProvider = Provider<ResponseCache>((ref) => ResponseCache());

/// True while the app is showing data read from disk because the server could
/// not be reached. Surfaced in the UI so "everything looks normal but is hours
/// old" is never a silent state.
final servingCacheProvider = StateProvider<bool>((ref) => false);

// The variable type is written out because the callbacks below read providers that
// read this one — a cycle for Dart's TYPE INFERENCE, though not at runtime: they
// run long after both are built.
final Provider<ApiClient> apiClientProvider = Provider<ApiClient>((ref) {
  final storage = ref.watch(tokenStorageProvider);
  final base = ref.watch(apiBaseProvider);
  return ApiClient(
    storage: storage,
    apiBase: AppConfig(baseUrl: base).apiBase,
    onSessionExpired: () => ref.read(authControllerProvider.notifier).onSessionExpired(),
    cache: ref.watch(responseCacheProvider),
    onServingCache: (serving) {
      final notifier = ref.read(servingCacheProvider.notifier);
      if (notifier.state == serving) return;
      notifier.state = serving;
      if (!serving) ref.read(serverPullProvider).serverIsBack();
    },
  );
});

// ---- Repositories (rebuild with the client) ----------------------------------

final authRepositoryProvider = Provider((ref) => AuthRepository(ref.watch(apiClientProvider)));
final taskRepositoryProvider = Provider((ref) => TaskRepository(ref.watch(apiClientProvider)));
final listRepositoryProvider = Provider((ref) => ListRepository(ref.watch(apiClientProvider)));
final tagRepositoryProvider = Provider((ref) => TagRepository(ref.watch(apiClientProvider)));
final habitRepositoryProvider = Provider((ref) => HabitRepository(ref.watch(apiClientProvider)));
final goalRepositoryProvider = Provider((ref) => GoalRepository(ref.watch(apiClientProvider)));
final reminderRepositoryProvider = Provider((ref) => ReminderRepository(ref.watch(apiClientProvider)));
final analyticsRepositoryProvider = Provider((ref) => AnalyticsRepository(ref.watch(apiClientProvider)));
final sessionRepositoryProvider = Provider((ref) => SessionRepository(ref.watch(apiClientProvider)));
final savedFilterRepositoryProvider = Provider((ref) => SavedFilterRepository(ref.watch(apiClientProvider)));
final chatRepositoryProvider = Provider((ref) => ChatRepository(ref.watch(apiClientProvider)));
final syncRepositoryProvider = Provider((ref) => SyncRepository(ref.watch(apiClientProvider)));

/// The destinations of the home screen, in the order of the bar at the bottom.
enum ShellTab { today, upcoming, tasks, habits, more }

/// The one that is shown. A provider so that a search hit can lead back to the
/// tasks.
final shellTabProvider = StateProvider<ShellTab>((ref) => ShellTab.today);
