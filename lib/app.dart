import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/theme.dart';
import 'features/auth/login_screen.dart';
import 'features/shell/home_shell.dart';
import 'providers/auth_provider.dart';
import 'providers/reminder_poller.dart';
import 'providers/session_provider.dart';
import 'providers/share_provider.dart';
import 'providers/widget_provider.dart';
import 'providers/write_queue_provider.dart';

class FocusFlowApp extends StatelessWidget {
  const FocusFlowApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FocusFlow',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.system,
      home: const AuthGate(),
    );
  }
}

/// Routes between the splash / login / app shell based on auth state.
class AuthGate extends ConsumerWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Instantiate the reminder poller once, above the screen swap, so it outlives
    // navigation and starts/stops itself with the auth state.
    ref.watch(reminderPollerProvider);
    // Started above the auth swap so a share that arrives while signed out is
    // still captured; HomeShell consumes it once there is somewhere to put it.
    ref.watch(shareListenerProvider);
    // Mirrors the task list to the home-screen widget on the same events the
    // UI reacts to, so the two can never disagree.
    ref.watch(widgetSyncProvider);
    // Built here so it exists before any screen can enqueue a write, and so a
    // queue left over from a previous session starts draining at launch.
    ref.watch(queueFlusherProvider);
    // A focus session goes on, and ends, without its screen being open.
    ref.watch(focusControllerProvider.notifier);

    final status = ref.watch(authControllerProvider).status;
    switch (status) {
      case AuthStatus.unknown:
        return const _Splash();
      case AuthStatus.authenticated:
        return const HomeShell();
      case AuthStatus.unauthenticated:
        return const LoginScreen();
    }
  }
}

class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('✅', style: TextStyle(fontSize: 56)),
            const SizedBox(height: 16),
            Text('FocusFlow', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 24),
            const CircularProgressIndicator(),
          ],
        ),
      ),
    );
  }
}
