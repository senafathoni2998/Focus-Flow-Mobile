import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/l10n.dart';
import '../core/theme.dart';

/// Shared small UI helpers used across screens.

void showError(BuildContext context, Object error) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(tr.said(error.toString())),
        backgroundColor: Theme.of(context).colorScheme.error,
        behavior: SnackBarBehavior.floating,
      ),
    );
}

void showInfo(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
}

final RegExp _inWord = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// [title] as a message names it: enough to know which one it is.
String named(String title) {
  const int most = 32;
  final Characters all = title.characters;
  if (all.length <= most) return title;
  String start = all.take(most - 1).string;
  if (_inWord.hasMatch(all.elementAt(most - 1))) {
    final int space = start.lastIndexOf(' ');
    if (space > most / 2) start = start.substring(0, space);
  }
  return '${start.trimRight()}…';
}

class LoadingCenter extends StatelessWidget {
  const LoadingCenter({super.key});
  @override
  Widget build(BuildContext context) => const Center(child: CircularProgressIndicator());
}

class ErrorRetry extends StatelessWidget {
  const ErrorRetry({super.key, required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_outlined, size: 48, color: Theme.of(context).colorScheme.error),
            const SizedBox(height: 12),
            Text(tr.said(message), textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton.tonalIcon(
              style: AppTheme.tonal(context),
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: Text(tr('Retry')),
            ),
          ],
        ),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.subtitle});
  final IconData icon;
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: muted),
            const SizedBox(height: 12),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              Text(subtitle!, textAlign: TextAlign.center, style: TextStyle(color: muted)),
            ],
          ],
        ),
      ),
    );
  }
}

/// A field for one line of text, as a title is, that shows the whole of it on as many
/// lines as that takes.
class LineField extends StatelessWidget {
  const LineField({
    super.key,
    required this.controller,
    required this.decoration,
    this.autofocus = false,
    this.onChanged,
    this.onEditingComplete,
  });

  final TextEditingController controller;
  final InputDecoration decoration;
  final bool autofocus;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onEditingComplete;

  @override
  Widget build(BuildContext context) => TextField(
        controller: controller,
        decoration: decoration,
        autofocus: autofocus,
        onChanged: onChanged,
        onEditingComplete: onEditingComplete,
        textCapitalization: TextCapitalization.sentences,
        maxLines: null,
        // Or the keyboard has a key for the next line where "done" should be.
        keyboardType: TextInputType.text,
        textInputAction: TextInputAction.done,
        inputFormatters: [FilteringTextInputFormatter.deny('\n', replacementString: ' ')],
      );
}

/// A list to choose one from, as high as its text needs. By itself it would be as high as
/// a line that has grown as much as its letters. From version 14 on, Android makes large
/// text grow less than small, and the letters were cut off at the bottom.
class ChoiceField<T> extends StatelessWidget {
  const ChoiceField({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.label,
  });

  final T value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final String? label;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<T>(
        initialValue: value,
        isExpanded: true, // or a long one pushes the arrow off the screen
        isDense: false,
        decoration: InputDecoration(
          labelText: label,
          // An item has room above and below by itself.
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        ),
        items: items,
        onChanged: onChanged,
      );
}

/// A rounded surface "card" without depending on the (version-fragile) global
/// CardTheme.
class SoftCard extends StatelessWidget {
  const SoftCard({super.key, required this.child, this.onTap, this.padding});
  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLowest,
      shape: AppTheme.card(scheme),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: padding ?? const EdgeInsets.all(14), child: child),
      ),
    );
  }
}

/// Confirm dialog returning true on confirm.
Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String? confirmLabel,
  bool destructive = true,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: Theme.of(ctx).colorScheme.error,
                  foregroundColor: Theme.of(ctx).colorScheme.onError)
              : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirmLabel ?? tr('Delete')),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// Said out loud whenever a write was queued rather than sent.
///
/// A screen that closes normally after a save reads as "it is on the server".
/// When it is only on this phone, that difference matters — especially before
/// the user closes the app, switches device, or wonders why the web app has not
/// caught up.
void showOfflineSaved(BuildContext context) {
  showInfo(context, tr("Saved offline — will sync when you're back online"));
}
