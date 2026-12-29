import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/api_exception.dart';
import '../core/json.dart';
import '../data/auth_repository.dart';
import '../core/notifications.dart';
import '../core/offline/queue_flusher.dart';
import '../models/user.dart';
import 'chat_provider.dart';
import 'dashboard_provider.dart';
import 'filter_provider.dart';
import 'goals_provider.dart';
import 'habits_provider.dart';
import 'lists_provider.dart';
import 'providers.dart';
import 'saved_filters_provider.dart';
import 'session_provider.dart';
import 'tags_provider.dart';
import 'tasks_provider.dart';
import 'write_queue_provider.dart';

enum AuthStatus { unknown, authenticated, unauthenticated }

class AuthState {
  const AuthState({required this.status, this.user});
  final AuthStatus status;
  final User? user;

  bool get isAuthenticated => status == AuthStatus.authenticated;

  AuthState copyWith({AuthStatus? status, User? user}) =>
      AuthState(status: status ?? this.status, user: user ?? this.user);
}

class AuthController extends StateNotifier<AuthState> {
  AuthController(this._ref) : super(const AuthState(status: AuthStatus.unknown)) {
    addListener((AuthState now) {
      // Signed in without a profile says nothing about the settings.
      if (now.isAuthenticated && now.user == null) return;
      _ref.read(focusSettingsProvider.notifier).state = now.user?.focus ?? const FocusSettings();
    }, fireImmediately: false);
    _bootstrap();
  }

  final Ref _ref;

  /// On launch: apply any saved base-URL override, then validate a stored token.
  ///
  /// The whole body is guarded: the two secure-storage reads used to sit OUTSIDE
  /// the try below, so a PlatformException from flutter_secure_storage (an entry
  /// that can't be decrypted after an Android backup is restored onto a different
  /// device) left `status` at AuthStatus.unknown forever. AuthGate renders the
  /// splash for `unknown`, so the app hung on its spinner with no error, no login
  /// screen, and no in-app way out.
  Future<void> _bootstrap() async {
    try {
      await _bootstrapInner();
    } catch (_) {
      state = const AuthState(status: AuthStatus.unauthenticated);
    }
  }

