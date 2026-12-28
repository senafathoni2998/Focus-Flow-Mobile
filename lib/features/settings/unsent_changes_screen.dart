import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/offline/queue_flusher.dart';
import '../../core/offline/queue_op.dart';
import '../../providers/write_queue_provider.dart';
import '../../widgets/common.dart';
import '../../core/l10n.dart';

/// Where writes go when they could not be sent.
///
/// The one rule this screen exists to enforce: NOTHING IS EVER AUTO-DISCARDED.
/// A task someone typed is theirs; if the server refused it, they get told why
/// and decide what happens to it. "Copy text" is what makes that literally true
/// even when the change itself is unsalvageable.
class UnsentChangesScreen extends ConsumerWidget {
  const UnsentChangesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final List<QueuedOp> pending = ref.watch(pendingOpsProvider);
    final List<QueuedOp> dead = ref.watch(deadOpsProvider);
    final FlushState state = ref.watch(queueStateProvider);
    final bool corrupted = ref.watch(queueCorruptedProvider);
    final int dropped = ref.watch(droppedDeadProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Unsent changes')),
        actions: <Widget>[
          IconButton(
            tooltip: tr('Try now'),
            icon: const Icon(Icons.refresh),
            onPressed: () => ref.read(queueFlusherProvider).flush(force: true),
          ),
        ],
      ),
      body: pending.isEmpty && dead.isEmpty
          ? (corrupted
              // Never claim everything is saved when we know it is not. A queue
              // file we could not read was moved aside rather than deleted, so
              // the work still exists on the device even though the app can no
              // longer act on it.
              ? EmptyState(
                  icon: Icons.report_outlined,
                  title: tr('Some unsent changes could not be recovered'),
                  subtitle: tr(
                      'A saved queue file could not be read, so it was set aside '
                      'rather than deleted. Anything it held was not sent.'),
                )
              : EmptyState(
                  icon: Icons.cloud_done_outlined,
                  title: tr('Everything is saved'),
                  subtitle: tr('Changes you make without a connection will wait here.'),
                ))
          : ListView(
              padding: const EdgeInsets.only(bottom: 32),
              children: <Widget>[
                if (dropped > 0)
                  // The cap is real, so say it happened rather than letting the
                  // oldest failures disappear behind a count that never moved.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                    child: Text(
                      tr.count(dropped, '1 older failure was dropped to make room.',
                          '{n} older failures were dropped to make room.'),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.error),
                    ),
                  ),
                if (dead.isNotEmpty) ...<Widget>[
                  _SectionHeader(
                    title: tr('Not saved'),
                    subtitle: tr.count(
                        dead.length,
                        '1 change the server refused. Nothing was discarded.',
                        '{n} changes the server refused. Nothing was discarded.'),
                  ),
                  for (final QueuedOp op in dead)
                    _DeadRow(op: op),
                ],
                if (pending.isNotEmpty) ...<Widget>[
                  _SectionHeader(
                    title: tr('Waiting to send'),
                    subtitle: tr(state == FlushState.pausedAuth
                        ? 'Sign in again to send these.'
                        : 'These go out as soon as there is a connection.'),
                  ),
                  for (final QueuedOp op in pending)
                    ListTile(
                      leading: Icon(
                        op.id == ref.watch(inFlightOpIdProvider)
                            ? Icons.cloud_sync
                            : Icons.schedule,
                        size: 20,
                      ),
                      title: Text(tr.summary(op.summary)),
                      subtitle: Text(_age(op.createdAtMs)),
                    ),
                ],
              ],
            ),
    );
  }
}

String _age(int ms) {
  if (ms <= 0) return tr('just now');
  final Duration d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
  if (d.inMinutes < 1) return tr('just now');
  if (d.inHours < 1) return tr('{n} min ago', {'n': d.inMinutes});
  if (d.inDays < 1) return tr('{n} h ago', {'n': d.inHours});
  return tr('{n} d ago', {'n': d.inDays});
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.subtitle});
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(title, style: text.titleSmall),
          const SizedBox(height: 2),
          Text(subtitle,
              style: text.bodySmall
                  ?.copyWith(color: Theme.of(context).colorScheme.outline)),
        ],
      ),
    );
  }
}

class _DeadRow extends ConsumerWidget {
  const _DeadRow({required this.op});
  final QueuedOp op;

  String get _why {
    switch (op.reason) {
      case DeadReason.orphaned:
        return tr('What it belongs to was not saved.');
      case DeadReason.unconfirmed:
        return tr.said(op.errorMessage ?? "We couldn't confirm this was saved.");
      case DeadReason.expired:
        return tr('This waited too long without a connection.');
      case DeadReason.rejected:
      case null:
        if (op.errorStatus == 409) {
          // Different from every other rejection: nothing is wrong with the
          // change, it was simply based on a version that no longer exists.
          return '${tr.said(op.errorMessage ?? 'This changed somewhere else.')} '
              '${tr('Trying again will send it anyway, over the newer version.')}';
        }
        return tr.said(op.errorMessage ?? 'The server refused this change.');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    // What was to take back a change, and has no answer to it to do that with.
    final Object? of = op.body?['of'];
    final bool again = of == null || ref.watch(queueIdMapProvider).containsKey(of);
    return ListTile(
      isThreeLine: true,
      leading: Icon(Icons.error_outline, color: scheme.error, size: 20),
      title: Text(tr.summary(op.summary)),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(_why),
          Text(_age(op.diedAtMs ?? op.createdAtMs),
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.outline)),
        ],
      ),
      trailing: PopupMenuButton<String>(
        onSelected: (String action) async {
          final QueueFlusher queue = ref.read(queueFlusherProvider);
          switch (action) {
            case 'retry':
              await queue.retryDead(op.id);
            case 'copy':
              await Clipboard.setData(ClipboardData(text: _plainText(op)));
              if (context.mounted) showInfo(context, tr('Copied'));
            case 'discard':
              final bool ok = await confirmDialog(
                context,
                title: tr('Discard this change?'),
                message: tr('It will not be sent, and there is no way to get it back.'),
                confirmLabel: tr('Discard'),
                destructive: true,
              );
              if (ok) await queue.discardDead(op.id);
          }
        },
        itemBuilder: (BuildContext _) => <PopupMenuEntry<String>>[
          if (again) PopupMenuItem<String>(value: 'retry', child: Text(tr('Try again'))),
          PopupMenuItem<String>(value: 'copy', child: Text(tr('Copy text'))),
          PopupMenuItem<String>(value: 'discard', child: Text(tr('Discard'))),
        ],
      ),
    );
  }
}

/// Everything the user actually typed, so it survives even if the change never
/// can. This is the difference between "we lost your task" and "here it is,
/// paste it wherever you like".
String _plainText(QueuedOp op) {
  final Map<String, dynamic>? body = op.body;
  if (body == null) return tr.summary(op.summary);
  final StringBuffer sb = StringBuffer();
  for (final String key in const <String>['title', 'description']) {
    final Object? v = body[key];
    if (v is String && v.trim().isNotEmpty) sb.writeln(v.trim());
  }
  final Object? tags = body['tags'];
  if (tags is List && tags.isNotEmpty) {
    sb.writeln(tags.whereType<String>().map((String t) => '#$t').join(' '));
  }
  final String out = sb.toString().trim();
  return out.isEmpty ? tr.summary(op.summary) : out;
}
