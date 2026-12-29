import 'package:flutter/material.dart';

import '../core/constants.dart';
import '../core/l10n.dart';

/// The icon and the colour of a habit or a goal.
class LookFields extends StatelessWidget {
  const LookFields({
    super.key,
    required this.icon,
    required this.color,
    required this.onIcon,
    required this.onColor,
  });

  final String icon;
  final String color;
  final ValueChanged<String> onIcon;
  final ValueChanged<String> onColor;

  static const Map<String, String> _colours = <String, String>{
    'primary': 'Blue',
    'success': 'Green',
    'warning': 'Amber',
    'danger': 'Red',
  };

  Widget _head(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text(text, style: const TextStyle(fontWeight: FontWeight.w600)),
      );

  /// Larger than it looks, for a finger. [name] is for what has no text in it.
  Widget _choice({
    required bool chosen,
    required VoidCallback onTap,
    required Widget child,
    String? name,
  }) =>
      Semantics(
        button: true,
        selected: chosen,
        label: name,
        child: InkResponse(
          onTap: onTap,
          radius: 24,
          child: SizedBox.square(dimension: 48, child: Center(child: child)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _head(tr('Icon')),
        Wrap(
          children: [
            for (final String e in kIconChoices)
              _choice(
                chosen: icon == e,
                onTap: () => onIcon(e),
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: scheme.surfaceContainerHighest,
                    // The fill alone can hardly be told from that of the others.
                    shape: CircleBorder(
                      side: icon == e
                          ? BorderSide(color: scheme.primary, width: 2)
                          : BorderSide.none,
                    ),
                  ),
                  child: SizedBox.square(
                    dimension: 40,
                    child: Center(
                      // A picture, which has to stay inside the circle.
                      child: MediaQuery.withNoTextScaling(
                          child: Text(e, style: const TextStyle(fontSize: 18))),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        _head(tr('Color')),
        Wrap(
          children: [
            for (final String c in kSemanticColors)
              _choice(
                chosen: color == c,
                onTap: () => onColor(c),
                name: tr(_colours[c] ?? c),
                child: CircleAvatar(
                  radius: 18,
                  backgroundColor: semanticColor(c),
                  child: color == c
                      ? const Icon(Icons.check, color: Colors.white, size: 18)
                      : null,
                ),
              ),
          ],
        ),
      ],
    );
  }
}
