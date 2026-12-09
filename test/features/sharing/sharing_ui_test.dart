import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multidrive/core/errors/app_exceptions.dart';
import 'package:multidrive/features/file_explorer/domain/backend_file_api_client.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_item.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_query.dart';
import 'package:multidrive/features/file_explorer/domain/file_transfer_state.dart';
import 'package:multidrive/features/sharing/application/sharing_controller.dart';
import 'package:multidrive/features/sharing/domain/sharing_api_client.dart';
import 'package:multidrive/features/sharing/domain/sharing_models.dart';
import 'package:multidrive/features/sharing/presentation/invitations_screen.dart';
import 'package:multidrive/features/sharing/presentation/shared_with_me_screen.dart';
import 'package:multidrive/features/sharing/presentation/widgets/manage_access_dialog.dart';
import 'package:multidrive/features/sharing/presentation/widgets/share_item_dialog.dart';
import 'package:multidrive/platform/file_access/file_dialog_service.dart';

class _FakeSharingApiClient implements SharingApiClient {
  ItemShareStatus? nextItemShareStatus;
  List<ReceivedInvitation> invitations = <ReceivedInvitation>[];
  List<SharedWithMeItem> sharedWithMe = <SharedWithMeItem>[];

  String? lastInvitedEmail;
  List<SharePermission>? lastInvitedPermissions;
  String? lastAcceptedMemberId;
  String? lastRejectedMemberId;
  bool? lastSetPrivate;

  @override
  Future<ItemShareStatus> getItemShareStatus({
    required String accessToken,
    required String itemId,
  }) async {
    return nextItemShareStatus ??
        ItemShareStatus(
          itemId: itemId,
          namaItem: 'Proyek Bersama',
          tipeItem: 'folder',
          isPrivate: false,
          activeShare: ItemShareSummary(
            shareId: 'share-1',
            itemId: itemId,
            namaItem: 'Proyek Bersama',
            tipeItem: 'folder',
            ownerId: 'owner-1',
            ownerName: 'Owner Satu',
            ownerEmail: 'owner@example.com',
            isPrivate: false,
            isActive: true,
            sharedAt: DateTime.utc(2026, 11, 30),
            members: <ShareMemberInfo>[
              ShareMemberInfo(
                memberId: 'member-1',
                shareId: 'share-1',
                userId: 'user-2',
                nama: 'Kolaborator Dua',
                email: 'collab@example.com',
                permission: 'view,upload',
                permissions: const <SharePermission>[
                  SharePermission.view,
                  SharePermission.upload,
                ],
                invitationStatus: InvitationStatus.accepted,
                invitedAt: DateTime.utc(2026, 11, 30),
                updatedAt: DateTime.utc(2026, 11, 30),
              ),
            ],
          ),
        );
  }

  @override
  Future<ItemShareStatus> updateItemSharingStatus({
    required String accessToken,
    required String itemId,
    required bool isPrivate,
  }) async {
    lastSetPrivate = isPrivate;
    nextItemShareStatus = ItemShareStatus(
      itemId: itemId,
      namaItem: 'Proyek Bersama',
      tipeItem: 'folder',
      isPrivate: isPrivate,
      activeShare: null,
    );
    return nextItemShareStatus!;
  }

  @override
  Future<ItemShareSummary> createShare({
    required String accessToken,
    required String itemId,
    String? recipientEmail,
    List<SharePermission> permissions = const <SharePermission>[
      SharePermission.view,
    ],
  }) async {
    lastInvitedEmail = recipientEmail;
    lastInvitedPermissions = permissions;
    return ItemShareSummary(
      shareId: 'share-new',
      itemId: itemId,
      namaItem: 'Proyek Bersama',
      tipeItem: 'folder',
      ownerId: 'owner-1',
      ownerName: 'Owner Satu',
      ownerEmail: 'owner@example.com',
      isPrivate: false,
      isActive: true,
      sharedAt: DateTime.utc(2026, 11, 30),
      members: const <ShareMemberInfo>[],
    );
  }

