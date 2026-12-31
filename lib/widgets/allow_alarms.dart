import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/l10n.dart';
import '../providers/session_provider.dart';

/// Says that Android can be late, and offers to [ask] for leave to ring on the second.
/// Not there for who gave it.
class AllowAlarms extends ConsumerWidget {
  const AllowAlarms(this.why, {super.key, required this.ask});

  final String why;
  final VoidCallback ask;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(ringsOnTimeProvider).valueOrNull != false) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(why, style: TextStyle(color: Theme.of(context).colorScheme.outline)),
          ),
          TextButton(onPressed: ask, child: Text(tr('Allow alarms'))),
        ],
      ),
    );
  }
}
