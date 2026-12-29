import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/focus_session.dart';
import '../models/kept_focus.dart';
import '../models/user.dart';
import 'dashboard_provider.dart';
import 'filter_provider.dart';
import '../core/offline/queue_flusher.dart';
import '../core/notifications.dart';
import '../core/offline/queue_op.dart';
import 'providers.dart';
import 'write_queue_provider.dart';
import 'tasks_provider.dart';
import 'today_provider.dart';

/// What the account says. Set by the auth controller.
final focusSettingsProvider = StateProvider<FocusSettings>((ref) => const FocusSettings());

const kFocusLabels = <String, String>{
  'pomodoro': 'Focus',
  'short-break': 'Short break',
  'long-break': 'Long break',
};

enum FocusPhase { idle, running, paused }

class FocusState {
  const FocusState({
    this.phase = FocusPhase.idle,
    this.type = 'pomodoro',
    this.session,
    this.taskId,
    this.remaining = const Duration(minutes: 25),
    this.busy = false,
    this.error,
    this.lengths = const FocusSettings(),
  });

  /// How long the next session of each kind will be.
  final FocusSettings lengths;

  final FocusPhase phase;
  final String type;
  final FocusSession? session;
  final String? taskId;
  final Duration remaining;
  final bool busy;
  final String? error;

  /// A session under way keeps the length it was started with.
  int get plannedSeconds {
    final int started = session?.duration ?? 0;
    return started > 0 ? started : lengths.seconds(type);
  }

  /// "24:28". All of it in minutes, as on the web: a session can take four hours.
  String get left {
    final String seconds = '${remaining.inSeconds % 60}'.padLeft(2, '0');
    return '${'${remaining.inMinutes}'.padLeft(2, '0')}:$seconds';
  }

  double get progress {
    final total = plannedSeconds;
    if (total <= 0) return 0;
    final done = total - remaining.inSeconds;
    return (done / total).clamp(0.0, 1.0);
  }

  FocusState copyWith({
    FocusPhase? phase,
    String? type,
    FocusSession? session,
    bool clearSession = false,
    String? taskId,
    bool clearTaskId = false,
    Duration? remaining,
    bool? busy,
    String? error,
    bool clearError = false,
    FocusSettings? lengths,
  }) =>
      FocusState(
        lengths: lengths ?? this.lengths,
        phase: phase ?? this.phase,
        type: type ?? this.type,
        session: clearSession ? null : (session ?? this.session),
        taskId: clearTaskId ? null : (taskId ?? this.taskId),
        remaining: remaining ?? this.remaining,
        busy: busy ?? this.busy,
        error: clearError ? null : (error ?? this.error),
      );
}

/// Drives the focus timer.
///
/// The countdown is ANCHORED TO A DEADLINE, not decremented once per tick. The
/// web timer decremented, which meant it stopped advancing whenever the tab was
/// throttled or the machine slept and then "completed" hours late, writing a
/// single multi-hour pomodoro into every focus metric. A phone backgrounds and
/// dozes far more aggressively than a browser tab, so the same design would fail
/// harder here. The ticker only re-reads the clock; suspending it changes nothing
/// except how often the label repaints, and on resume the remaining time is
/// simply correct.
///
/// The server independently clamps endTime to startTime + duration, so even a
/// client that lies cannot inflate the numbers.
///
/// It is on disk as well, next to the write queue: Android closes an app in the
/// background whenever it likes, and people swipe it away. The session used to go
/// with it, and stayed "running" on the server.
class FocusController extends StateNotifier<FocusState> {
  FocusController(this._ref) : super(const FocusState()) {
    _ref.listen<FocusSettings>(focusSettingsProvider, (_, FocusSettings lengths) {
      state = state.copyWith(
        lengths: lengths,
        remaining: state.phase == FocusPhase.idle
            ? Duration(seconds: lengths.seconds(state.type))
            : null,
      );
    }, fireImmediately: true);
    _ref.listen<KeptFocus?>(keptFocusProvider, (_, KeptFocus? kept) => _takeUp(kept),
        fireImmediately: true);
  }

  final Ref _ref;
  QueueFlusher get _queue => _ref.read(queueFlusherProvider);

  Timer? _ticker;
  DateTime? _deadline;

  DateTime _now() => _ref.read(clockProvider)();

