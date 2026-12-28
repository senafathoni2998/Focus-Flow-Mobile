import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/token_storage.dart';
import 'package:focusflow_mobile/features/dashboard/dashboard_screen.dart';
import 'package:focusflow_mobile/models/dashboard.dart';
import 'package:focusflow_mobile/providers/dashboard_provider.dart';
import 'package:focusflow_mobile/providers/providers.dart';

class _NobodySignedIn implements TokenStorage {
  @override
  dynamic noSuchMethod(Invocation i) => Future<String?>.value();
}

class _Figures extends DashboardController {
  _Figures(super.ref);
  @override
  Future<void> load() async => state = AsyncValue<DashboardSummary>.data(
        DashboardSummary.fromJson(<String, dynamic>{
          'tasks': <String, dynamic>{
            'total': 1234,
            'byStatus': <String, dynamic>{'todo': 1234, 'in-progress': 12},
            'overdue': 12,
          },
          'focusMinutesThisWeek': 1234,
        }),
      );
}

void main() {
  // 1.3 is the largest text of most phones, 2 that of Android 14 and later.
  for (final double size in <double>[1, 1.3, 2]) {
    testWidgets('the figures fit on a small phone with text at $size times its size', (WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(360, 2400)
        ..devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = size;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(ProviderScope(
        overrides: <Override>[
          tokenStorageProvider.overrideWithValue(_NobodySignedIn()),
          dashboardControllerProvider.overrideWith((Ref ref) => _Figures(ref)),
        ],
        child: const MaterialApp(home: DashboardScreen()),
      ));
      await tester.pumpAndSettle();

      expect(find.text('20h 34m'), findsOneWidget);
      expect(tester.takeException(), isNull); // "A RenderFlex overflowed by 14 pixels on the bottom"
    });
  }
}
