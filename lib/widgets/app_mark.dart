import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../features/focus/spiral.dart';

/// The spiral of the app, as on its icon and in the web's `components/ui/Mark.tsx`. For
/// the eye only: the name of the app is under it.
class AppMark extends StatelessWidget {
  const AppMark({super.key});

  static const double _size = 72;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    return Container(
      width: _size,
      height: _size,
      padding: const EdgeInsets.all(_size * 0.045),
      decoration: BoxDecoration(
        color: colors.fill,
        borderRadius: BorderRadius.circular(_size * 0.22),
      ),
      child: CustomPaint(
        painter: SpiralPainter(part: 0, line: colors.onFill, done: colors.onFill),
      ),
    );
  }
}
