import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/theme.dart';

/// Every pair of colours that carries text can be read: 4.5 to 1 at the least.

double contrast(Color a, Color b) {
  final double x = a.computeLuminance(), y = b.computeLuminance();
  return (max(x, y) + 0.05) / (min(x, y) + 0.05);
}

void main() {
  for (final (String name, ThemeData theme) in <(String, ThemeData)>[
    ('light', AppTheme.light()),
    ('dark', AppTheme.dark()),
  ]) {
    final ColorScheme s = theme.colorScheme;
    final AppColors c = theme.extension<AppColors>()!;
    final Map<String, Color> grounds = <String, Color>{
      'page': s.surface,
      'card': s.surfaceContainerLowest,
      'soft fill': s.surfaceContainerHighest,
    };
    final List<(String, Color, Color)> pairs = <(String, Color, Color)>[
      for (final MapEntry<String, Color> g in grounds.entries)
        for (final (String what, Color ink) in <(String, Color)>[
          ('onSurface', s.onSurface),
          ('onSurfaceVariant', s.onSurfaceVariant),
          ('faint text', s.outline),
          ('primary', s.primary),
          ('error', s.error),
        ])
          ('$what on ${g.key}', ink, g.value),
      // Never written on the soft fill.
      for (final String g in <String>['page', 'card']) ...<(String, Color, Color)>[
        ('success on $g', c.success, grounds[g]!),
        ('warning on $g', c.warning, grounds[g]!),
      ],
      ('onPrimary', s.onPrimary, s.primary),
      ('the filled button', c.onFill, c.fill),
      ('onPrimaryContainer', s.onPrimaryContainer, s.primaryContainer),
      ('onSecondaryContainer', s.onSecondaryContainer, s.secondaryContainer),
      ('onSurface on the selected', s.onSurface, s.secondaryContainer),
      ('onTertiaryContainer', s.onTertiaryContainer, s.tertiaryContainer),
      ('tertiary on card', s.tertiary, s.surfaceContainerLowest),
      ('onError', s.onError, s.error),
      ('onErrorContainer', s.onErrorContainer, s.errorContainer),
      ('the snack bar', s.onInverseSurface, s.inverseSurface),
      ('its Undo', s.inversePrimary, s.inverseSurface),
      ('on success', c.onSuccess, c.success),
    ];

    test('text can be read in the $name theme', () {
      for (final (String what, Color ink, Color ground) in pairs) {
        expect(contrast(ink, ground), greaterThanOrEqualTo(4.5), reason: '$what ($name)');
      }
    });
  }

  test("the colours are the web's", () {
    final ThemeData light = AppTheme.light(), dark = AppTheme.dark();
    expect(light.colorScheme.surface, const Color(0xFFF2F8FC));
    expect(light.colorScheme.surfaceContainerLowest, const Color(0xFFFFFFFF));
    expect(dark.colorScheme.surface, const Color(0xFF061B26));
    expect(dark.colorScheme.surfaceContainerLowest, const Color(0xFF0A2836));
    for (final ThemeData t in <ThemeData>[light, dark]) {
      expect(t.extension<AppColors>()!.fill, const Color(0xFF0277B3));
      expect(t.extension<AppColors>()!.onFill, const Color(0xFFFFFFFF));
    }
  });

  testWidgets('a filled button is the fill, and a tonal one is soft', (WidgetTester tester) async {
    for (final ThemeData theme in <ThemeData>[AppTheme.light(), AppTheme.dark()]) {
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        themeAnimationDuration: Duration.zero,
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => Column(children: <Widget>[
              FilledButton(onPressed: () {}, child: const Text('Filled')),
              FilledButton.tonal(
                  style: AppTheme.tonal(context), onPressed: () {}, child: const Text('Tonal')),
            ]),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      Color? ground(String label) => tester
          .widget<Material>(find
              .ancestor(of: find.text(label), matching: find.byType(Material))
              .first)
          .color;
      expect(ground('Filled'), const Color(0xFF0277B3));
      expect(ground('Tonal'), theme.colorScheme.secondaryContainer);
    }
  });
}
