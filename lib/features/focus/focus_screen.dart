import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n.dart';
import '../../core/theme.dart';
import '../../providers/auth_provider.dart';
import '../../providers/dashboard_provider.dart';
import '../../providers/session_provider.dart';
import '../../providers/today_provider.dart';
import '../../widgets/focus_today.dart';
import '../../providers/filter_provider.dart';
import 'spiral.dart';

/// Pomodoro timer.
///
/// The whole /sessions API was already built and tested but had no mobile UI, so
/// a phone-only user saw a permanent "Focus (7d) = 0m" and every task's tracked
/// time stayed at zero — both are derived solely from FocusSession rows.
class FocusScreen extends ConsumerStatefulWidget {
  const FocusScreen({super.key});

  @override
  ConsumerState<FocusScreen> createState() => _FocusScreenState();
}

class _FocusScreenState extends ConsumerState<FocusScreen> {
  @override
  void initState() {
    super.initState();
    // Both may have changed elsewhere: today's focus, and how long sessions are.
    Future<void>.microtask(() {
      if (!mounted) return;
      ref.read(dashboardControllerProvider.notifier).refresh();
      ref.read(authControllerProvider.notifier).refreshUser();
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final s = ref.watch(focusControllerProvider);
    final ctrl = ref.read(focusControllerProvider.notifier);
    // The overlay, not the raw controller: a task created while offline must be
    // selectable as the thing you are focusing on.
    final tasks = ref.watch(allTasksProvider);
    final openTasks = tasks
        .where((t) => t.status != 'completed' && t.status != 'wont-do' && t.parentTaskId == null)
        .toList();

    final idle = s.phase == FocusPhase.idle;

    return Scaffold(
      appBar: AppBar(title: Text(tr('Focus timer'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          SegmentedButton<String>(
            segments: [
              for (final e in kFocusLabels.entries)
                ButtonSegment(value: e.key, label: Text(tr(e.value))),
            ],
            selected: {s.type},
            // Changing type mid-session would orphan the running row, so it is
            // only offered while idle rather than silently abandoning it.
            onSelectionChanged: idle ? (sel) => ctrl.setType(sel.first) : null,
          ),
          const SizedBox(height: 28),

          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: AspectRatio(
                aspectRatio: 1,
                // Or everything else that moves on the screen paints it again.
                child: RepaintBoundary(
                  child: CustomPaint(
                    key: const ValueKey<String>('spiral'),
                    painter: SpiralPainter(
                      part: s.progress,
                      line: scheme.outlineVariant,
                      // As on the web: a break has the colour of what is done.
                      done: s.type == 'pomodoro'
                          ? scheme.primary
                          : AppColors.of(context).success,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              s.left,
              style: const TextStyle(
                fontSize: 46,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
          Text(tr(kFocusLabels[s.type] ?? s.type),
              textAlign: TextAlign.center, style: TextStyle(color: scheme.outline)),
          const SizedBox(height: 28),

          if (s.type == 'pomodoro')
            DropdownButtonFormField<String?>(
              initialValue: openTasks.any((t) => t.id == s.taskId) ? s.taskId : null,
              isExpanded: true, // or a long title pushes the arrow off the screen
              decoration: InputDecoration(labelText: tr('Working on (optional)')),
              items: [
                DropdownMenuItem(value: null, child: Text(tr('Nothing in particular'))),
                ...openTasks.map(
                  (t) => DropdownMenuItem(
                    value: t.id,
                    child: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
              ],
              onChanged: idle ? ctrl.setTask : null,
            ),
          const SizedBox(height: 20),

          Row(
            children: [
              if (idle)
                Expanded(
                  child: FilledButton.icon(
                    onPressed: s.busy ? null : ctrl.start,
                    icon: const Icon(Icons.play_arrow),
                    label: Text(tr(s.busy ? 'Starting…' : 'Start')),
                  ),
                )
              else ...[
                Expanded(
                  child: FilledButton.tonalIcon(
                    style: AppTheme.tonal(context),
                    onPressed: s.phase == FocusPhase.running ? ctrl.pause : ctrl.resume,
                    icon: Icon(s.phase == FocusPhase.running ? Icons.pause : Icons.play_arrow),
                    label: Text(tr(s.phase == FocusPhase.running ? 'Pause' : 'Resume')),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: ctrl.cancel,
                    icon: const Icon(Icons.stop),
                    label: Text(tr('Stop')),
                  ),
                ),
              ],
            ],
          ),

          if (ref.watch(ringsOnTimeProvider).valueOrNull == false) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: Text(
                    tr('With the screen off, Android can be minutes late to tell you that time is up.'),
                    style: TextStyle(color: scheme.outline),
                  ),
                ),
                TextButton(
                  onPressed: ctrl.askToRingOnTime,
                  child: Text(tr('Allow alarms')),
                ),
              ],
            ),
          ],

          if (s.error != null) ...[
            const SizedBox(height: 16),
            Text(tr.said(s.error!), style: TextStyle(color: scheme.error)),
          ],

          const SizedBox(height: 28),
          const FocusToday(),
          Text(tr('Last 7 days'), style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          ref.watch(recentSessionsProvider).when(
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (e, _) => Text(tr('Could not load recent sessions.'),
                    style: TextStyle(color: scheme.outline)),
                data: (sessions) {
                  // With today, as Overview counts them. What came is of 7 x 24 hours.
                  final DateTime today = ref.watch(todayProvider);
                  final DateTime from = DateTime(today.year, today.month, today.day - 6);
                  final done = sessions
                      .where((x) =>
                          x.status == 'completed' &&
                          x.type == 'pomodoro' &&
                          !x.startTime.isBefore(from))
                      .toList();
                  if (done.isEmpty) {
                    return Text(tr('No completed pomodoros yet.'),
                        style: TextStyle(color: scheme.outline));
                  }
                  final minutes = done.fold<int>(
                    0,
                    (a, x) => a + (x.elapsed?.inMinutes ?? 0),
                  );
                  return Text(
                    tr.count(done.length, '1 pomodoro · {min} min', '{n} pomodoros · {min} min',
                        {'min': minutes}),
                    style: TextStyle(color: scheme.outline),
                  );
                },
              ),
        ],
      ),
    );
  }
}