  /// Go on where the app was closed. What ended in the meantime is finished by the
  /// first tick.
  void _takeUp(KeptFocus? kept) {
    if (kept == null || state.phase != FocusPhase.idle) return;
    _deadline = kept.endsAt;
    final bool running = kept.endsAt != null;
    state = FocusState(
      lengths: state.lengths,
      phase: running ? FocusPhase.running : FocusPhase.paused,
      type: kept.session.type,
      session: kept.session,
      taskId: kept.taskId,
      remaining: running ? _remainingNow() : kept.left,
    );
    if (!running) return;
    _startTicker();
    _announceEnd(); // a phone that was switched off has forgotten
  }

  String get _over => state.type == 'pomodoro' ? 'Focus session finished' : 'Break is over';
  String get _next => state.type == 'pomodoro' ? 'Time for a break.' : 'Ready for the next session?';

  /// Have the phone say it when the time is up.
  void _announceEnd() {
    final DateTime? end = _deadline;
    if (end == null || !end.isAfter(_now())) return;
    unawaited(NotificationService.instance.ringAt(end, title: _over, body: _next));
  }

  /// Ask Android for leave to say so on the second, also for the one under way.
  Future<void> askToRingOnTime() async {
    final bool allowed = await NotificationService.instance.askToRingOnTime();
    if (!mounted) return;
    _ref.invalidate(ringsOnTimeProvider);
    if (allowed) _announceEnd();
  }

  /// Write down how it stands now.
  Future<void> _keep() {
    final FocusSession? session = state.session;
    return _queue.keepFocus(session == null
        ? null
        : KeptFocus(
            session: session,
            taskId: state.taskId,
            endsAt: _deadline,
            left: state.remaining,
          ));
  }

  void setType(String type) {
    if (state.phase != FocusPhase.idle) return; // stop first; no silent orphans
    state = state.copyWith(
      type: type,
      remaining: Duration(seconds: state.lengths.seconds(type)),
      clearError: true,
    );
  }

  void setTask(String? taskId) {
    state = taskId == null
        ? state.copyWith(clearTaskId: true)
        : state.copyWith(taskId: taskId);
  }

