import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multidrive/app/app.dart';
import 'package:multidrive/app/app_shell.dart';
import 'package:multidrive/core/errors/app_exceptions.dart';
import 'package:multidrive/core/theme/app_theme.dart';
import 'package:multidrive/features/activity/application/activity_controller.dart';
import 'package:multidrive/features/activity/domain/activity_api_client.dart';
import 'package:multidrive/features/activity/domain/activity_models.dart';
import 'package:multidrive/features/auth/application/auth_controller.dart';
import 'package:multidrive/features/auth/application/auth_service.dart';
import 'package:multidrive/features/auth/data/secure_session_store.dart';
import 'package:multidrive/features/auth/domain/auth_repository.dart';
import 'package:multidrive/features/auth/domain/auth_user.dart';
import 'package:multidrive/features/capacity/application/capacity_controller.dart';
import 'package:multidrive/features/capacity/domain/capacity_api_client.dart';
import 'package:multidrive/features/capacity/domain/capacity_models.dart';
import 'package:multidrive/features/connected_drives/application/backend_drive_account_service.dart';
import 'package:multidrive/features/connected_drives/application/drive_accounts_controller.dart';
import 'package:multidrive/features/connected_drives/domain/backend_drive_api_client.dart';
import 'package:multidrive/features/connected_drives/domain/drive_account.dart';
import 'package:multidrive/features/file_explorer/application/drive_file_service.dart';
import 'package:multidrive/features/file_explorer/application/file_explorer_controller.dart';
import 'package:multidrive/features/file_explorer/domain/backend_file_api_client.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_item.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_query.dart';
import 'package:multidrive/features/file_explorer/domain/file_transfer_state.dart';
import 'package:multidrive/features/guest_links/application/guest_links_controller.dart';
import 'package:multidrive/features/guest_links/domain/guest_link_api_client.dart';
import 'package:multidrive/features/guest_links/domain/guest_link_models.dart';
import 'package:multidrive/features/sharing/application/sharing_controller.dart';
import 'package:multidrive/features/sharing/domain/sharing_api_client.dart';
import 'package:multidrive/features/sharing/domain/sharing_models.dart';
import 'package:multidrive/platform/file_access/file_dialog_service.dart';
import 'package:multidrive/platform/oauth_callback/browser_launcher.dart';

import '../../helpers/test_fakes.dart';

class _FakeAuthApi implements AuthApiClient {
  @override
  Future<AuthSession> login({
    required String email,
    required String password,
    String? clientInfo,
  }) async {
    throw const AuthCredentialsException('Email atau password salah.');
  }

  @override
  Future<AuthSession> register({
    required String nama,
    required String email,
    required String password,
    required String konfirmasiPassword,
    String? clientInfo,
  }) async =>
      throw UnimplementedError();

  @override
  Future<AuthSession> validateSession({required String accessToken}) async =>
      AuthSession(
        accessToken: accessToken,
        expiresAt: DateTime.now().toUtc().add(const Duration(days: 7)),
        user: AuthUser(
          userId: 'u-1',
          nama: 'Jonathan Christian',
          email: 'jonathan@multidrive.app',
          createdAt: DateTime.utc(2026, 11, 1),
        ),
      );

  @override
  Future<void> logout({required String accessToken}) async {}

  @override
  Future<void> syncDriveMetadata({
    required String accessToken,
    required String provider,
    required String remoteAccountId,
    String? accountEmail,
    int? kapasitasTotal,
    int? kapasitasTerpakai,
  }) async {}
}

