import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n.dart';
import '../../providers/session_provider.dart';
import '../shell/shell_page.dart';

/// The way to the focus timer. A session goes on while the timer is not on the screen,
/// so this says how long, as the bar at the bottom does on the web.
class FocusButton extends ConsumerWidget {
  const FocusButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (FocusPhase phase, String left) =
        ref.watch(focusControllerProvider.select((FocusState s) => (s.phase, s.left)));
    final Color color = Theme.of(context).colorScheme.primary;
    return IconButton(
      tooltip: tr('Focus timer'),
      onPressed: () => ShellPage.open(context, MorePage.focus),
      // As wide as without the time. The title beside it needs the room, and nothing
      // moves when a session starts.
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 48, height: 48),
      icon: phase == FocusPhase.idle
          ? const Icon(Icons.timer_outlined)
          : FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(phase == FocusPhase.paused ? Icons.pause : Icons.timer_outlined,
                      size: 20, color: color),
                  Text(
                    left,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                      color: color,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}
