import 'package:flutter/material.dart';

import '../../core/constants.dart';
import '../../core/date_format.dart';
import '../../core/recurrence.dart';
import '../../core/l10n.dart';

/// How a task repeats: every so often, on which days, and until when. The choices
/// are those of the web's `RepeatFields.tsx`.
class RepeatFields extends StatefulWidget {
  const RepeatFields({
    super.key,
    required this.value,
    required this.day,
    required this.onChanged,
    required this.onWrong,
  });

  final Repeat? value;

  /// The day that the task is on, or today when it has none.
  final DateTime day;
  final ValueChanged<Repeat?> onChanged;

  /// Whether one of the numbers cannot be what it says.
  final ValueChanged<bool> onWrong;

  @override
  State<RepeatFields> createState() => _RepeatFieldsState();
}

class _RepeatFieldsState extends State<RepeatFields> with AutomaticKeepAliveClientMixin {
  final Set<String> _wrong = <String>{};

  /// While a number is wrong. Built anew after being scrolled away, the fields would
  /// show the old, right one, and Save would go on being refused for nothing seen.
  @override
  bool get wantKeepAlive => _wrong.isNotEmpty;

  void _count(String name, bool wrong) {
    wrong ? _wrong.add(name) : _wrong.remove(name);
    updateKeepAlive();
    widget.onWrong(_wrong.isNotEmpty);
  }

  void _change({
    int? interval,
    List<int>? byWeekday,
    String? anchorMode,
    (String?, int?)? end,
  }) {
    final Repeat v = widget.value!;
    widget.onChanged(Repeat(
      v.freq,
      interval: interval ?? v.interval,
      byWeekday: byWeekday ?? v.byWeekday,
      anchorMode: anchorMode ?? v.anchorMode,
      until: end == null ? v.until : end.$1,
      times: end == null ? v.times : end.$2,
    ));
  }

  void _often(String? freq) {
    _wrong.clear();
    widget.onWrong(false);
    if (freq == null) return widget.onChanged(null);
    final Repeat? v = widget.value;
    widget.onChanged(v == null
        ? Repeat(freq)
        : Repeat(freq,
            interval: v.interval, anchorMode: v.anchorMode, until: v.until, times: v.times));
  }

  void _toggle(int d) {
    final int own = widget.day.weekday % 7;
    final List<int> days =
        widget.value!.byWeekday.isEmpty ? <int>[own] : <int>[...widget.value!.byWeekday];
    days.contains(d) ? days.remove(d) : days.add(d);
    if (days.isEmpty) return; // it has to be on one
    days.sort();
    _change(
      anchorMode: 'due',
      byWeekday: days.length == 1 && days.single == own ? <int>[] : days,
    );
  }

  void _ends(String? how) {
    final Repeat v = widget.value!;
    final int months = v.freq == 'daily' || v.freq == 'weekly' ? 1 : 12;
    // The same day so many months on, or the last of that month.
    final DateTime d = widget.day;
    final DateTime end = DateTime(d.year, d.month + months + 1, 0);
    _wrong.remove('times');
    widget.onWrong(_wrong.isNotEmpty);
    _change(end: (
      how == 'until'
          ? Dates.ymd(d.day < end.day ? DateTime(end.year, end.month, d.day) : end)
          : null,
      how == 'times' ? 10 : null,
    ));
  }

  Future<void> _pickLastDay() async {
    final DateTime set = Dates.parse(widget.value!.until)!;
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: set.isBefore(widget.day) ? widget.day : set,
      firstDate: widget.day,
      lastDate: DateTime(widget.day.year + 10),
    );
    if (picked != null && mounted) _change(end: (Dates.ymd(picked), null));
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final Repeat? v = widget.value;
    final String every = switch (v?.freq) {
      'daily' => tr('Every how many days'),
      'weekly' => tr('Every how many weeks'),
      'monthly' => tr('Every how many months'),
      _ => tr('Every how many years'),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String?>(
          initialValue: v?.freq,
          isExpanded: true,
          decoration: const InputDecoration(),
          items: [
            DropdownMenuItem(value: null, child: Text(tr('Does not repeat'))),
            for (final String f in kRecurrenceFreqs)
              DropdownMenuItem(value: f, child: Text(tr(kRecurrenceLabels[f]!))),
          ],
          onChanged: _often,
        ),
        if (v != null) ...[
          const SizedBox(height: 12),
          _Count(
            key: ValueKey<String>('every ${v.freq}'),
            label: every,
            value: v.interval,
            most: 99,
            onChanged: (int n) => _change(interval: n),
            onWrong: (bool w) => _count('interval', w),
          ),
          if (v.freq == 'weekly') ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: [
                for (int d = 0; d < 7; d++)
                  FilterChip(
                    tooltip: tr.weekdayName(d),
                    showCheckmark: false,
                    label: Text(tr.weekdayChip(d)),
                    selected: v.byWeekday.isEmpty
                        ? d == widget.day.weekday % 7
                        : v.byWeekday.contains(d),
                    onSelected: (_) => _toggle(d),
                  ),
              ],
            ),
          ],
          if (v.byWeekday.isEmpty)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(tr('Count from the day it is finished')),
              value: v.anchorMode == 'completion',
              onChanged: (bool? on) => _change(anchorMode: on == true ? 'completion' : 'due'),
            ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            key: ValueKey<String>('ends ${v.until != null}${v.times != null}'),
            initialValue: v.until != null ? 'until' : v.times != null ? 'times' : 'never',
            isExpanded: true,
            decoration: const InputDecoration(),
            items: [
              DropdownMenuItem(value: 'never', child: Text(tr('Never ends'))),
              DropdownMenuItem(value: 'until', child: Text(tr('Ends on'))),
              DropdownMenuItem(value: 'times', child: Text(tr('Ends after'))),
            ],
            onChanged: _ends,
          ),
          if (v.until != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _pickLastDay,
              icon: const Icon(Icons.event),
              label: Text(Dates.dayLabel(Dates.parse(v.until)!)),
            ),
          ],
          if (v.times != null) ...[
            const SizedBox(height: 12),
            _Count(
              key: const ValueKey<String>('times'),
              label: tr('More times'),
              value: v.times!,
              most: 999,
              onChanged: (int n) => _change(end: (null, n)),
              onWrong: (bool w) => _count('times', w),
            ),
          ],
        ],
      ],
    );
  }
}

/// A number from 1 to [most]. What cannot be is said, and not taken.
class _Count extends StatefulWidget {
  const _Count({
    super.key,
    required this.label,
    required this.value,
    required this.most,
    required this.onChanged,
    required this.onWrong,
  });
  final String label;
  final int value;
  final int most;
  final ValueChanged<int> onChanged;
  final ValueChanged<bool> onWrong;

  @override
  State<_Count> createState() => _CountState();
}

class _CountState extends State<_Count> {
  late final TextEditingController _typed = TextEditingController(text: '${widget.value}');
  bool _wrong = false;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _typed,
      keyboardType: TextInputType.number,
      decoration: InputDecoration(
          labelText: widget.label,
          errorText: _wrong ? tr('1 to {max}', {'max': widget.most}) : null),
      onChanged: (String text) {
        final int? n = int.tryParse(text.trim());
        final bool fits = n != null && n >= 1 && n <= widget.most;
        setState(() => _wrong = !fits);
        widget.onWrong(!fits);
        if (fits) widget.onChanged(n);
      },
    );
  }
}
