import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/date_format.dart';
import '../providers/dashboard_provider.dart';
import '../providers/session_provider.dart';
import '../providers/today_provider.dart';

String _time(int minutes) {
  final int h = minutes ~/ 60;
  final int m = minutes % 60;
  if (h > 0 && m > 0) return '${h}h ${m}m';
  return h > 0 ? '${h}h' : '${m}m';
}

/// How far today is, and when it is enough. Nothing when there is nothing to say,
/// also when today's focus is not known.
class FocusToday extends ConsumerWidget {
  const FocusToday({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final int? done = ref
        .watch(dashboardControllerProvider)
        .valueOrNull
        ?.focusToday(Dates.ymd(ref.watch(todayProvider)));
    final int? goal = ref.watch(focusSettingsProvider).goalMin;
    if (done == null || goal == null && done == 0) return const SizedBox.shrink();

    final int left = (goal ?? 0) - done;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            goal == null
                ? '${_time(done)} of focus today'
                : left > 0
                    ? '${_time(done)} of ${_time(goal)} focus today, ${_time(left)} to go'
                    : '${_time(done)} of focus today. That is your goal.',
          ),
          if (goal != null) ...[
            const SizedBox(height: 6),
            ExcludeSemantics(
              child: LinearProgressIndicator(
                value: (done / goal).clamp(0.0, 1.0),
                minHeight: 6,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