class _FakeDriveApi implements MultiProviderDriveApiClient {
  final List<DriveAccount> drives = <DriveAccount>[
    DriveAccount(
      driveId: 'd-gdrive',
      provider: DriveProvider.googleDrive,
      providerAccountId: 'sub-g',
      accountEmail: 'jonathan@gmail.com',
      credentialRef: '',
      connectionStatus: DriveConnectionStatus.connected,
      connectedAt: DateTime.utc(2026, 11, 1),
      createdAt: DateTime.utc(2026, 11, 1),
      updatedAt: DateTime.utc(2026, 11, 1),
      kapasitasTotal: 15000000000,
      kapasitasTerpakai: 12000000000,
      isBackendManaged: true,
    ),
    DriveAccount(
      driveId: 'd-dropbox',
      provider: DriveProvider.dropbox,
      providerAccountId: 'sub-d',
      accountEmail: 'jonathan@mail.com',
      credentialRef: '',
      connectionStatus: DriveConnectionStatus.connected,
      connectedAt: DateTime.utc(2026, 11, 2),
      createdAt: DateTime.utc(2026, 11, 2),
      updatedAt: DateTime.utc(2026, 11, 2),
      kapasitasTotal: 2000000000,
      kapasitasTerpakai: 1200000000,
      isBackendManaged: true,
    ),
    DriveAccount(
      driveId: 'd-onedrive',
      provider: DriveProvider.oneDrive,
      providerAccountId: 'sub-o',
      accountEmail: 'jonathan@outlook.com',
      credentialRef: '',
      connectionStatus: DriveConnectionStatus.needsAuth,
      connectedAt: DateTime.utc(2026, 11, 3),
      createdAt: DateTime.utc(2026, 11, 3),
      updatedAt: DateTime.utc(2026, 11, 3),
      kapasitasTotal: 5000000000,
      kapasitasTerpakai: 4000000000,
      lastErrorMessage: 'Token OAuth perlu otorisasi ulang.',
      isBackendManaged: true,
    ),
  ];

  @override
  Future<List<BackendProviderStatus>> listProviders({
    required String accessToken,
  }) async =>
      const <BackendProviderStatus>[
        BackendProviderStatus(
          provider: DriveProvider.googleDrive,
          displayName: 'Google Drive',
          configured: true,
        ),
        BackendProviderStatus(
          provider: DriveProvider.oneDrive,
          displayName: 'Microsoft OneDrive',
          configured: true,
        ),
        BackendProviderStatus(
          provider: DriveProvider.dropbox,
          displayName: 'Dropbox',
          configured: true,
        ),
      ];

  @override
  Future<BackendGoogleOAuthStatus> getGoogleOAuthStatus({
    required String accessToken,
  }) async =>
      const BackendGoogleOAuthStatus(configured: true);

  @override
  Future<List<DriveAccount>> listDrives({required String accessToken}) async =>
      drives;

  @override
  Future<DriveAccount> getDrive({
    required String accessToken,
    required String driveId,
  }) async =>
      drives.firstWhere((d) => d.driveId == driveId);

  @override
  Future<BackendOAuthStartResult> startProviderConnect({
    required String accessToken,
    required DriveProvider provider,
    required String redirectUri,
    String? loginHint,
  }) =>
      throw UnimplementedError();

  @override
  Future<BackendConnectResult> completeProviderCallback({
    required String accessToken,
    required DriveProvider provider,
    required String state,
    String? code,
    String? error,
  }) =>
      throw UnimplementedError();

  @override
  Future<BackendOAuthStartResult> startGoogleConnect({
    required String accessToken,
    required String redirectUri,
    String? loginHint,
  }) =>
      throw UnimplementedError();

  @override
  Future<BackendConnectResult> completeGoogleCallback({
    required String accessToken,
    required String state,
    String? code,
    String? error,
  }) =>
      throw UnimplementedError();

  @override
  Future<BackendOAuthStartResult> startGoogleReauthorize({
    required String accessToken,
    required String driveId,
    required String redirectUri,
  }) =>
      throw UnimplementedError();

  @override
  Future<DriveAccount> verifyDrive({
    required String accessToken,
    required String driveId,
  }) async =>
      getDrive(accessToken: accessToken, driveId: driveId);

  @override
  Future<String> disconnectDrive({
    required String accessToken,
    required String driveId,
  }) async =>
      'Terputus';
}

class _NoopBrowser implements BrowserLauncher {
  @override
  Future<void> launchExternalUrl(Uri uri) async {}
}

