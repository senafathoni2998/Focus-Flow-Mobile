import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_exception.dart';
import '../../core/number_input.dart';
import '../../models/user.dart';
import '../../providers/auth_provider.dart';
import '../../providers/session_provider.dart';
import '../../core/l10n.dart';

List<String> _texts(FocusSettings s) =>
    <String>[for (final int m in s.dayMinutes) numberToEdit((m * 100 / 60).round() / 100)];

/// How much time there is for tasks on each day of the week, which the week view
/// goes by. In hours here, in minutes on the server.
class DayHoursSection extends ConsumerStatefulWidget {
  const DayHoursSection({super.key});

  @override
  ConsumerState<DayHoursSection> createState() => _DayHoursSectionState();
}

class _DayHoursSectionState extends ConsumerState<DayHoursSection>
    with AutomaticKeepAliveClientMixin {
  late List<String> _filled = _texts(ref.read(focusSettingsProvider));
  late final List<TextEditingController> _typed = <TextEditingController>[
    for (final String text in _filled) TextEditingController(text: text),
  ];
  bool _saving = false;
  String _said = '';

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    for (final TextEditingController c in _typed) {
      c.dispose();
    }
    super.dispose();
  }

  /// In minutes, or null when no day has that many hours.
  int? _read(int day) {
    final double? hours = readNumber(_typed[day].text);
    return hours != null && hours >= 0 && hours <= 24 ? (hours * 60).round() : null;
  }

  Future<void> _save() async {
    final List<int?> minutes = <int?>[for (int d = 0; d < 7; d++) _read(d)];
    if (minutes.contains(null)) return;
    setState(() {
      _saving = true;
      _said = '';
    });
    String said = tr('Saved');
    try {
      await ref
          .read(authControllerProvider.notifier)
          .saveProfile(<String, dynamic>{'dayMinutes': minutes.cast<int>()});
    } on ApiException catch (e) {
      said = !e.hadResponse
          ? tr('No connection, so nothing was saved. Try again when you are online.')
          : e.statusCode == 405 || e.statusCode == 404
              ? tr('The server has to be updated before this can be saved.')
              : tr.said(e.message);
    } catch (e) {
      said = tr.said('$e');
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _said = said;
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // What the account says, except where something else has been typed.
    ref.listen(focusSettingsProvider, (_, FocusSettings next) {
      final List<String> texts = _texts(next);
      setState(() {
        for (int d = 0; d < 7; d++) {
          if (_typed[d].text == _filled[d]) _typed[d].text = texts[d];
        }
        _filled = texts;
      });
    });
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr('How long you can work on tasks, not how long the day is.')),
          const SizedBox(height: 12),
          for (int d = 0; d < 7; d++)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: TextField(
                controller: _typed[d],
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) => setState(() => _said = ''),
                decoration: InputDecoration(
                  labelText: tr('{day} (hours)', {'day': tr.weekdayName(d)}),
                  errorText: _read(d) == null ? tr('0 to 24 hours') : null,
                ),
              ),
            ),
          if (_said.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Semantics(liveRegion: true, child: Text(_said)),
            ),
          FilledButton(onPressed: _saving ? null : _save, child: Text(tr('Save hours'))),
        ],
      ),
    );
  }
}
