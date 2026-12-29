import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/auth_provider.dart';
import '../../providers/providers.dart';
import '../../widgets/common.dart';
import '../../providers/write_queue_provider.dart';
import '../../widgets/server_url_dialog.dart';
import 'unsent_changes_screen.dart';
import '../archived/archived_screen.dart';
import 'account_section.dart';
import 'day_hours_section.dart';
import 'focus_settings_section.dart';
import 'language_section.dart';
import '../../core/app_version.dart';
import '../../core/l10n.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, this.toHours = false});

  /// Open at "Hours a day", for who comes from the Upcoming page.
  final bool toHours;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final GlobalKey _hours = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (!widget.toHours) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final BuildContext? hours = _hours.currentContext;
      if (hours != null) Scrollable.ensureVisible(hours);
    });
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    final baseUrl = ref.watch(apiBaseProvider);

    return Scaffold(
      appBar: AppBar(title: Text(tr('Settings'))),
      body: ListView(
        // All of it is built, or there would be nothing yet to scroll to.
        scrollCacheExtent: widget.toHours ? const ScrollCacheExtent.pixels(5000) : null,
        children: [
          const SizedBox(height: 8),
          _SectionHeader(tr('Account')),
          ListTile(
            leading: const Icon(Icons.person_outline),
            title: Text(user?.name?.isNotEmpty == true ? user!.name! : tr('FocusFlow user')),
            subtitle: Text(user?.email ?? ''),
          ),
          AccountSection(key: ValueKey<String>('account ${user?.id}')),
          const Divider(),
          _SectionHeader(tr('Focus timer')),
          // What was typed belongs to the account it was typed in.
          FocusSettingsSection(key: ValueKey<String?>(user?.id)),
          const Divider(),
          _SectionHeader(tr('Hours a day'), key: _hours),
          DayHoursSection(key: ValueKey<String>('hours ${user?.id}')),
          const Divider(),
          _SectionHeader(tr('Data')),
          ListTile(
            leading: const Icon(Icons.archive_outlined),
            title: Text(tr('Archived')),
            subtitle: Text(tr('Restore goals and habits you put away')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const ArchivedScreen()),
            ),
          ),
          const Divider(),
          _SectionHeader(tr('Language')),
          const LanguageSection(),
          const Divider(),
          _SectionHeader(tr('Server')),
          Consumer(builder: (context, ref, _) {
            final unsent = ref.watch(unsentCountProvider);
            if (unsent == 0) return const SizedBox.shrink();
            final failed = ref.watch(failedCountProvider);
            final scheme = Theme.of(context).colorScheme;
            return ListTile(
              leading: Icon(
                failed > 0 ? Icons.error_outline : Icons.cloud_upload_outlined,
                color: failed > 0 ? scheme.error : null,
              ),
              title: Text(tr('Unsent changes ({n})', {'n': unsent})),
              subtitle: Text(failed > 0
                  ? tr("{n} couldn't be saved — nothing was discarded", {'n': failed})
                  : tr('Waiting for a connection')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const UnsentChangesScreen()),
              ),
            );
          }),
          Builder(builder: (context) {
            // Stated on the row rather than only in a README nobody re-reads.
            // Over plain http the bearer token is readable by anyone on the same
            // network, and no amount of client-side care changes that — the
            // manifest's host allowlist narrows WHERE it can be sent, not who
            // can read it on the way. The app still works; the user is told.
            final bool cleartext = Uri.tryParse(baseUrl)?.scheme == 'http';
            final scheme = Theme.of(context).colorScheme;
            return ListTile(
              leading: Icon(cleartext ? Icons.lock_open : Icons.dns_outlined,
                  color: cleartext ? scheme.error : null),
              title: Text(tr('Server URL')),
              subtitle: Text(
                cleartext
                    ? '$baseUrl\n${tr('Not encrypted — anyone on this network can read '
                        'your sign-in token. Put TLS in front of the backend and '
                        'use https.')}'
                    : baseUrl,
                style: cleartext ? TextStyle(color: scheme.error) : null,
              ),
              isThreeLine: cleartext,
              trailing: const Icon(Icons.edit_outlined),
              onTap: () => showServerUrlDialog(context, ref),
            );
          }),
          const Divider(),
          _SectionHeader(tr('About')),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('FocusFlow Mobile'),
            subtitle: Text(<String>[
              tr('Android client for the self-hosted FocusFlow app'),
              if (ref.watch(appVersionProvider).valueOrNull case final String version)
                tr('Version {version}', {'version': version}),
            ].join('\n')),
          ),
          const Divider(),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: OutlinedButton.icon(
              onPressed: () async {
                final unsent = ref.read(unsentCountProvider);
                if (unsent > 0) {
                  final choice = await _confirmSignOutWithUnsent(
                      context, unsent, ref.read(failedCountProvider));
                  if (choice == null) return;
                  await ref
                      .read(authControllerProvider.notifier)
                      .logout(discardUnsent: choice);
                  return;
                }
                final ok = await confirmDialog(
                  context,
                  title: tr('Sign out?'),
                  message: tr('You will need to sign in again.'),
                  confirmLabel: tr('Sign out'),
                  destructive: false,
                );
                if (ok) await ref.read(authControllerProvider.notifier).logout();
              },
              icon: const Icon(Icons.logout),
              label: Text(tr('Sign out')),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
          const SizedBox(height: 8),
          // Google Play requires an in-app way to delete the account for any app
          // that can create one. Quieter than Sign out on purpose — a text
          // button, not a filled one — and it asks for the password again.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextButton.icon(
              onPressed: () => _deleteAccount(context, ref),
              icon: const Icon(Icons.delete_forever_outlined),
              label: Text(tr('Delete account')),
              style: TextButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.bold,
          letterSpacing: 0.5,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

/// Signing out with work still unsent.
///
/// Returns null to cancel, false to KEEP the queue, true to discard it.
///
/// Keeping is the default and the safe answer: the file stays scoped to this
/// account, so no other user can read or send it, and it drains the moment they
/// sign back in. Destroying someone's typed work because they signed out on a
/// shared phone is exactly the loss this whole feature exists to prevent — so
/// discarding is offered, never assumed.
Future<bool?> _confirmSignOutWithUnsent(
    BuildContext context, int unsent, int failed) {
  // The wording distinguishes the two, because they behave differently and the
  // dialog used to promise the same thing for both. A pending change really is
  // sent on the next sign-in; a FAILED one is never retried on its own — it
  // waits in Unsent changes for the user to decide. Saying "they will be sent"
  // about a dead letter is a promise the app does not keep.
  final int waiting = unsent - failed;
  final String body;
  if (failed == 0) {
    body = tr(waiting == 1
        ? 'It will be sent the next time you sign in to this account.'
        : 'They will be sent the next time you sign in to this account.');
  } else if (waiting == 0) {
    body = tr(failed == 1
        ? 'It could not be saved and will not be retried on its own. It will '
            'still be here, in Unsent changes, when you sign back in.'
        : 'They could not be saved and will not be retried on their own. They '
            'will still be here, in Unsent changes, when you sign back in.');
  } else {
    body = tr(
        '{waiting} will be sent the next time you sign in. {failed} could not '
        'be saved and will be waiting in Unsent changes.',
        {'waiting': waiting, 'failed': failed});
  }
  return showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(
          tr.count(unsent, 'You have 1 unsent change', 'You have {n} unsent changes')),
      content: Text(body),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(tr('Cancel')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: TextButton.styleFrom(
              foregroundColor: Theme.of(ctx).colorScheme.error),
          child: Text(tr('Discard and sign out')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(tr('Sign out')),
        ),
      ],
    ),
  );
}