class _FakeBackendFileApi implements BackendFileApiClient {
  @override
  Future<AggregatedFileListResult> listItems({
    required String accessToken,
    String? driveId,
    String? parentItemId,
    String? parentProviderId,
    bool sharedWithMe = false,
    bool foldersOnly = false,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  }) async =>
      AggregatedFileListResult(
        nextPageTokensByDriveId: const <String, String>{},
        items: <DriveFileItem>[
          DriveFileItem(
            itemId: 'item-pdf-1',
            driveId: 'd-gdrive',
            provider: DriveProvider.googleDrive,
            accountEmail: 'jonathan@gmail.com',
            fileId: 'g-pdf-1',
            name: 'Tugas RPL.pdf',
            mimeType: 'application/pdf',
            sizeBytes: 4404019,
            modifiedTime: DateTime.utc(2026, 12, 1, 9, 10),
            isPrivate: true,
            ownedByMe: true,
            capabilities: const DriveFileCapabilities(
              canDownload: true,
              canRename: true,
              canMoveItemWithinDrive: true,
              canTrash: true,
            ),
          ),
          DriveFileItem(
            itemId: 'item-dir-1',
            driveId: 'd-dropbox',
            provider: DriveProvider.dropbox,
            accountEmail: 'jonathan@mail.com',
            fileId: 'dbx-dir-1',
            name: 'Proyek Akhir',
            mimeType: DriveFileItem.folderMimeType,
            modifiedTime: DateTime.utc(2026, 11, 30, 14, 0),
            shared: true,
            isPrivate: false,
            ownedByMe: true,
            capabilities: const DriveFileCapabilities(
              canRename: true,
              canMoveItemWithinDrive: true,
              canTrash: true,
              canAddChildren: true,
            ),
          ),
        ],
      );

  @override
  Future<AggregatedFileListResult> searchItems({
    required String accessToken,
    required String query,
    String? driveId,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  }) async =>
      listItems(accessToken: accessToken, driveId: driveId);

  @override
  Future<List<FolderBreadcrumb>> getBreadcrumbs({
    required String accessToken,
    required String itemId,
  }) async =>
      const <FolderBreadcrumb>[];

  @override
  Future<DriveFileItem> createFolder({
    required String accessToken,
    String? driveId,
    required String name,
    String? parentItemId,
    String? parentProviderId,
  }) =>
      throw UnimplementedError();

