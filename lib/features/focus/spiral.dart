import 'dart:math' as math;

import 'package:flutter/material.dart';

/// How far round a session is, on the spiral of the app's mark. The shape is that of
/// the web's `components/timer/Spiral.tsx`, in a square of [_size].
const double _size = 288;
const int _steps = 220;

/// A point of the line: where it is, half its width across it there, and how long
/// the line is up to it.
typedef _Point = ({Offset at, Offset across, double length});

/// From the outside in, and thinner on the way.
final List<_Point> _line = () {
  (Offset, double) at(int i) {
    final double t = (i.clamp(0, _steps) / _steps) * 0.985;
    final double radius = _size * 0.43 * math.pow(1 - t, 0.92);
    final double turn = math.pi + 3.7 * math.pi * t;
    return (
      Offset(_size / 2 + radius * math.cos(turn), _size / 2 + radius * math.sin(turn)),
      _size * (0.065 - 0.0425 * t),
    );
  }

  double length = 0;
  return List<_Point>.generate(_steps + 1, (int i) {
    final Offset before = at(i - 1).$1;
    final (Offset here, double half) = at(i);
    final Offset way = at(i + 1).$1 - before;
    length += (here - before).distance;
    return (at: here, across: Offset(-way.dy, way.dx) / way.distance * half, length: length);
  });
}();

class SpiralPainter extends CustomPainter {
  const SpiralPainter({required this.part, required this.line, required this.done});

  /// How much of the session is over, 0 to 1.
  final double part;

  /// The colour of the whole line, and of the part that is done.
  final Color line;
  final Color done;

  /// The outline of the first [part] of the line, with round ends. Empty for none.
  static Path path(double part) {
    final double until = _line.last.length * part.clamp(0.0, 1.0);
    final List<_Point> points = <_Point>[
      if (part > 0)
        for (final _Point p in _line)
          if (p.length <= until) p,
    ];
    final Path path = Path();
    if (points.isEmpty) return path;
    final List<Offset> outer = <Offset>[for (final _Point p in points) p.at + p.across];
    final List<Offset> inner = <Offset>[for (final _Point p in points.reversed) p.at - p.across];
    void cap(Offset to, _Point of) =>
        path.arcToPoint(to, radius: Radius.circular(of.across.distance), clockwise: false);
    path.moveTo(outer.first.dx, outer.first.dy);
    for (final Offset o in outer.skip(1)) {
      path.lineTo(o.dx, o.dy);
    }
    cap(inner.first, points.last);
    for (final Offset o in inner.skip(1)) {
      path.lineTo(o.dx, o.dy);
    }
    cap(outer.first, points.first);
    return path..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / _size, size.height / _size);
    canvas.drawPath(path(1), Paint()..color = line);
    canvas.drawPath(path(part), Paint()..color = done);
  }

  @override
  bool shouldRepaint(SpiralPainter old) =>
      old.part != part || old.line != line || old.done != done;
}
