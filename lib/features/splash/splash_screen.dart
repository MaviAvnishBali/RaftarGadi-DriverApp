import 'package:design_system/design_system.dart';
import 'package:driver_app/app/router/routes.dart';
import 'package:driver_app/session/session_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Brand splash shown while the session is restored from storage. Once
/// [SessionController.bootstrap] resolves the status, the router redirects
/// away automatically.
class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});

  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen> {
  @override
  void initState() {
    super.initState();
    _startBootstrap();
  }

  Future<void> _startBootstrap() async {
    try {
      await Future.wait([
        ref
            .read(sessionControllerProvider.notifier)
            .bootstrap()
            .timeout(const Duration(seconds: 8), onTimeout: () {
              // Keep cached authenticated session if bootstrap is slow
              ref.read(sessionControllerProvider.notifier).restoreCachedOnTimeout();
            }),
        Future<void>.delayed(const Duration(milliseconds: 2000)),
      ]);
    } catch (_) {
      ref.read(sessionControllerProvider.notifier).restoreCachedOnTimeout();
    }

    if (!mounted) return;
    final session = ref.read(sessionControllerProvider);
    if (session.isAuthenticated && session.stage == OnboardingStage.completed) {
      context.go(Routes.home);
    } else {
      context.go(Routes.welcome);
    }
  }

  @override
  Widget build(BuildContext context) => const RaftarSplash(badge: 'DRIVER PARTNER');
}