  Future<void> _bootstrapInner() async {
    final storage = _ref.read(tokenStorageProvider);
    final savedBase = await storage.getBaseUrl();
    if (savedBase != null && savedBase.isNotEmpty) {
      _ref.read(apiBaseProvider.notifier).state = savedBase;
    }

    final token = await storage.getAccessToken();
    if (token == null || token.isEmpty) {
      state = const AuthState(status: AuthStatus.unauthenticated);
      return;
    }

    // Scope the cache from the STORED id, before any network call. On a cold
    // start with no connection me() fails, and scoping only on its success would
    // leave the cache unreadable in exactly the situation it exists for.
    final storedId = await storage.getUserId();
    if (storedId != null && storedId.isNotEmpty) _scopeCache(storedId);

    try {
      final user = await _ref.read(authRepositoryProvider).me();
      _scopeCache(user.id);
      await storage.setUserId(user.id);
      state = AuthState(status: AuthStatus.authenticated, user: user);
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        // Token genuinely invalid and refresh failed → sign out.
        await storage.clearTokens();
        state = const AuthState(status: AuthStatus.unauthenticated);
      } else {
        // Transient (offline / server down / 5xx): keep the tokens and open the
        // app optimistically. Data screens will show a retry; a later request
        // refreshes or, if truly unauthorized, triggers sign-out then.
        state = const AuthState(status: AuthStatus.authenticated, user: null);
      }
    } catch (_) {
      // Non-HTTP failure — treat as transient, keep the session.
      state = const AuthState(status: AuthStatus.authenticated, user: null);
    }
  }

  /// Drop every cached collection so one account never sees another's data.
  ///
  /// All the data controllers are root-scoped StateNotifierProviders that load in
  /// their constructor and are never rebuilt — there is a single ProviderScope and
  /// nothing invalidated them. Signing out and back in (or pointing the app at a
  /// different server) therefore left the previous session's tasks, lists, tags,
  /// habits, goals and dashboard on screen; lists and tags had no refresh path at
  /// all, so they persisted for the life of the process.
  void resetSession() {
    _ref.invalidate(tasksControllerProvider);
    _ref.invalidate(listsControllerProvider);
    _ref.invalidate(tagsControllerProvider);
    _ref.invalidate(habitsControllerProvider);
    _ref.invalidate(goalsControllerProvider);
    _ref.invalidate(savedFiltersControllerProvider);
    _ref.invalidate(dashboardControllerProvider);
    _ref.invalidate(taskFilterProvider);
    _ref.invalidate(refusedLinesProvider);
    _ref.invalidate(shellTabProvider);
  }

  /// Drop what is only on this phone and can't be loaded again: the conversation
  /// with the assistant, and notifications. When a session merely expired these wait
  /// for whoever signs in, and go if that is somebody else.
  Future<void> _forgetOwner() async {
    _ref.invalidate(chatControllerProvider);
    await NotificationService.instance.clear();
  }

  /// Point the on-disk cache at this user, so one account can never read
  /// another's cached responses off disk — the same leak resetSession() closes
  /// in memory.
  void _scopeCache(String? userId) {
    _ref.read(responseCacheProvider).setScope(userId);
    _ref.read(servingCacheProvider.notifier).state = false;
    // The write queue is scoped in the SAME place, and from the same stored id,
    // so a queue built on a plane is readable the moment the app reopens — which
    // is the only situation it exists for.
    final QueueFlusher queue = _ref.read(queueFlusherProvider);
    unawaited(queue.setScope(userId));
    // Another account: a timer of their own. The session under way waits in the file
    // of its owner until they are back, as it does on the web.
    if (queue.account == null) _ref.invalidate(focusControllerProvider);
  }

  Future<void> login(String email, String password) async =>
      _enter(await _ref.read(authRepositoryProvider).login(email, password));

  Future<void> register(String email, String password, {String? name}) async =>
      _enter(await _ref.read(authRepositoryProvider).register(email, password, name: name));

  Future<void> _enter(AuthSession session) async {
    final storage = _ref.read(tokenStorageProvider);
    await storage.saveTokens(
        access: session.tokens.accessToken, refresh: session.tokens.refreshToken);
    final bool somebodyElse = await storage.getUserId() != session.user.id;
    await storage.setUserId(session.user.id);
    if (somebodyElse) await _forgetOwner();
    resetSession();
    _scopeCache(session.user.id);
    state = AuthState(status: AuthStatus.authenticated, user: session.user);
    // Signing in says who, and not how they like things.
    unawaited(refreshUser());
  }

  /// Unsent writes that would be lost by signing out. The caller MUST show
  /// these to the user before calling [logout] with `discardUnsent: true`.
  int get unsentCount => _ref.read(unsentCountProvider);

  Future<void> logout({bool discardUnsent = false}) async {
    // Guarded: a throw from secure storage used to abort sign-out silently,
    // leaving the user apparently logged in.
    try {
      await _ref.read(tokenStorageProvider).clearTokens();
    } catch (_) {
      // Best effort — sign out locally regardless.
    }
    // The write queue is RETAINED unless the user explicitly chose to drop it.
    // It is their own unsent work, not the server's cached data, and the two
    // must not share a retention policy: the file stays under this account's
    // scope, unreadable by any other, and flushes when they sign back in.
    if (discardUnsent) {
      // Before unscoping, for the same reason the cache is: clearScope() is
      // scope-aware, so dropping the scope first would strand the file on disk.
      await _ref.read(queueFlusherProvider).discardAllForSignOut();
    }
    // Wipe the cache BEFORE unscoping: clear() is scope-aware, so dropping the
    // scope first would leave the files on disk for the next account to inherit.
    await _ref.read(responseCacheProvider).clear();
    _scopeCache(null);
    resetSession();
    // Before the notifications go, so that no reminder rings after them.
    state = const AuthState(status: AuthStatus.unauthenticated);
    await _forgetOwner();
  }

  /// Point the app at another address, where nobody is signed in yet.
  ///
  /// Tokens are stored under a bare key with no origin component, and onRequest
  /// attaches them unconditionally — so pointing the app at a different host used to
  /// hand that host the previous server's 30-day access token, and its 90-day refresh
  /// token on the 401 that followed. Neither is revocable server-side. Signing out on
  /// an origin change keeps credentials with the server that issued them.
  ///
  /// FIRST, not after it. A new address builds the client and the write queue anew at
  /// once. Until the tokens were gone the new host was asked for the tasks, with them;
  /// and the new queue had not read what was unsent, and wrote over it.
  Future<void> useServer(String address) async {
    if (address != _ref.read(apiBaseProvider)) await logout();
    await _ref.read(tokenStorageProvider).setBaseUrl(address);
    _ref.read(apiBaseProvider.notifier).state = address;
  }

  /// Delete the account on the server, then leave locally.
  ///
  /// The write queue is DISCARDED, not retained as on sign-out: the retention
  /// rule exists because the queue is the user's own unsent work that will
  /// flush when they sign back in — and there is no account to sign back
  /// into. The caller shows the count before asking for the password.
  Future<void> deleteAccount(String password) async {
    await _ref.read(authRepositoryProvider).deleteAccount(password);
    await logout(discardUnsent: true);
  }

  /// Needs a connection, and throws without one.
  Future<void> saveProfile(Map<String, dynamic> body) async {
    final AuthState asked = state;
    final AuthRepository repo = _ref.read(authRepositoryProvider);
    final Map<String, dynamic> me = await repo.updateMe(body);
    // Not if somebody else is here by now.
    if (!mounted || !state.isAuthenticated || state.user?.id != asked.user?.id) return;
    state = AuthState(status: AuthStatus.authenticated, user: User.fromJson(asMap(me['user'])));
    await repo.keepCopy(me);
  }

  /// Needs a connection, and throws without one. See [AuthRepository.changePassword].
  Future<void> changePassword(String password, String? newPassword) async {
    final ApiClient api = _ref.read(apiClientProvider);
    final AuthRepository repo = _ref.read(authRepositoryProvider);
    final QueueFlusher queue = _ref.read(queueFlusherProvider);
    final String? account = queue.account;
    // Or a change on its way goes out with a token that no longer counts.
    queue.pauseForAuth();
    try {
      await api.replacingTokens(() async {
        final AuthSession session = await repo.changePassword(password, newPassword);
        if (queue.account != account) return; // signed out meanwhile
        await _ref.read(tokenStorageProvider).saveTokens(
            access: session.tokens.accessToken, refresh: session.tokens.refreshToken);
      });
    } finally {
      // Goes on with what has been waiting.
      if (account != null && queue.account == account) unawaited(queue.setScope(account));
    }
  }

  /// Invoked by the API client when a token refresh fails mid-session.
  void onSessionExpired() {
    if (state.status != AuthStatus.unauthenticated) {
      // PAUSE, never discard. This can fire while the app is backgrounded, so it
      // is not a decision the user made — and we genuinely do not know whether
      // the in-flight write committed. Its idempotency key is intact, so signing
      // back in replays it and the server resolves it either way.
      _ref.read(queueFlusherProvider).pauseForAuth();
      resetSession();
      state = const AuthState(status: AuthStatus.unauthenticated);
    }
  }

  /// Fetch the profile again: the settings in it may have been changed on the web,
  /// and bootstrap may have opened the app optimistically without one.
  ///
  /// `me()` was only ever called from _bootstrap, so a backend that was restarting
  /// at cold start (502, not 401) left `user: null` for the whole process: Settings
  /// showed "FocusFlow user" with a blank email and the dashboard greeted "Hi 👋".
  Future<void> refreshUser() async {
    final asked = state;
    if (asked.status != AuthStatus.authenticated) return;
    try {
      final user = await _ref.read(authRepositoryProvider).me();
      // Not if they signed out meanwhile, whoever has signed in since.
      if (mounted && identical(state, asked)) {
        state = AuthState(status: AuthStatus.authenticated, user: user);
      }
    } catch (_) {
      // Leave the optimistic session alone; a later call can try again.
    }
  }
}

final authControllerProvider =
    StateNotifierProvider<AuthController, AuthState>((ref) => AuthController(ref));
