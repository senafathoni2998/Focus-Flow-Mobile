// What goals and habits count: books, kilometres, glasses of water, rupiah.

/// The most that the server counts to.
const double mostCounted = 1e12;

/// How far one is after a step, as the server works it out: never below nothing.
double afterStep(num soFar, num step) => tidy(soFar + step).clamp(0, mostCounted).toDouble();

/// [n] as on paper, where 1.2 less 1 is 0.2 and not 0.19999999999999996, and 8 rather
/// than 8.0.
num tidy(num n) {
  final double round = double.parse(n.toStringAsFixed(6));
  return round == round.roundToDouble() ? round.toInt() : round;
}