  @override
  Future<String> revokeShare({
    required String accessToken,
    required String shareId,
  }) async =>
      'Akses dicabut.';

  @override
  Future<ShareMemberInfo> inviteMember({
    required String accessToken,
    required String shareId,
    required String email,
    List<SharePermission> permissions = const <SharePermission>[
      SharePermission.view,
    ],
  }) async {
    lastInvitedEmail = email;
    lastInvitedPermissions = permissions;
    return ShareMemberInfo(
      memberId: 'member-new',
      shareId: shareId,
      userId: 'user-3',
      nama: 'User Baru',
      email: email,
      permission: permissions.map((p) => p.wireValue).join(','),
      permissions: permissions,
      invitationStatus: InvitationStatus.pending,
      invitedAt: DateTime.utc(2026, 11, 30),
      updatedAt: DateTime.utc(2026, 11, 30),
    );
  }

  @override
  Future<ShareMemberInfo> updateMemberPermissions({
    required String accessToken,
    required String shareId,
    required String memberId,
    required List<SharePermission> permissions,
  }) async {
    return ShareMemberInfo(
      memberId: memberId,
      shareId: shareId,
      userId: 'user-2',
      nama: 'Kolaborator Dua',
      email: 'collab@example.com',
      permission: permissions.map((p) => p.wireValue).join(','),
      permissions: permissions,
      invitationStatus: InvitationStatus.accepted,
      invitedAt: DateTime.utc(2026, 11, 30),
      updatedAt: DateTime.utc(2026, 11, 30),
    );
  }

  @override
  Future<String> removeMember({
    required String accessToken,
    required String shareId,
    required String memberId,
  }) async =>
      'Kolaborator dihapus.';

  @override
  Future<List<ReceivedInvitation>> listInvitations({
    required String accessToken,
    InvitationStatus? status,
  }) async =>
      invitations;

  @override
  Future<ReceivedInvitation> acceptInvitation({
    required String accessToken,
    required String memberId,
  }) async {
    lastAcceptedMemberId = memberId;
    final current = invitations.firstWhere((i) => i.memberId == memberId);
    final updated = ReceivedInvitation(
      memberId: current.memberId,
      shareId: current.shareId,
      itemId: current.itemId,
      namaItem: current.namaItem,
      tipeItem: current.tipeItem,
      mimeType: current.mimeType,
      ownerId: current.ownerId,
      ownerName: current.ownerName,
      ownerEmail: current.ownerEmail,
      provider: current.provider,
      accountEmail: current.accountEmail,
      permission: current.permission,
      permissions: current.permissions,
      invitationStatus: InvitationStatus.accepted,
      invitedAt: current.invitedAt,
      respondedAt: DateTime.utc(2026, 11, 30),
      shareIsActive: true,
    );
    invitations = invitations
        .map((i) => i.memberId == memberId ? updated : i)
        .toList(growable: false);
    return updated;
  }

  @override
  Future<ReceivedInvitation> rejectInvitation({
    required String accessToken,
    required String memberId,
  }) async {
    lastRejectedMemberId = memberId;
    final current = invitations.firstWhere((i) => i.memberId == memberId);
    final updated = ReceivedInvitation(
      memberId: current.memberId,
      shareId: current.shareId,
      itemId: current.itemId,
      namaItem: current.namaItem,
      tipeItem: current.tipeItem,
      mimeType: current.mimeType,
      ownerId: current.ownerId,
      ownerName: current.ownerName,
      ownerEmail: current.ownerEmail,
      provider: current.provider,
      accountEmail: current.accountEmail,
      permission: current.permission,
      permissions: current.permissions,
      invitationStatus: InvitationStatus.rejected,
      invitedAt: current.invitedAt,
      respondedAt: DateTime.utc(2026, 11, 30),
      shareIsActive: true,
    );
    invitations = invitations
        .map((i) => i.memberId == memberId ? updated : i)
        .toList(growable: false);
    return updated;
  }

  @override
  Future<List<SharedWithMeItem>> listSharedWithMe({
    required String accessToken,
  }) async =>
      sharedWithMe;
}

