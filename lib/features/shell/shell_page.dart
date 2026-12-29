import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/auth_provider.dart';
import '../../providers/dashboard_provider.dart';
import '../../providers/goals_provider.dart';
import '../dashboard/dashboard_screen.dart';
import '../focus/focus_screen.dart';
import '../goals/goals_screen.dart';
import '../settings/settings_screen.dart';

/// Counts the times the app has had to catch up, after being away or on a new day,
/// for the pages that lie over the tabs.
final catchUpProvider = StateProvider<int>((ref) => 0);

/// The screens that have no tab of their own.
enum MorePage {
  goals('Goals', Icons.flag_outlined),
  overview('Overview', Icons.insights_outlined),
  focus('Focus timer', Icons.timer_outlined),
  settings('Settings', Icons.settings_outlined);

  const MorePage(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// One of them, open over the tabs. It asks for what a tab would ask for, and goes
/// when whoever it was about is gone.
class ShellPage extends ConsumerStatefulWidget {
  const ShellPage({super.key, required this.page, required this.child});
  final MorePage page;
  final Widget child;

  static Future<void> open(BuildContext context, MorePage page, {Widget? child}) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ShellPage(
          page: page,
          child: child ??
              switch (page) {
                MorePage.goals => const GoalsScreen(),
                MorePage.overview => const DashboardScreen(),
                MorePage.focus => const FocusScreen(),
                MorePage.settings => const SettingsScreen(),
              },
        ),
      ));

  @override
  ConsumerState<ShellPage> createState() => _ShellPageState();
}

class _ShellPageState extends ConsumerState<ShellPage> {
  @override
  void initState() {
    super.initState();
    Future<void>.microtask(() {
      if (!mounted) return;
      _refresh();
      // Settings shows the profile, and Overview the name in it. The timer asks
      // for itself, and catching up asks for it too.
      if (widget.page == MorePage.overview || widget.page == MorePage.settings) {
        ref.read(authControllerProvider.notifier).refreshUser();
      }
    });
  }

  /// What the server works out, and so never arrives as a change.
  void _refresh() {
    switch (widget.page) {
      case MorePage.goals:
        ref.read(goalsControllerProvider.notifier).refresh();
      case MorePage.overview:
        ref.read(dashboardControllerProvider.notifier).refresh();
      case MorePage.focus || MorePage.settings:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(catchUpProvider, (_, __) => _refresh());
    ref.listen(authControllerProvider.select((s) => s.status), (_, AuthStatus status) {
      if (status == AuthStatus.authenticated) return;
      // Over the login screen it would show nothing of anybody.
      final ModalRoute<Object?>? route = ModalRoute.of(context);
      if (route != null && route.isActive) Navigator.of(context).removeRoute(route);
    });
    return widget.child;
  }
}
