import 'package:flutter/material.dart';

import '../core/l10n.dart';
import 'common.dart';

/// Ask whether what was entered may be thrown away.
Future<bool> askToDiscard(BuildContext context) => confirmDialog(
      context,
      title: tr('Discard your changes?'),
      message: tr('What you entered here has not been saved.'),
      confirmLabel: tr('Discard'),
    );

/// Around a form: asks before what was entered in it is thrown away, as the web does.
class UnsavedGuard extends StatelessWidget {
  const UnsavedGuard({
    super.key,
    required this.typed,
    required this.unsaved,
    required this.child,
  });

  /// The text fields of the form, which change without it being built again. The rest
  /// builds it again.
  final List<TextEditingController> typed;

  /// Whether something would be lost by leaving now.
  final bool Function() unsaved;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge(typed),
        builder: (BuildContext context, Widget? form) => PopScope<Object?>(
          canPop: !unsaved(),
          onPopInvokedWithResult: (bool left, _) async {
            if (left) return;
            if (await askToDiscard(context) && context.mounted) Navigator.of(context).pop();
          },
          child: form!,
        ),
        child: child,
      );
}