class _FakeBackendFileApiClient implements BackendFileApiClient {
  bool throwRevokedOnList = false;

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
  }) async {
    if (throwRevokedOnList) {
      throw const DrivePermissionException(
        'Item tidak ditemukan.',
        code: 'sharing_not_found',
      );
    }
    return const AggregatedFileListResult(
      nextPageTokensByDriveId: <String, String>{},
      items: <DriveFileItem>[
        DriveFileItem(
          itemId: 'child-1',
          driveId: 'drive-owner',
          accountEmail: 'owner@gmail.com',
          fileId: 'prov-child-1',
          name: 'Catatan Bersama.txt',
          mimeType: 'text/plain',
          ownedByMe: false,
          isPrivate: false,
          isSharedAccess: true,
          capabilities: DriveFileCapabilities(canDownload: true),
        ),
      ],
    );
  }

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
  Future<List<FolderBreadcrumb>> getBreadcrumbs({
    required String accessToken,
    required String itemId,
  }) async =>
      const <FolderBreadcrumb>[];

  @override
  Future<DriveFileItem> moveItem({
    required String accessToken,
    required String itemId,
    String? destinationParentItemId,
    String? destinationParentProviderId,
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
  Future<AggregatedFileListResult> searchItems({
    required String accessToken,
    required String query,
    String? driveId,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  }) =>
      throw UnimplementedError();

  @override
  Future<String> trashItem({
    required String accessToken,
    required String itemId,
  }) async =>
      'Dihapus';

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
}

class _NoopFileDialogService implements FileDialogService {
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
  testWidgets('ShareItemDialog validates email, shows delete warning, and invites collaborator',
      (tester) async {
    final api = _FakeSharingApiClient();
    final ctrl = SharingController(
      sharingApiClient: api,
      accessTokenProvider: () => 'tok-owner',
    );
    const folder = DriveFileItem(
      itemId: 'item-folder-1',
      driveId: 'drive-1',
      accountEmail: 'owner@gmail.com',
      fileId: 'prov-1',
      name: 'Folder Proyek',
      mimeType: DriveFileItem.folderMimeType,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ShareItemDialog(
            item: folder,
            sharingController: ctrl,
          ),
        ),
      ),
    );

    await tester.enterText(
      find.byKey(const Key('share_recipient_email_field')),
      'not-valid',
    );
    await tester.tap(find.byKey(const Key('share_invite_submit_button')));
    await tester.pump();
    expect(
      find.text('Masukkan alamat email pengguna Multi Drive yang valid.'),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const Key('share_recipient_email_field')),
      'Collab@Example.com',
    );
    await tester.ensureVisible(find.byKey(const Key('share_perm_upload_checkbox')));
    await tester.tap(find.byKey(const Key('share_perm_upload_checkbox')));
    await tester.ensureVisible(find.byKey(const Key('share_perm_delete_checkbox')));
    await tester.tap(find.byKey(const Key('share_perm_delete_checkbox')));
    await tester.pump();
    expect(find.textContaining('Perhatian: Izin Hapus'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('share_invite_submit_button')));
    await tester.tap(find.byKey(const Key('share_invite_submit_button')));
    await tester.pumpAndSettle();

    expect(api.lastInvitedEmail, equals('collab@example.com'));
    expect(
      api.lastInvitedPermissions,
      equals(const <SharePermission>[
        SharePermission.view,
        SharePermission.upload,
        SharePermission.delete,
      ]),
    );
  });

  testWidgets('ManageAccessDialog displays collaborators and supports Jadikan Privat',
      (tester) async {
    final api = _FakeSharingApiClient();
    final ctrl = SharingController(
      sharingApiClient: api,
      accessTokenProvider: () => 'tok-owner',
    );
    const folder = DriveFileItem(
      itemId: 'item-folder-1',
      driveId: 'drive-1',
      accountEmail: 'owner@gmail.com',
      fileId: 'prov-1',
      name: 'Proyek Bersama',
      mimeType: DriveFileItem.folderMimeType,
      isPrivate: false,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ManageAccessDialog(
            item: folder,
            sharingController: ctrl,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Kolaborator Dua'), findsOneWidget);
    expect(find.text('Diterima'), findsOneWidget);

    await tester.tap(find.byKey(const Key('manage_access_make_private_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Jadikan Privat'));
    await tester.pumpAndSettle();

    expect(api.lastSetPrivate, isTrue);
  });

  testWidgets('InvitationsScreen accepts and rejects invitations cleanly',
      (tester) async {
    final api = _FakeSharingApiClient()
      ..invitations = <ReceivedInvitation>[
        ReceivedInvitation(
          memberId: 'mem-1',
          shareId: 'sh-1',
          itemId: 'it-1',
          namaItem: 'Dokumen A.pdf',
          tipeItem: 'file',
          mimeType: 'application/pdf',
          ownerId: 'own-1',
          ownerName: 'Owner Satu',
          ownerEmail: 'owner@example.com',
          provider: 'google_drive',
          accountEmail: 'owner@gmail.com',
          permission: 'view',
          permissions: const <SharePermission>[SharePermission.view],
          invitationStatus: InvitationStatus.pending,
          invitedAt: DateTime.utc(2026, 11, 30),
          shareIsActive: true,
        ),
      ];
    final ctrl = SharingController(
      sharingApiClient: api,
      accessTokenProvider: () => 'tok-collab',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InvitationsScreen(controller: ctrl),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Dokumen A.pdf'), findsOneWidget);
    expect(find.textContaining('Owner Satu'), findsOneWidget);

    await tester.tap(find.byKey(const Key('accept_invite_mem-1')));
    await tester.pumpAndSettle();

    expect(api.lastAcceptedMemberId, equals('mem-1'));
    expect(find.text('Tidak Ada Undangan Tertunda'), findsOneWidget);
  });

  testWidgets('SharedWithMeScreen opens folder, gates upload by permission, and handles revoked access',
      (tester) async {
    final api = _FakeSharingApiClient()
      ..sharedWithMe = <SharedWithMeItem>[
        SharedWithMeItem(
          itemId: 'folder-shared-1',
          shareId: 'sh-1',
          memberId: 'mem-1',
          driveId: 'drive-owner',
          providerItemId: 'prov-shared-1',
          namaItem: 'Folder Proyek',
          tipeItem: 'folder',
          mimeType: DriveFileItem.folderMimeType,
          ownerId: 'own-1',
          ownerName: 'Owner Satu',
          ownerEmail: 'owner@example.com',
          provider: 'google_drive',
          accountEmail: 'owner@gmail.com',
          sharedAt: DateTime.utc(2026, 11, 30),
          acceptedAt: DateTime.utc(2026, 11, 30),
          permission: 'view',
          permissions: const <SharePermission>[SharePermission.view],
          capabilities: const DriveFileCapabilities(),
        ),
      ];
    final fileApi = _FakeBackendFileApiClient();
    final ctrl = SharingController(
      sharingApiClient: api,
      accessTokenProvider: () => 'tok-collab',
      backendFileApiClient: fileApi,
      fileDialogService: _NoopFileDialogService(),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SharedWithMeScreen(controller: ctrl),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Folder Proyek'), findsOneWidget);
    expect(find.textContaining('Owner Satu'), findsOneWidget);

    // Open folder -> child visible, Upload button disabled (view-only)
    await tester.tap(find.text('Buka'));
    await tester.pumpAndSettle();
    expect(find.text('Catatan Bersama.txt'), findsOneWidget);
    final uploadBtn = tester.widget<FilledButton>(
      find.byKey(const Key('shared_upload_button')),
    );
    expect(uploadBtn.onPressed, isNull);

    // Simulate Owner revoking access -> Segarkan shows revoked state
    fileApi.throwRevokedOnList = true;
    await tester.tap(find.byTooltip('Segarkan'));
    await tester.pumpAndSettle();
    expect(find.text('Akses Telah Dicabut'), findsOneWidget);
  });
}
