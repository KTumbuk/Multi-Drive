import 'package:material_ui/material_ui.dart';

import '../core/theme/app_theme.dart';
import '../core/theme/theme_controller.dart';
import '../features/activity/application/activity_controller.dart';
import '../features/auth/application/auth_controller.dart';
import '../features/auth/presentation/auth_gate.dart';
import '../features/capacity/application/capacity_controller.dart';
import '../features/connected_drives/application/drive_accounts_controller.dart';
import '../features/file_explorer/application/file_explorer_controller.dart';
import '../features/guest_links/application/guest_links_controller.dart';
import '../features/sharing/application/sharing_controller.dart';
import '../features/trash/application/trash_controller.dart';
import 'app_shell.dart';

/// Root Flutter widget for the Multi Drive Windows desktop application.
class MultiDriveApp extends StatefulWidget {
  const MultiDriveApp({
    required this.controller,
    this.fileExplorerController,
    this.sharingController,
    this.guestLinksController,
    this.capacityController,
    this.activityController,
    this.trashController,
    this.authController,
    this.themeController,
    this.onAuthenticated,
    this.onUnauthenticated,
    this.initialSection = AppNavigationSection.driveAccounts,
    super.key,
  });

  final DriveAccountsController controller;
  final FileExplorerController? fileExplorerController;
  final SharingController? sharingController;
  final GuestLinksController? guestLinksController;
  final CapacityController? capacityController;
  final ActivityController? activityController;
  final TrashController? trashController;
  final AuthController? authController;
  final ThemeController? themeController;
  final VoidCallback? onAuthenticated;
  final VoidCallback? onUnauthenticated;
  final AppNavigationSection initialSection;

  @override
  State<MultiDriveApp> createState() => _MultiDriveAppState();
}

class _MultiDriveAppState extends State<MultiDriveApp>
    with WidgetsBindingObserver {
  ThemeController? _ownedThemeController;

  ThemeController get _effectiveThemeController =>
      widget.themeController ?? (_ownedThemeController ??= ThemeController());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangePlatformBrightness() {
    super.didChangePlatformBrightness();
    if (_effectiveThemeController.themeMode == ThemeMode.system && mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ownedThemeController?.dispose();
    AppColors.setDarkMode(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeCtrl = _effectiveThemeController;
    return ListenableBuilder(
      listenable: themeCtrl,
      builder: (context, _) {
        final platformBrightness =
            WidgetsBinding.instance.platformDispatcher.platformBrightness;
        final isDark = switch (themeCtrl.themeMode) {
          ThemeMode.light => false,
          ThemeMode.dark => true,
          ThemeMode.system => platformBrightness == Brightness.dark,
        };
        AppColors.setDarkMode(isDark);

        final shell = AppShell(
          accountsController: widget.controller,
          fileExplorerController: widget.fileExplorerController,
          sharingController: widget.sharingController,
          guestLinksController: widget.guestLinksController,
          capacityController: widget.capacityController,
          activityController: widget.activityController,
          trashController: widget.trashController,
          authController: widget.authController,
          initialSection: widget.initialSection,
        );

        return ThemeControllerScope(
          controller: themeCtrl,
          child: MaterialApp(
            title: 'Multi Drive',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightTheme(),
            darkTheme: AppTheme.darkTheme(),
            themeMode: themeCtrl.themeMode,
            themeAnimationDuration: Duration.zero,
            builder: (appContext, child) {
              AppColors.setDarkMode(
                Theme.of(appContext).brightness == Brightness.dark,
              );
              return child ?? const SizedBox.shrink();
            },
            home: widget.authController != null
                ? AuthGate(
                    authController: widget.authController!,
                    onAuthenticated: widget.onAuthenticated,
                    onUnauthenticated: widget.onUnauthenticated,
                    authenticatedBuilder: (_) => shell,
                  )
                : shell,
          ),
        );
      },
    );
  }
}

/// Fallback screen displayed if local SQLite or platform bootstrap fails.
class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({
    required this.message,
    super.key,
  });

  final String message;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Multi Drive',
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    size: 48,
                    color: Colors.red,
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Multi Drive gagal dimulai',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