  @override
  Future<DriveFileItem> uploadFile({
    required String accessToken,
    String? driveId,
    required File localFile,
    required String fileName,
    required String mimeType,
    String? parentItemId,
    String? parentProviderId,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> downloadItem({
    required String accessToken,
    required String itemId,
    required File destinationFile,
    String? exportMimeType,
    int? expectedSizeBytes,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) =>
      throw UnimplementedError();

  @override
  Future<DriveFileItem> renameItem({
    required String accessToken,
    required String itemId,
    required String newName,
  }) =>
      throw UnimplementedError();

  @override
  Future<DriveFileItem> moveItem({
    required String accessToken,
    required String itemId,
    String? destinationParentItemId,
    String? destinationParentProviderId,
  }) =>
      throw UnimplementedError();

  @override
  Future<String> trashItem({
    required String accessToken,
    required String itemId,
  }) =>
      throw UnimplementedError();
}

class _FakeSharingApi implements SharingApiClient {
  @override
  Future<ItemShareStatus> getItemShareStatus({
    required String accessToken,
    required String itemId,
  }) async =>
      ItemShareStatus(
        itemId: itemId,
        namaItem: 'Tugas RPL.pdf',
        tipeItem: 'file',
        isPrivate: true,
        activeShare: null,
      );

  @override
  Future<ItemShareStatus> updateItemSharingStatus({
    required String accessToken,
    required String itemId,
    required bool isPrivate,
  }) async =>
      ItemShareStatus(
        itemId: itemId,
        namaItem: 'Tugas RPL.pdf',
        tipeItem: 'file',
        isPrivate: isPrivate,
        activeShare: null,
      );

  @override
  Future<ItemShareSummary> createShare({
    required String accessToken,
    required String itemId,
    String? recipientEmail,
    List<SharePermission> permissions = const <SharePermission>[
      SharePermission.view,
    ],
  }) =>
      throw UnimplementedError();

  @override
  Future<String> revokeShare({
    required String accessToken,
    required String shareId,
  }) async =>
      'OK';

  @override
  Future<ShareMemberInfo> inviteMember({
    required String accessToken,
    required String shareId,
    required String email,
    List<SharePermission> permissions = const <SharePermission>[
      SharePermission.view,
    ],
  }) =>
      throw UnimplementedError();

  @override
  Future<ShareMemberInfo> updateMemberPermissions({
    required String accessToken,
    required String shareId,
    required String memberId,
    required List<SharePermission> permissions,
  }) =>
      throw UnimplementedError();

  @override
  Future<String> removeMember({
    required String accessToken,
    required String shareId,
    required String memberId,
  }) async =>
      'OK';

  @override
  Future<List<ReceivedInvitation>> listInvitations({
    required String accessToken,
    InvitationStatus? status,
  }) async =>
      <ReceivedInvitation>[
        ReceivedInvitation(
          memberId: 'inv-1',
          shareId: 'sh-1',
          itemId: 'it-1',
          namaItem: 'Proyek Akhir',
          tipeItem: 'folder',
          mimeType: DriveFileItem.folderMimeType,
          ownerId: 'u-2',
          ownerName: 'Rani Putri',
          ownerEmail: 'rani@email.com',
          provider: 'dropbox',
          accountEmail: 'rani@dropbox.com',
          permission: 'view,upload',
          permissions: const <SharePermission>[
            SharePermission.view,
            SharePermission.upload,
          ],
          invitationStatus: InvitationStatus.pending,
          invitedAt: DateTime.utc(2026, 11, 30),
          shareIsActive: true,
        ),
      ];

  @override
  Future<ReceivedInvitation> acceptInvitation({
    required String accessToken,
    required String memberId,
  }) =>
      throw UnimplementedError();

  @override
  Future<ReceivedInvitation> rejectInvitation({
    required String accessToken,
    required String memberId,
  }) =>
      throw UnimplementedError();

  @override
  Future<List<SharedWithMeItem>> listSharedWithMe({
    required String accessToken,
  }) async =>
      <SharedWithMeItem>[
        SharedWithMeItem(
          itemId: 'shared-1',
          shareId: 'sh-2',
          memberId: 'mem-2',
          driveId: 'd-other',
          providerItemId: 'prov-shared',
          namaItem: 'Materi Kelompok',
          tipeItem: 'folder',
          mimeType: DriveFileItem.folderMimeType,
          ownerId: 'u-2',
          ownerName: 'Rani Putri',
          ownerEmail: 'rani@email.com',
          provider: 'google_drive',
          accountEmail: 'rani@gmail.com',
          sharedAt: DateTime.utc(2026, 11, 29),
          acceptedAt: DateTime.utc(2026, 11, 29),
          permission: 'view,delete',
          permissions: const <SharePermission>[
            SharePermission.view,
            SharePermission.delete,
          ],
          capabilities: const DriveFileCapabilities(),
        ),
      ];
}

class _FakeGuestLinkApi implements GuestLinkApiClient {
  final List<GuestLinkSummary> stored = <GuestLinkSummary>[];

  @override
  Future<CreatedGuestLink> createGuestLink({
    required String accessToken,
    required String itemId,
    required int maxClaims,
  }) async {
    final link = CreatedGuestLink(
      linkId: 'gl-1',
      itemId: itemId,
      namaItem: 'Tugas RPL.pdf',
      tipeItem: 'file',
      accountEmail: 'jonathan@gmail.com',
      batasUnduhan: maxClaims,
      jumlahUnduhan: 0,
      remainingClaims: maxClaims,
      isActive: true,
      status: GuestLinkStatus.active,
      createdAt: DateTime.utc(2026, 12, 1),
      totalDownloadEvents: 0,
      publicUrl: 'https://multidrive.app/guest/x7Kq2',
    );
    stored.insert(0, link);
    return link;
  }

  @override
  Future<List<GuestLinkSummary>> listGuestLinks({
    required String accessToken,
    String? itemId,
  }) async =>
      List<GuestLinkSummary>.from(stored);

  @override
  Future<GuestClaimLogPage> listLinkLogs({
    required String accessToken,
    required String linkId,
    int limit = 25,
    int offset = 0,
  }) async =>
      throw UnimplementedError();

  @override
  Future<GuestLinkSummary> revokeGuestLink({
    required String accessToken,
    required String linkId,
  }) async {
    stored.removeWhere((e) => e.linkId == linkId);
    return GuestLinkSummary(
      linkId: linkId,
      itemId: 'item-pdf-1',
      namaItem: 'Tugas RPL.pdf',
      tipeItem: 'file',
      accountEmail: 'jonathan@gmail.com',
      batasUnduhan: 5,
      jumlahUnduhan: 0,
      remainingClaims: 5,
      isActive: false,
      status: GuestLinkStatus.revoked,
      createdAt: DateTime.utc(2026, 12, 1),
      totalDownloadEvents: 0,
    );
  }
}

class _FakeCapacityApi implements CapacityApiClient {
  @override
  Future<CapacityDashboardData> getCapacityDashboard({
    required String accessToken,
    bool refresh = false,
  }) async =>
      CapacityDashboardData(
        staleAfterSeconds: 900,
        generatedAt: DateTime.utc(2026, 12, 1),
        summary: const CapacityInformationalSummary(
          totalDrives: 3,
          drivesWithKnownQuota: 3,
          sumKnownTotalBytes: 22000000000,
          sumKnownUsedBytes: 17200000000,
          sumKnownAvailableBytes: 4800000000,
          disclaimer: 'Ringkasan informasional tanpa penggabungan kuota fisik.',
        ),
        drives: <DriveCapacityItem>[
          DriveCapacityItem(
            driveId: 'd-gdrive',
            provider: 'google_drive',
            providerLabel: 'Google Drive',
            accountEmail: 'jonathan@gmail.com',
            connectionStatus: 'connected',
            quotaStatus: DriveQuotaStatus.fresh,
            isStale: false,
            totalBytes: 15000000000,
            usedBytes: 12000000000,
            availableBytes: 3000000000,
            usagePercent: 80.0,
            quotaRefreshedAt: DateTime.utc(2026, 12, 1),
          ),
        ],
      );

  @override
  Future<DriveCapacityItem> refreshDriveCapacity({
    required String accessToken,
    required String driveId,
  }) =>
      throw UnimplementedError();
}

class _FakeActivityApi implements ActivityApiClient {
  String? lastCategory;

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
    lastCategory = category;
    return ActivityPageResult(
      total: 1,
      limit: limit,
      offset: offset,
      hasMore: false,
      items: <ActivityLogItem>[
        ActivityLogItem(
          activityId: 'act-1',
          aktivitas: 'file_uploaded',
          category: 'file',
          description: 'Mengunggah Tugas RPL.pdf',
          actorUserId: 'u-1',
          actorName: 'Jonathan',
          isSelfActor: true,
          itemName: 'Tugas RPL.pdf',
          itemType: 'file',
          accountEmail: 'jonathan@gmail.com',
          activityAt: DateTime.utc(2026, 12, 1, 9, 10),
        ),
      ],
    );
  }
}

class _NoopFileDialog implements FileDialogService {
  @override
  Future<PickedLocalFile?> pickFileToUpload() async => null;

  @override
  Future<String?> pickSavePath({
    required String suggestedName,
    String? requiredExtension,
    String? typeLabel,
  }) async =>
      null;
}

void main() {
  testWidgets(
    'Milestone 9 prototype UI renders shell, summary cards, slide-over drawer, inline invitations, and activity pills without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      String? copiedUrl;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedUrl = (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final credStore = InMemoryCredentialStore();
      final sessionStore = SecureSessionStore(credStore);
      await sessionStore.save(
        StoredSessionCredential(
          accessToken: 'tok-m9',
          expiresAt: DateTime.now().toUtc().add(const Duration(days: 7)),
        ),
      );

      final authCtrl = AuthController(
        AuthService(apiClient: _FakeAuthApi(), sessionStore: sessionStore),
      );
      addTearDown(authCtrl.dispose);

      final driveCtrl = DriveAccountsController(
        null,
        backendService: BackendDriveAccountService(
          apiClient: _FakeDriveApi(),
          browserLauncher: _NoopBrowser(),
        ),
        accessTokenProvider: () => 'tok-m9',
      );
      addTearDown(driveCtrl.dispose);

      final fileCtrl = FileExplorerController(
        fileService: DriveFileService(
          backendApiClient: _FakeBackendFileApi(),
          accessTokenProvider: () => 'tok-m9',
        ),
        accountsController: driveCtrl,
        fileDialogService: _NoopFileDialog(),
      );
      addTearDown(fileCtrl.dispose);

      final sharingCtrl = SharingController(
        sharingApiClient: _FakeSharingApi(),
        accessTokenProvider: () => 'tok-m9',
      );
      addTearDown(sharingCtrl.dispose);

      final guestCtrl = GuestLinksController(
        apiClient: _FakeGuestLinkApi(),
        accessTokenProvider: () => 'tok-m9',
      );
      addTearDown(guestCtrl.dispose);

      final capacityCtrl = CapacityController(
        apiClient: _FakeCapacityApi(),
        accessTokenProvider: () => 'tok-m9',
      );
      addTearDown(capacityCtrl.dispose);

      final activityApi = _FakeActivityApi();
      final activityCtrl = ActivityController(
        apiClient: activityApi,
        accessTokenProvider: () => 'tok-m9',
      );
      addTearDown(activityCtrl.dispose);

      await authCtrl.restoreSession();
      await driveCtrl.initialize();
      await sharingCtrl.loadInvitations();

      await tester.pumpWidget(
        MultiDriveApp(
          controller: driveCtrl,
          fileExplorerController: fileCtrl,
          sharingController: sharingCtrl,
          guestLinksController: guestCtrl,
          capacityController: capacityCtrl,
          activityController: activityCtrl,
          authController: authCtrl,
          initialSection: AppNavigationSection.fileExplorer,
        ),
      );
      await tester.pumpAndSettle();

      // Prototype shell + status bar + drive summary cards + File Saya
      expect(find.text('Multi-Drive'), findsOneWidget);
      expect(find.text('Online'), findsOneWidget);
      expect(find.text('2 drive terhubung'), findsOneWidget);
      expect(find.text('Google Drive'), findsAtLeastNWidgets(1));
      expect(find.text('Dropbox'), findsAtLeastNWidgets(1));
      expect(find.text('Tugas RPL.pdf'), findsOneWidget);

      // Click Privat pill to open slide-over Access & Link Drawer (#layar-12)
      await tester.tap(find.text('Privat').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('access_and_link_drawer')), findsOneWidget);
      expect(find.text('Akses & tautan'), findsOneWidget);

      // Create & copy Guest download link inside drawer
      await tester.tap(find.byKey(const Key('drawer_create_guest_link_button')));
      await tester.pumpAndSettle();
      expect(find.text('Tautan aktif'), findsOneWidget);
      await tester.tap(find.byKey(const Key('drawer_copy_guest_link_button')));
      await tester.pumpAndSettle();
      expect(copiedUrl, equals('https://multidrive.app/guest/x7Kq2'));

      // Close drawer
      await tester.tap(find.byKey(const Key('close_access_drawer_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('access_and_link_drawer')), findsNothing);

      // Navigate to Dibagikan kepada Saya (#layar-14)
      await tester.tap(find.text('Dibagikan kepada Saya'));
      await tester.pumpAndSettle();
      expect(find.text('Undangan (1)'), findsOneWidget);
      expect(find.text('Materi Kelompok'), findsOneWidget);
      expect(
        find.textContaining('Tombol hapus hanya muncul jika Owner'),
        findsOneWidget,
      );

      // Navigate to Akun Drive (#layar-4) & open Hubungkan akun drive picker (#layar-5)
      await tester.tap(find.text('Akun Drive'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('add_cloud_account_button')));
      await tester.pumpAndSettle();
      expect(find.text('Hubungkan akun drive'), findsOneWidget);
      expect(find.text('Lanjutkan otorisasi'), findsOneWidget);
      await tester.tap(find.text('Tutup'));
      await tester.pumpAndSettle();

      // Navigate to Riwayat Aktivitas (#layar-15) and test pill filters
      await tester.tap(find.text('Riwayat Aktivitas'));
      await tester.pumpAndSettle();
      expect(find.text('Mengunggah Tugas RPL.pdf'), findsOneWidget);
      await tester.tap(find.text('Bagikan'));
      await tester.pumpAndSettle();
      expect(activityApi.lastCategory, equals('sharing'));

      // Resize check at 1024x640 guarantees no RenderFlex overflow
      tester.view.physicalSize = const Size(1024, 640);
      await tester.pumpAndSettle();
      expect(AppTheme.lightTheme().scaffoldBackgroundColor, AppColors.canvasBg);
    },
  );
}