/// Explain what is about to happen, then ask for the password.
///
/// The unsent count is part of the explanation, not an afterthought: those
/// writes are the one thing deletion destroys that the server never had.
Future<void> _deleteAccount(BuildContext context, WidgetRef ref) async {
  final unsent = ref.read(unsentCountProvider);
  final email = ref.read(authControllerProvider).user?.email ?? tr('this account');
  final controller = TextEditingController();
  // Captured before any await: once the account is gone the auth state flips
  // and this screen is replaced, so its own context can no longer show anything.
  final messenger = ScaffoldMessenger.maybeOf(context);

  final password = await showDialog<String>(
    context: context,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      return AlertDialog(
        title: Text(tr('Delete account?')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr(
                  'Permanently deletes {email} and everything in it — tasks, habits and '
                  'check-ins, goals, focus sessions, reminders. This cannot be undone.',
                  {'email': email}),
            ),
            if (unsent > 0) ...[
              const SizedBox(height: 8),
              Text(
                tr.count(unsent, '1 unsent change on this phone will be discarded too.',
                    '{n} unsent changes on this phone will be discarded too.'),
                style: TextStyle(color: scheme.error, fontWeight: FontWeight.w600),
              ),
            ],
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              obscureText: true,
              autofocus: true,
              autocorrect: false,
              decoration: InputDecoration(labelText: tr('Your password')),
              onSubmitted: (v) => Navigator.of(ctx).pop(v.trim().isEmpty ? null : v),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(null), child: Text(tr('Cancel'))),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: scheme.error, foregroundColor: scheme.onError),
            onPressed: () {
              final v = controller.text;
              Navigator.of(ctx).pop(v.trim().isEmpty ? null : v);
            },
            child: Text(tr('Delete permanently')),
          ),
        ],
      );
    },
  );
  if (password == null) return;

  try {
    await ref.read(authControllerProvider.notifier).deleteAccount(password);
    messenger?.showSnackBar(SnackBar(content: Text(tr('Account deleted'))));
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}
