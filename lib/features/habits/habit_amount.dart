import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/amounts.dart';
import '../../core/l10n.dart';
import '../../core/number_input.dart';
import '../../models/habit.dart';
import '../../providers/habits_provider.dart';
import '../../providers/today_provider.dart';
import 'habits_screen.dart';

typedef _Typed = ({num delta, num? total});

/// "1,250 / 2,000 ml", which asks for an amount when it is touched. The buttons beside it
/// count one at a time.
class HabitAmount extends ConsumerWidget {
  const HabitAmount(this.says,
      {super.key, required this.habit, required this.amount, required this.day, this.style});
  final String says;
  final Habit habit;

  /// What [day] has come to so far.
  final double amount;
  final DateTime day;
  final TextStyle? style;

  Future<void> _ask(BuildContext context, WidgetRef ref) async {
    // All of it now: the keyboard leaves the list behind the sheet so little room that
    // this row can be gone by the time the amount is there.
    final HabitsController habits = ref.read(habitsControllerProvider.notifier);
    final BuildContext page = Navigator.of(context).context;
    final DateTime? otherDay = day == ref.read(todayProvider) ? null : day;
    final _Typed? typed = await showModalBottomSheet<_Typed>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _AmountSheet(habit: habit, soFar: amount, day: otherDay),
    );
    if (typed == null || !page.mounted) return;
    await saveCheckIn(page,
        () => habits.checkIn(habit.id, delta: typed.delta, total: typed.total, day: day));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => Tooltip(
        message: tr('Enter an amount'),
        child: TextButton(
          onPressed: () => _ask(context, ref),
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: const Size(48, 48),
            foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          child: Text(says,
              style: (style ?? const TextStyle(fontSize: 12)).copyWith(
                fontWeight: FontWeight.normal,
                decoration: TextDecoration.underline,
                decorationStyle: TextDecorationStyle.dotted,
              )),
        ),
      );
}

class _AmountSheet extends StatefulWidget {
  const _AmountSheet({required this.habit, required this.soFar, this.day});
  final Habit habit;
  final double soFar;

  /// Null is today.
  final DateTime? day;

  @override
  State<_AmountSheet> createState() => _AmountSheetState();
}

class _AmountSheetState extends State<_AmountSheet> {
  final TextEditingController _typed = TextEditingController();

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  String _said(num value, {bool exact = false}) =>
      '${tr.number(value, exact: exact)} ${widget.habit.unit ?? ''}'.trim();

  @override
  Widget build(BuildContext context) {
    final Habit habit = widget.habit;
    final double soFar = widget.soFar;
    final TextTheme text = Theme.of(context).textTheme;
    final double n = readNumber(_typed.text) ?? -1;
    final bool canBe = n >= 0 && n <= mostCounted;
    // What is on a button is what one agrees to, so it is written in full.
    final VoidCallback? add =
        canBe && n > 0 ? () => Navigator.of(context).pop<_Typed>((delta: n, total: null)) : null;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('${habit.icon} ${habit.name}', style: text.titleMedium),
          const SizedBox(height: 4),
          if (widget.day case final DateTime day) Text(tr.longDay(day)),
          Text(tr('{amount} of {target} so far',
              {'amount': tr.number(soFar), 'target': _said(habit.targetAmount ?? 1)})),
          const SizedBox(height: 12),
          TextField(
            controller: _typed,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: '${tr('Amount')}${habit.unit == null ? '' : ' (${habit.unit})'}',
              errorText: twoWays(_typed.text),
              errorMaxLines: 3,
            ),
            onChanged: (_) => setState(() {}),
            // While there are two ways to go, it only lets the keyboard go.
            onSubmitted: (_) => soFar > 0 ? null : add?.call(),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: add,
            child: Text(
                add == null
                    ? tr('Add')
                    : tr('Add, makes {amount}', {'amount': _said(afterStep(soFar, n), exact: true)}),
                textAlign: TextAlign.center),
          ),
          if (soFar > 0) ...[
            const SizedBox(height: 8),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 50),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: canBe
                  ? () => Navigator.of(context).pop<_Typed>((delta: n - soFar, total: n))
                  : null,
              child: Text(
                  canBe
                      ? tr('Make it {amount}', {'amount': _said(n, exact: true)})
                      : tr('Make it this much'),
                  textAlign: TextAlign.center),
            ),
          ],
        ],
      ),
    );
  }
}
