import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_exception.dart';
import '../../providers/auth_provider.dart';
import '../../core/l10n.dart';

/// The shortest password that the server takes.
const int _shortest = 6;

/// [unsure] is what to say when the request went out and no answer came back.
String _why(Object e, String? unsure) => switch (e) {
      ApiException(hadResponse: false, neverConnected: false) when unsure != null => unsure,
      ApiException(hadResponse: false) => tr('No connection, so nothing was changed.'),
      ApiException(statusCode: 401) => tr('Wrong password.'),
      ApiException(statusCode: 429) => tr('Too many tries. Wait a while and try again.'),
      ApiException(statusCode: 404 || 405) =>
        tr('The server has to be updated before this can be done.'),
      _ => tr.said('$e'),
    };

/// The name of the account, its password, and signing out the other devices.
class AccountSection extends ConsumerStatefulWidget {
  const AccountSection({super.key});

  @override
  ConsumerState<AccountSection> createState() => _AccountSectionState();
}

class _AccountSectionState extends ConsumerState<AccountSection>
    with AutomaticKeepAliveClientMixin {
  late final TextEditingController _name =
      TextEditingController(text: ref.read(authControllerProvider).user?.name ?? '');
  final TextEditingController _current = TextEditingController();
  final TextEditingController _next = TextEditingController();
  bool _busy = false;
  String _nameSaid = '';
  String _said = '';

  /// Or what was typed is gone once it has been scrolled away.
  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _name.dispose();
    _current.dispose();
    _next.dispose();
    super.dispose();
  }

  /// Run [work] and say what came of it: [done], or why not.
  Future<void> _run(Future<void> Function() work, String done, ValueChanged<String> say,
      {String? unsure}) async {
    setState(() {
      _busy = true;
      say('');
    });
    String said = done;
    try {
      await work();
    } catch (e) {
      said = _why(e, unsure);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      say(said);
    });
  }

  Future<void> _saveName() => _run(
        () => ref
            .read(authControllerProvider.notifier)
            .saveProfile(<String, dynamic>{'name': _name.text.trim()}),
        tr('Saved'),
        (String s) => _nameSaid = s,
      );

  Future<void> _password({required bool change}) async {
    final String? wrong = _current.text.isEmpty
        ? tr('Enter your current password.')
        : change && _next.text.length < _shortest
            ? tr('A new password has at least {n} characters.', {'n': _shortest})
            : null;
    if (wrong != null) return setState(() => _said = wrong);
    await _run(
      () async {
        await ref
            .read(authControllerProvider.notifier)
            .changePassword(_current.text, change ? _next.text : null);
        _current.clear();
        _next.clear();
      },
      tr(change
          ? 'Password changed. Your other devices are signed out.'
          : 'Your other devices are signed out.'),
      (String s) => _said = s,
      unsure: tr(change
          ? 'No answer from the server, so your password may or may not have been changed. If the old one no longer works, sign in again with the new one.'
          : 'No answer from the server, so your other devices may or may not have been signed out. If you are signed out here too, sign in again with your password.'),
    );
  }

  Widget _message(String text) => text.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Semantics(liveRegion: true, child: Text(text)),
        );

  Widget _secret(TextEditingController controller, String label) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: controller,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(labelText: label),
          onChanged: (_) => setState(() => _said = ''),
        ),
      );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _name,
            maxLength: 100,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(labelText: tr('Name')),
            onChanged: (_) => setState(() => _nameSaid = ''),
          ),
          _message(_nameSaid),
          OutlinedButton(onPressed: _busy ? null : _saveName, child: Text(tr('Save name'))),
          const SizedBox(height: 16),
          _secret(_current, tr('Current password')),
          _secret(_next, tr('New password')),
          _message(_said),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(tr(
                'Both buttons sign out your other browsers and phones, and stop the calendar link of the web.')),
          ),
          FilledButton(
            onPressed: _busy ? null : () => _password(change: true),
            child: Text(tr('Change password')),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _busy ? null : () => _password(change: false),
            child: Text(tr('Only sign out other devices')),
          ),
        ],
      ),
    );
  }
}
