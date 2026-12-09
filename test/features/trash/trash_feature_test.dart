import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multidrive/app/app_shell.dart';
import 'package:multidrive/features/activity/application/activity_controller.dart';
import 'package:multidrive/features/activity/domain/activity_api_client.dart';
import 'package:multidrive/features/activity/domain/activity_models.dart';
import 'package:multidrive/features/connected_drives/application/drive_account_service.dart';
import 'package:multidrive/features/connected_drives/application/drive_accounts_controller.dart';
import 'package:multidrive/features/connected_drives/domain/drive_account.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_item.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_query.dart';
import 'package:multidrive/features/trash/application/trash_controller.dart';
import 'package:multidrive/features/trash/domain/trash_api_client.dart';
import 'package:multidrive/features/trash/presentation/trash_screen.dart';

import '../../helpers/test_fakes.dart';

class _FakeTrashApiClient implements TrashApiClient {
  _FakeTrashApiClient(List<DriveFileItem> initialItems)
      : items = List<DriveFileItem>.from(initialItems);

  final List<DriveFileItem> items;
  int emptyCalls = 0;

  @override
  Future<AggregatedFileListResult> listTrashedItems({
    required String accessToken,
    String? driveId,
    String? searchQuery,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  }) async {
    final filtered = items.where((item) {
      if (driveId != null && driveId.isNotEmpty && item.driveId != driveId) {
        return false;
      }
      if (searchQuery != null &&
          searchQuery.trim().isNotEmpty &&
          !item.name.toLowerCase().contains(searchQuery.trim().toLowerCase())) {
        return false;
      }
      return true;
    }).toList(growable: false);

    return AggregatedFileListResult(
      items: filtered,
      nextPageTokensByDriveId: const <String, String>{},
      accountFailures: const <AccountListingFailure>[],
    );
  }

  @override
  Future<DriveFileItem> restoreItem({
    required String accessToken,
    required String itemId,
  }) async {
    final idx = items.indexWhere((e) => e.itemId == itemId);
    final found = items.removeAt(idx);
    return DriveFileItem(
      itemId: found.itemId,
      driveId: found.driveId,
      accountEmail: found.accountEmail,
      fileId: found.fileId,
      name: found.name,
      mimeType: found.mimeType,
      sizeBytes: found.sizeBytes,
      modifiedTime: found.modifiedTime,
      trashed: false,
    );
  }

  @override
  Future<String> deleteItemPermanently({
    required String accessToken,
    required String itemId,
  }) async {
    final idx = items.indexWhere((e) => e.itemId == itemId);
    final found = items.removeAt(idx);
    return '${found.isFolder ? 'Folder' : 'File'} "${found.name}" berhasil dihapus secara permanen.';
  }

  @override
  Future<String> emptyTrash({
    required String accessToken,
    String? driveId,
  }) async {
    emptyCalls++;
    if (driveId != null && driveId.isNotEmpty) {
      items.removeWhere((e) => e.driveId == driveId);
    } else {
      items.clear();
    }
    return 'Sampah Google Drive berhasil dikosongkan.';
  }
}

class _FakeActivityApiClient implements ActivityApiClient {
  @override
  Future<ActivityPageResult> listActivities({
    required String accessToken,
    int limit = 25,
    int offset = 0,
    String? activityType,
    String? category,
    DateTime? dateFrom,
    DateTime? dateTo,
  }) async {
    return const ActivityPageResult(
      items: <ActivityLogItem>[],
      total: 0,
      limit: 25,
      offset: 0,
      hasMore: false,
    );
  }
}

Future<DriveAccountsController> _createAccountsController() async {
  final repo = InMemoryDriveAccountRepository();
  final now = DateTime.now().toUtc();
  await repo.insert(
    DriveAccount(
      driveId: 'drive-1',
      provider: DriveProvider.googleDrive,
      providerAccountId: 'sub-1',
      accountEmail: 'utama@gmail.com',
      displayName: 'Akun Utama',
      credentialRef: 'cred-1',
      connectionStatus: DriveConnectionStatus.connected,
      connectedAt: now,
      createdAt: now,
      updatedAt: now,
    ),
  );
  await repo.insert(
    DriveAccount(
      driveId: 'drive-2',
      provider: DriveProvider.googleDrive,
      providerAccountId: 'sub-2',
      accountEmail: 'kuliah@gmail.com',
      displayName: 'Akun Kuliah',
      credentialRef: 'cred-2',
      connectionStatus: DriveConnectionStatus.connected,
      connectedAt: now,
      createdAt: now,
      updatedAt: now,
    ),
  );

  final service = DriveAccountService(
    repository: repo,
    credentialStore: InMemoryCredentialStore(),
    googleProviderClient: FakeGoogleDriveProviderClient(),
  );
  final controller = DriveAccountsController(service);
  await controller.initialize();
  return controller;
}

