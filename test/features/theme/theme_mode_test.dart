import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multidrive/app/app.dart';
import 'package:multidrive/app/app_shell.dart';
import 'package:multidrive/core/theme/app_theme.dart';
import 'package:multidrive/core/theme/theme_controller.dart';
import 'package:multidrive/features/connected_drives/application/drive_account_service.dart';
import 'package:multidrive/features/connected_drives/application/drive_accounts_controller.dart';
import 'package:multidrive/features/trash/application/trash_controller.dart';
import 'package:multidrive/features/trash/domain/trash_api_client.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_item.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_query.dart';

import '../../helpers/test_fakes.dart';

class _EmptyTrashApi implements TrashApiClient {
  @override
  Future<String> deleteItemPermanently({
    required String accessToken,
    required String itemId,
  }) async =>
      'ok';

  @override
  Future<String> emptyTrash({
    required String accessToken,
    String? driveId,
  }) async =>
      'ok';

  @override
  Future<AggregatedFileListResult> listTrashedItems({
    required String accessToken,
    String? driveId,
    String? searchQuery,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  }) async =>
      const AggregatedFileListResult(
        items: <DriveFileItem>[],
        nextPageTokensByDriveId: <String, String>{},
        accountFailures: <AccountListingFailure>[],
      );

  @override
  Future<DriveFileItem> restoreItem({
    required String accessToken,
    required String itemId,
  }) async {
    throw UnimplementedError();
  }
}

void main() {
  test('ThemeController persists and reloads light, dark, and system modes', () async {
    final tempDir = await Directory.systemTemp.createTemp('multidrive_theme_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
    final prefPath = '${tempDir.path}/theme_preference.json';

    final ctrl = ThemeController(storagePath: prefPath);
    addTearDown(ctrl.dispose);
    expect(ctrl.themeMode, ThemeMode.system);

    await ctrl.setThemeMode(ThemeMode.dark);
    expect(ctrl.themeMode, ThemeMode.dark);

    final reloaded = ThemeController(storagePath: prefPath);
    addTearDown(reloaded.dispose);
    await reloaded.loadSavedTheme();
    expect(reloaded.themeMode, ThemeMode.dark);

    await reloaded.setThemeMode(ThemeMode.system);
    final reloadedSystem = ThemeController(storagePath: prefPath);
    addTearDown(reloadedSystem.dispose);
    await reloadedSystem.loadSavedTheme();
    expect(reloadedSystem.themeMode, ThemeMode.system);
  });

  testWidgets('Icon-only theme dropdown sits left of refresh button and switches Terang, Gelap, Ikuti Sistem',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      AppColors.setDarkMode(false);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final accountsCtrl = DriveAccountsController(
      DriveAccountService(
        repository: InMemoryDriveAccountRepository(),
        credentialStore: InMemoryCredentialStore(),
        googleProviderClient: FakeGoogleDriveProviderClient(),
      ),
    );
    addTearDown(accountsCtrl.dispose);
    await accountsCtrl.initialize();

    final trashCtrl = TrashController(
      apiClient: _EmptyTrashApi(),
      accountsController: accountsCtrl,
      accessTokenProvider: () => 'tok-theme',
    );
    addTearDown(trashCtrl.dispose);

    final themeCtrl = ThemeController();
    addTearDown(themeCtrl.dispose);

    await tester.pumpWidget(
      MultiDriveApp(
        controller: accountsCtrl,
        trashController: trashCtrl,
        themeController: themeCtrl,
        initialSection: AppNavigationSection.trash,
      ),
    );
    await tester.pumpAndSettle();

    final themeButtonFinder = find.byKey(const Key('theme_mode_dropdown_button'));
    final refreshButtonFinder = find.byKey(const Key('trash_refresh_button'));
    expect(themeButtonFinder, findsOneWidget);
    expect(refreshButtonFinder, findsOneWidget);
    expect(themeCtrl.themeMode, ThemeMode.system);
    expect(find.byIcon(Icons.brightness_auto_outlined), findsOneWidget);

    // Icon-only theme dropdown sits to the left of the Refresh button
    expect(
      tester.getTopLeft(themeButtonFinder).dx,
      lessThan(tester.getTopLeft(refreshButtonFinder).dx),
    );

    // Open dropdown and verify Indonesian labels
    await tester.tap(themeButtonFinder);
    await tester.pumpAndSettle();
    expect(find.text('Terang'), findsOneWidget);
    expect(find.text('Gelap'), findsOneWidget);
    expect(find.text('Ikuti Sistem'), findsOneWidget);

    // Switch to Gelap (Dark Mode)
    await tester.tap(find.text('Gelap'));
    await tester.pumpAndSettle();
    expect(themeCtrl.themeMode, ThemeMode.dark);
    expect(AppColors.isDark, isTrue);

    // Switch to Ikuti Sistem
    await tester.tap(themeButtonFinder);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ikuti Sistem'));
    await tester.pumpAndSettle();
    expect(themeCtrl.themeMode, ThemeMode.system);

    // Switch back to Terang (Light Mode)
    await tester.tap(themeButtonFinder);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Terang'));
    await tester.pumpAndSettle();
    expect(themeCtrl.themeMode, ThemeMode.light);
    expect(AppColors.isDark, isFalse);
  });
}
