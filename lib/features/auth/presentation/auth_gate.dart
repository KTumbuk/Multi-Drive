import 'package:material_ui/material_ui.dart';

import '../application/auth_controller.dart';
import 'login_screen.dart';
import 'register_screen.dart';

/// Authentication-aware startup router.
///
/// Guarantees that unauthenticated users never see the main Multi Drive
/// application screens:
/// - [AuthStatus.checkingSession]: displays a session-verification splash screen.
/// - [AuthStatus.unauthenticated]: displays [LoginScreen] or [RegisterScreen].
/// - [AuthStatus.authenticated]: builds the main authenticated shell via [authenticatedBuilder].
class AuthGate extends StatefulWidget {
  const AuthGate({
    required this.authController,
    required this.authenticatedBuilder,
    this.onAuthenticated,
    this.onUnauthenticated,
    super.key,
  });

  final AuthController authController;
  final WidgetBuilder authenticatedBuilder;
  final VoidCallback? onAuthenticated;
  final VoidCallback? onUnauthenticated;

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  bool _showRegister = false;
  AuthStatus? _lastStatus;

  @override
  void initState() {
    super.initState();
    _lastStatus = widget.authController.status;
    widget.authController.addListener(_handleAuthChange);
    if (_lastStatus == AuthStatus.authenticated) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.onAuthenticated?.call();
      });
    }
  }

  @override
  void didUpdateWidget(covariant AuthGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.authController != widget.authController) {
      oldWidget.authController.removeListener(_handleAuthChange);
      widget.authController.addListener(_handleAuthChange);
      _lastStatus = widget.authController.status;
    }
  }

  void _handleAuthChange() {
    final nextStatus = widget.authController.status;
    if (_lastStatus != AuthStatus.authenticated &&
        nextStatus == AuthStatus.authenticated) {
      // Reset auth form toggle so returning after logout always lands on Login.
      if (_showRegister && mounted) {
        setState(() {
          _showRegister = false;
        });
      }
      widget.onAuthenticated?.call();
    } else if (_lastStatus == AuthStatus.authenticated &&
        nextStatus == AuthStatus.unauthenticated) {
      if (_showRegister && mounted) {
        setState(() {
          _showRegister = false;
        });
      }
      widget.onUnauthenticated?.call();
    }
    _lastStatus = nextStatus;
  }

  @override
  void dispose() {
    widget.authController.removeListener(_handleAuthChange);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.authController,
      builder: (context, _) {
        switch (widget.authController.status) {
          case AuthStatus.checkingSession:
            return const _SessionCheckingScreen();
          case AuthStatus.unauthenticated:
            if (_showRegister) {
              return RegisterScreen(
                controller: widget.authController,
                onNavigateToLogin: () => setState(() => _showRegister = false),
              );
            }
            return LoginScreen(
              controller: widget.authController,
              onNavigateToRegister: () => setState(() => _showRegister = true),
            );
          case AuthStatus.authenticated:
            return widget.authenticatedBuilder(context);
        }
      },
    );
  }
}

class _SessionCheckingScreen extends StatelessWidget {
  const _SessionCheckingScreen();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FA),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: colorScheme.primary,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(
                Icons.cloud_done_outlined,
                color: colorScheme.onPrimary,
                size: 30,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              'Multi Drive',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 16),
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 2.6),
            ),
            const SizedBox(height: 12),
            Text(
              'Memeriksa sesi akun Anda...',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
