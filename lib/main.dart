import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'app/app.dart';
import 'app/app_shell.dart';
import 'core/errors/app_exceptions.dart';
import 'core/theme/theme_controller.dart';
import 'features/activity/application/activity_controller.dart';
import 'features/activity/data/http_activity_api_client.dart';
import 'features/auth/application/auth_controller.dart';
import 'features/auth/application/auth_service.dart';
import 'features/auth/data/backend_config.dart';
import 'features/auth/data/http_auth_api_client.dart';
import 'features/auth/data/secure_session_store.dart';
import 'features/capacity/application/capacity_controller.dart';
import 'features/capacity/data/http_capacity_api_client.dart';
import 'features/connected_drives/application/backend_drive_account_service.dart';
import 'features/connected_drives/application/drive_accounts_controller.dart';
import 'features/connected_drives/data/http_backend_drive_api_client.dart';
import 'features/file_explorer/application/drive_file_service.dart';
import 'features/file_explorer/application/file_explorer_controller.dart';
import 'features/file_explorer/data/http_backend_file_api_client.dart';
import 'features/guest_links/application/guest_links_controller.dart';
import 'features/guest_links/data/http_guest_link_api_client.dart';
import 'features/sharing/application/sharing_controller.dart';
import 'features/sharing/data/http_sharing_api_client.dart';
import 'features/trash/application/trash_controller.dart';
import 'features/trash/data/http_trash_api_client.dart';
import 'platform/credential_storage/credential_store.dart';
import 'platform/file_access/file_dialog_service.dart';
import 'platform/oauth_callback/browser_launcher.dart';
import 'platform/storage_paths/app_storage_paths.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    const storagePaths = AppStoragePaths();
    final userBackendConfigPath = await storagePaths.getUserBackendConfigPath();
    final userThemeConfigPath = await storagePaths.getUserThemeConfigPath();
    final themeController = ThemeController(storagePath: userThemeConfigPath);
    await themeController.loadSavedTheme();

    final credentialStore = CredentialStore.createDefault();
    final backendConfig = await const BackendConfigLoader().load(
      userConfigPath: userBackendConfigPath,
    );

    final authApiClient = HttpAuthApiClient(baseUri: backendConfig.baseUri);
    final sessionStore = SecureSessionStore(credentialStore);
    final authService = AuthService(
      apiClient: authApiClient,
      sessionStore: sessionStore,
    );
    final authController = AuthController(authService);

    const browserLauncher = SystemBrowserLauncher();
    final backendDriveApi = HttpBackendDriveApiClient(
      baseUri: backendConfig.baseUri,
    );
    final backendDriveService = BackendDriveAccountService(
      apiClient: backendDriveApi,
      browserLauncher: browserLauncher,
    );

    final accountsController = DriveAccountsController(
      null,
      backendService: backendDriveService,
      accessTokenProvider: () => authController.activeAccessToken,
      onSessionExpired: () => authController.logout(),
    );

    final backendFileApi = HttpBackendFileApiClient(
      baseUri: backendConfig.baseUri,
    );
    final fileService = DriveFileService(
      backendApiClient: backendFileApi,
      accessTokenProvider: () => authController.activeAccessToken,
    );
    final fileExplorerController = FileExplorerController(
      fileService: fileService,
      accountsController: accountsController,
      fileDialogService: const NativeFileDialogService(),
    );

    final sharingApiClient = HttpSharingApiClient(
      baseUri: backendConfig.baseUri,
    );
    final sharingController = SharingController(
      sharingApiClient: sharingApiClient,
      accessTokenProvider: () => authController.activeAccessToken,
      backendFileApiClient: backendFileApi,
      fileDialogService: const NativeFileDialogService(),
    );

    final capacityApiClient = HttpCapacityApiClient(
      baseUri: backendConfig.baseUri,
    );
    final capacityController = CapacityController(
      apiClient: capacityApiClient,
      accessTokenProvider: () => authController.activeAccessToken,
    );

    final activityApiClient = HttpActivityApiClient(
      baseUri: backendConfig.baseUri,
    );
    final activityController = ActivityController(
      apiClient: activityApiClient,
      accessTokenProvider: () => authController.activeAccessToken,
    );

    final guestLinkApiClient = HttpGuestLinkApiClient(
      baseUri: backendConfig.baseUri,
    );
    final guestLinksController = GuestLinksController(
      apiClient: guestLinkApiClient,
      accessTokenProvider: () => authController.activeAccessToken,
      onSessionExpired: () => authController.logout(),
      credentialStore: credentialStore,
    );

    final trashApiClient = HttpTrashApiClient(
      baseUri: backendConfig.baseUri,
    );
    final trashController = TrashController(
      apiClient: trashApiClient,
      accountsController: accountsController,
      accessTokenProvider: () => authController.activeAccessToken,
      onItemRestored: () {
        unawaited(fileExplorerController.loadCurrentView());
      },
    );

    runApp(
      MultiDriveApp(
        controller: accountsController,
        fileExplorerController: fileExplorerController,
        sharingController: sharingController,
        guestLinksController: guestLinksController,
        capacityController: capacityController,
        activityController: activityController,
        trashController: trashController,
        authController: authController,
        themeController: themeController,
        initialSection: AppNavigationSection.fileExplorer,
        onAuthenticated: () {
          unawaited(accountsController.initialize());
          unawaited(sharingController.loadInvitations());
        },
        onUnauthenticated: () {
          accountsController.resetForLoggedOutUser();
          fileExplorerController.resetForLoggedOutUser();
          sharingController.resetForLoggedOutUser();
          guestLinksController.resetForLoggedOutUser();
          capacityController.resetForLoggedOutUser();
          activityController.resetForLoggedOutUser();
          trashController.resetForLoggedOutUser();
        },
      ),
    );
    // Validate any persisted session in Windows Credential Manager without blocking first frame.
    unawaited(authController.restoreSession());
  } on MultiDriveException catch (e) {
    runApp(StartupErrorApp(message: e.userMessage));
  } catch (e) {
    runApp(
      StartupErrorApp(
        message: 'Terjadi kesalahan saat inisialisasi aplikasi ($e).',
      ),
    );
  }
}
