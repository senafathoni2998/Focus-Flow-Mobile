import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_exception.dart';
import '../../models/user.dart';
import '../../providers/auth_provider.dart';
import '../../providers/session_provider.dart';
import '../../core/l10n.dart';

/// The name of each in `PATCH /auth/me`, its label, and the most that it can be.
/// The least is one minute. As on the web.
const List<(String, String, int)> _fields = <(String, String, int)>[
  ('focusMin', 'Focus (minutes)', 240),
  ('shortBreakMin', 'Short break (minutes)', 120),
  ('longBreakMin', 'Long break (minutes)', 120),
  (_goal, 'Focus in a day (minutes)', 24 * 60),
];
const String _goal = 'focusGoalMin';

Map<String, String> _texts(FocusSettings s) => <String, String>{
      'focusMin': '${s.focusMin}',
      'shortBreakMin': '${s.shortBreakMin}',
      'longBreakMin': '${s.longBreakMin}',
      _goal: '${s.goalMin ?? ''}',
    };

/// How long sessions are, and how much is enough for a day.
class FocusSettingsSection extends ConsumerStatefulWidget {
  const FocusSettingsSection({super.key});

  @override
  ConsumerState<FocusSettingsSection> createState() => _FocusSettingsSectionState();
}

class _FocusSettingsSectionState extends ConsumerState<FocusSettingsSection>
    with AutomaticKeepAliveClientMixin {
  /// What each field was last filled with from the account.
  late Map<String, String> _filled = _texts(ref.read(focusSettingsProvider));
  late final Map<String, TextEditingController> _typed = <String, TextEditingController>{
    for (final (String key, _, _) in _fields) key: TextEditingController(text: _filled[key]),
  };
  bool _saving = false;
  String _said = '';

  /// Or what was typed is gone once it has been scrolled away.
  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    for (final TextEditingController c in _typed.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Take over what the account says, except where something else has been typed.
  void _follow(FocusSettings settings) {
    final Map<String, String> next = _texts(settings);
    for (final MapEntry<String, TextEditingController> field in _typed.entries) {
      if (field.value.text == _filled[field.key]) field.value.text = next[field.key]!;
    }
    _filled = next;
  }

  String? _wrong(String key, int most) {
    final String text = _typed[key]!.text.trim();
    if (text.isEmpty && key == _goal) return null;
    final int? n = int.tryParse(text);
    return n != null && n >= 1 && n <= most ? null : tr('1 to {max} minutes', {'max': most});
  }

  Future<void> _save() async {
    if (_fields.any(((String, String, int) f) => _wrong(f.$1, f.$3) != null)) return;
    setState(() {
      _saving = true;
      _said = '';
    });
    String said = tr('Saved');
    try {
      await ref.read(authControllerProvider.notifier).saveProfile(<String, dynamic>{
        for (final (String key, _, _) in _fields) key: int.tryParse(_typed[key]!.text.trim()),
      });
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
    ref.listen(focusSettingsProvider, (_, FocusSettings next) => setState(() => _follow(next)));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (String key, String label, int most) in _fields)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: TextField(
                controller: _typed[key],
                keyboardType: TextInputType.number,
                onChanged: (_) => setState(() => _said = ''),
                decoration: InputDecoration(
                  labelText: tr(label),
                  errorText: _wrong(key, most),
                  helperText: key == _goal ? tr('Empty for no goal') : null,
                ),
              ),
            ),
          if (_said.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Semantics(liveRegion: true, child: Text(_said)),
            ),
          FilledButton(onPressed: _saving ? null : _save, child: Text(tr('Save'))),
        ],
      ),
    );
  }
}