List<DriveFileItem> _sampleTrashedItems() {
  final deletedAt = DateTime.utc(2026, 9, 20, 14, 30);
  return <DriveFileItem>[
    DriveFileItem(
      itemId: 'item-folder-1',
      driveId: 'drive-1',
      accountEmail: 'utama@gmail.com',
      fileId: 'prov-folder-1',
      name: 'Arsip Lama',
      mimeType: DriveFileItem.folderMimeType,
      modifiedTime: deletedAt,
      trashedTime: deletedAt,
      trashed: true,
    ),
    DriveFileItem(
      itemId: 'item-file-1',
      driveId: 'drive-1',
      accountEmail: 'utama@gmail.com',
      fileId: 'prov-file-1',
      name: 'Laporan_Revisi.pdf',
      mimeType: 'application/pdf',
      sizeBytes: 204800,
      modifiedTime: deletedAt,
      trashedTime: deletedAt,
      trashed: true,
    ),
    DriveFileItem(
      itemId: 'item-file-2',
      driveId: 'drive-2',
      accountEmail: 'kuliah@gmail.com',
      fileId: 'prov-file-2',
      name: 'Slide_Presentasi.pptx',
      mimeType:
          'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      sizeBytes: 512000,
      modifiedTime: deletedAt,
      trashedTime: deletedAt,
      trashed: true,
    ),
  ];
}

void main() {
  test('TrashController loads, filters, searches, restores, deletes, and empties trash', () async {
    final accountsCtrl = await _createAccountsController();
    addTearDown(accountsCtrl.dispose);

    final fakeApi = _FakeTrashApiClient(_sampleTrashedItems());
    var restoredCallbacks = 0;
    final ctrl = TrashController(
      apiClient: fakeApi,
      accountsController: accountsCtrl,
      accessTokenProvider: () => 'tok-trash',
      onItemRestored: () => restoredCallbacks++,
    );
    addTearDown(ctrl.dispose);

    await ctrl.loadTrash();
    expect(ctrl.items.length, 3);

    await ctrl.selectAccountFilter('drive-2');
    expect(ctrl.items.map((e) => e.name), <String>['Slide_Presentasi.pptx']);

    await ctrl.selectAccountFilter(null);
    await ctrl.search('Laporan');
    expect(ctrl.items.map((e) => e.name), <String>['Laporan_Revisi.pdf']);

    await ctrl.clearSearch();
    expect(ctrl.items.length, 3);

    final restoreOk = await ctrl.restoreItem(ctrl.items.first);
    expect(restoreOk, isTrue);
    expect(restoredCallbacks, 1);
    expect(ctrl.items.length, 2);

    final deleteOk = await ctrl.deleteItemPermanently(ctrl.items.first);
    expect(deleteOk, isTrue);
    expect(ctrl.items.length, 1);

    final emptyOk = await ctrl.emptyTrash();
    expect(emptyOk, isTrue);
    expect(fakeApi.emptyCalls, 1);
    expect(ctrl.items, isEmpty);

    ctrl.resetForLoggedOutUser();
    expect(ctrl.items, isEmpty);
    expect(ctrl.hasLoadedOnce, isFalse);
  });

  testWidgets('Sidebar shows Sampah below Riwayat Aktivitas and TrashScreen supports restore, delete, and empty',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final accountsCtrl = await _createAccountsController();
    addTearDown(accountsCtrl.dispose);

    final activityCtrl = ActivityController(
      apiClient: _FakeActivityApiClient(),
      accessTokenProvider: () => 'tok-trash',
    );
    addTearDown(activityCtrl.dispose);

    final fakeApi = _FakeTrashApiClient(_sampleTrashedItems());
    final trashCtrl = TrashController(
      apiClient: fakeApi,
      accountsController: accountsCtrl,
      accessTokenProvider: () => 'tok-trash',
    );
    addTearDown(trashCtrl.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: AppShell(
          accountsController: accountsCtrl,
          activityController: activityCtrl,
          trashController: trashCtrl,
          initialSection: AppNavigationSection.driveAccounts,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify "Sampah" is positioned directly below "Riwayat Aktivitas" in sidebar.
    final activityFinder = find.text('Riwayat Aktivitas');
    final trashNavFinder = find.text('Sampah');
    expect(activityFinder, findsOneWidget);
    expect(trashNavFinder, findsOneWidget);
    expect(
      tester.getTopLeft(trashNavFinder).dy,
      greaterThan(tester.getTopLeft(activityFinder).dy),
    );

    // Navigate to Sampah page
    await tester.tap(trashNavFinder);
    await tester.pumpAndSettle();

    expect(find.byType(TrashScreen), findsOneWidget);
    expect(find.byTooltip('Segarkan'), findsOneWidget);
    expect(find.text('Arsip Lama'), findsOneWidget);
    expect(find.text('Laporan_Revisi.pdf'), findsOneWidget);
    expect(find.text('Slide_Presentasi.pptx'), findsOneWidget);

    // Restore first item
    await tester.tap(
      find.byKey(const Key('trash_restore_drive-1::prov-folder-1')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Arsip Lama'), findsNothing);
    expect(
      find.text('Folder "Arsip Lama" berhasil dipulihkan dari Sampah.'),
      findsOneWidget,
    );

    // Permanently delete second item (with confirmation dialog)
    await tester.tap(
      find.byKey(const Key('trash_delete_forever_drive-1::prov-file-1')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Hapus permanen?'), findsOneWidget);
    await tester.tap(find.byKey(const Key('trash_delete_confirm_button')));
    await tester.pumpAndSettle();
    expect(find.text('Laporan_Revisi.pdf'), findsNothing);

    // Empty trash (with confirmation dialog)
    await tester.tap(find.byKey(const Key('empty_trash_button')));
    await tester.pumpAndSettle();
    expect(find.text('Kosongkan Sampah?'), findsOneWidget);
    await tester.tap(find.byKey(const Key('empty_trash_confirm_button')));
    await tester.pumpAndSettle();
    expect(find.text('Sampah kosong'), findsOneWidget);
  });
}
