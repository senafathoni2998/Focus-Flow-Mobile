import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What time it is. A provider only so that a test can let the day go by.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// The day it is here, at midnight.
///
/// Watch this instead of asking the clock. The app stays in memory for days, and
/// what was worked out from the clock once is about yesterday until something else
/// happens to change.
///
/// The timer stands still while the phone sleeps, so `HomeShell` has the day looked
/// up again whenever the app comes back.
final todayProvider = Provider<DateTime>((ref) {
  final DateTime now = ref.watch(clockProvider)();
  final Timer midnight =
      Timer(DateTime(now.year, now.month, now.day + 1).difference(now), ref.invalidateSelf);
  ref.onDispose(midnight.cancel);
  return DateTime(now.year, now.month, now.day);
});
