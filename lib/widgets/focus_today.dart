import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/date_format.dart';
import '../core/l10n.dart';
import '../core/theme.dart';
import '../providers/dashboard_provider.dart';
import '../providers/session_provider.dart';
import '../providers/today_provider.dart';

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
                ? tr('{time} of focus today', {'time': Dates.minutes(done)})
                : left > 0
                    ? tr('{done} of {goal} focus today, {left} to go', {
                        'done': Dates.minutes(done),
                        'goal': Dates.minutes(goal),
                        'left': Dates.minutes(left),
                      })
                    : tr('{time} of focus today. That is your goal.', {'time': Dates.minutes(done)}),
          ),
          if (goal != null) ...[
            const SizedBox(height: 6),
            ExcludeSemantics(
              child: LinearProgressIndicator(
                value: (done / goal).clamp(0.0, 1.0),
                minHeight: 6,
                color: left > 0 ? null : AppColors.of(context).success,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