  Future<void> start() async {
    if (state.phase != FocusPhase.idle || state.busy) return;

    // THE TIMER STARTS FIRST, before anything touches the network.
    //
    // It used to await the server, so with no signal the pomodoro simply did not
    // begin. The timer is local and deadline-anchored anyway; making it wait on
    // a round trip only meant a user on a plane could not focus at all.
    final DateTime startedAt = _now();
    final String localId = newLocalId();
    // A task that was deleted since it was chosen would be refused, and the time
    // with it.
    final String? chosen = state.type != 'pomodoro'
        ? null
        : _ref.read(queueIdMapProvider)[state.taskId] ?? state.taskId;
    final String? taskId =
        _ref.read(allTasksProvider).any((t) => t.id == chosen) ? chosen : null;

    _deadline = startedAt.add(Duration(seconds: state.plannedSeconds));
    state = state.copyWith(
      phase: FocusPhase.running,
      session: FocusSession(
        id: localId,
        type: state.type,
        duration: state.plannedSeconds,
        status: 'running',
        startTime: startedAt,
        taskId: taskId,
      ),
      busy: false,
      clearError: true,
      remaining: Duration(seconds: state.plannedSeconds),
    );
    _startTicker();
    _announceEnd();

    final Map<String, dynamic> body = <String, dynamic>{
      if (taskId != null) 'taskId': taskId,
      'type': state.type,
      'duration': state.plannedSeconds,
      // FROZEN AT ENQUEUE, and the reason this can be queued at all. The server
      // used to stamp its own clock, so a flight's pomodoros all landed at the
      // instant the wifi reconnected — hours of focus time on the wrong DAY in
      // every chart. It clamps this to `<= now` and to 30 days back.
      'startTime': startedAt.toUtc().toIso8601String(),
    };

    final Future<void> sent = _queue.submit(QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.createSession,
      target: '',
      assigns: localId,
      // A session can be attributed to a task created in the same offline
      // stretch, so its taskId may itself be a local id.
      deps: <String>[
        if (taskId != null && isLocalId(taskId)) taskId,
      ],
      body: body,
      // Mandatory: POST /sessions is idempotency-wrapped, and creating a row
      // is the one inherently non-idempotent act.
      key: newIdempotencyKey(),
      summary: summaryFor(OpKind.createSession, null, ''),
      createdAtMs: startedAt.millisecondsSinceEpoch,
    ));
    // After it: on disk without it, the session would have an end and no beginning.
    unawaited(_keep());
    try {
      await sent;
    } catch (e) {
      // The timer keeps running. The user's time is real whether or not we
      // managed to record it, and stopping the clock would be the worse lie.
      if (mounted) state = state.copyWith(error: e.toString());
    }
  }

  void pause() {
    if (state.phase != FocusPhase.running) return;
    if (_remainingNow() == Duration.zero) {
      unawaited(_complete()); // over, and the next tick would have said so
      return;
    }
    _ticker?.cancel();
    _ticker = null;
    // Freeze the remaining time; the deadline is rebuilt from it on resume.
    state = state.copyWith(phase: FocusPhase.paused, remaining: _remainingNow());
    _deadline = null;
    unawaited(NotificationService.instance.dontRing());
    unawaited(_keep());
  }

  void resume() {
    if (state.phase != FocusPhase.paused) return;
    _deadline = _now().add(state.remaining);
    state = state.copyWith(phase: FocusPhase.running);
    _startTicker();
    _announceEnd();
    unawaited(_keep());
  }

  /// Stop early. The session is cancelled server-side so it never lingers as a
  /// zombie `running` row (the web timer used to leak exactly those).
  Future<void> cancel() async {
    final id = state.session?.id;
    _stopTicker();
    unawaited(NotificationService.instance.dontRing());
    state = state.copyWith(
      phase: FocusPhase.idle,
      clearSession: true,
      remaining: Duration(seconds: state.lengths.seconds(state.type)),
    );
    if (id == null) return;
    // Before the op: with both on disk, a session that was stopped would come back.
    unawaited(_keep());
    final Future<void> sent = _queue.submit(QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.cancelSession,
      target: id,
      deps: <String>[if (isLocalId(id)) id],
      // No key: /sessions/:id/cancel does not opt into idempotency. Replaying
      // it hits the "Session is not running" 409, which carries no Retry-After
      // and is therefore terminal — not six wasted attempts.
      summary: summaryFor(OpKind.cancelSession, null, ''),
      createdAtMs: _now().millisecondsSinceEpoch,
    ));
    try {
      await sent;
    } catch (_) {
      // The local timer is already stopped; a stale row is not worth blocking on.
    }
  }

  Future<void> _complete() async {
    final id = state.session?.id;
    _stopTicker();
    unawaited(NotificationService.instance.ringNow(title: _over, body: _next));
    state = state.copyWith(
      phase: FocusPhase.idle,
      clearSession: true,
      remaining: Duration(seconds: state.lengths.seconds(state.type)),
    );
    if (id == null) return;
    final sent = _queue.submit(QueuedOp(
      id: newOpId(),
      seq: 0,
      kind: OpKind.completeSession,
      target: id,
      deps: <String>[if (isLocalId(id)) id],
      summary: summaryFor(OpKind.completeSession, null, ''),
      createdAtMs: _now().millisecondsSinceEpoch,
    ));
    unawaited(_keep());
    try {
      final outcome = await sent;
      // A finished pomodoro changes a task's actualMin and the dashboard's focus
      // total, and neither derives from local state. Only worth re-reading if it
      // actually reached the server; a queued one is reconciled on drain.
      if (outcome.outcome == SubmitOutcome.sent) {
        if (state.type == 'pomodoro') {
          await _ref.read(tasksControllerProvider.notifier).refresh();
        }
        await _ref.read(dashboardControllerProvider.notifier).refresh();
      }
    } catch (e) {
      if (mounted) state = state.copyWith(error: e.toString());
    }
  }

  Duration _remainingNow() {
    final d = _deadline;
    if (d == null) return state.remaining;
    final left = d.difference(_now());
    return left.isNegative ? Duration.zero : left;
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final left = _remainingNow();
      if (left <= Duration.zero) {
        unawaited(_complete());
        return;
      }
      state = state.copyWith(remaining: left);
    });
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
    _deadline = null;
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}

final focusControllerProvider =
    StateNotifierProvider<FocusController, FocusState>((ref) => FocusController(ref));

/// Whether the end of a session is announced on time. See [NotificationService].
final ringsOnTimeProvider =
    FutureProvider.autoDispose<bool>((ref) => NotificationService.instance.ringsOnTime());

/// Recent sessions, for the "today" summary on the focus screen.
final recentSessionsProvider = FutureProvider.autoDispose<List<FocusSession>>((ref) {
  return ref.watch(sessionRepositoryProvider).list(days: 7);
});
