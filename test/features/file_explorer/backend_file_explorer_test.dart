import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:multidrive/features/connected_drives/application/drive_account_service.dart';
import 'package:multidrive/features/connected_drives/domain/drive_account.dart';
import 'package:multidrive/features/file_explorer/application/drive_file_service.dart';
import 'package:multidrive/features/file_explorer/domain/backend_file_api_client.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_item.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_query.dart';
import 'package:multidrive/features/file_explorer/domain/file_transfer_state.dart';
import 'package:multidrive/features/file_explorer/data/google_drive_files_api_client.dart';

import '../../helpers/test_fakes.dart';

class _FakeBackendFileApiClient implements BackendFileApiClient {
  String? lastToken;
  String? lastSearchQuery;
  String? lastRenamedItemId;
  String? lastMovedItemId;
  String? lastTrashedItemId;
  String? lastDownloadedItemId;
  String? lastExportMimeType;

  final List<DriveFileItem> seededItems = <DriveFileItem>[];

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
    lastToken = accessToken;
    final filtered = seededItems.where((i) {
      if (driveId != null && i.driveId != driveId) return false;
      if (foldersOnly && !i.isFolder) return false;
      return true;
    }).toList(growable: false);
    return AggregatedFileListResult(
      items: filtered,
      nextPageTokensByDriveId: const <String, String>{},
    );
  }

  @override
  Future<AggregatedFileListResult> searchItems({
    required String accessToken,
    required String query,
    String? driveId,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  }) async {
    lastToken = accessToken;
    lastSearchQuery = query;
    final matched = seededItems
        .where((i) => i.name.toLowerCase().contains(query.toLowerCase()))
        .toList(growable: false);
    return AggregatedFileListResult(
      items: matched,
      nextPageTokensByDriveId: const <String, String>{},
    );
  }

  @override
  Future<List<FolderBreadcrumb>> getBreadcrumbs({
    required String accessToken,
    required String itemId,
  }) async {
    lastToken = accessToken;
    return const <FolderBreadcrumb>[
      FolderBreadcrumb(
        itemId: 'uuid-folder-1',
        driveId: 'drive-1',
        accountEmail: 'usera@gmail.com',
        folderId: 'prov-folder-1',
        name: 'Dokumen',
      ),
    ];
  }

  @override
  Future<DriveFileItem> createFolder({
    required String accessToken,
    String? driveId,
    required String name,
    String? parentItemId,
    String? parentProviderId,
  }) async {
    lastToken = accessToken;
    return DriveFileItem(
      itemId: 'uuid-new-folder',
      driveId: driveId ?? 'drive-1',
      accountEmail: 'usera@gmail.com',
      fileId: 'prov-new-folder',
      name: name,
      mimeType: DriveFileItem.folderMimeType,
    );
  }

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
  }) async {
    lastToken = accessToken;
    onProgress?.call(12, 12);
    return DriveFileItem(
      itemId: 'uuid-uploaded-1',
      driveId: driveId ?? 'drive-1',
      accountEmail: 'usera@gmail.com',
      fileId: 'prov-uploaded-1',
      name: fileName,
      mimeType: mimeType,
      sizeBytes: 12,
    );
  }

  @override
  Future<void> downloadItem({
    required String accessToken,
    required String itemId,
    required File destinationFile,
    String? exportMimeType,
    int? expectedSizeBytes,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) async {
    lastToken = accessToken;
    lastDownloadedItemId = itemId;
    lastExportMimeType = exportMimeType;
    onProgress?.call(12, 12);
  }

  @override
  Future<DriveFileItem> renameItem({
    required String accessToken,
    required String itemId,
    required String newName,
  }) async {
    lastToken = accessToken;
    lastRenamedItemId = itemId;
    return DriveFileItem(
      itemId: itemId,
      driveId: 'drive-1',
      accountEmail: 'usera@gmail.com',
      fileId: 'prov-1',
      name: newName,
      mimeType: 'text/plain',
    );
  }

  @override
  Future<DriveFileItem> moveItem({
    required String accessToken,
    required String itemId,
    String? destinationParentItemId,
    String? destinationParentProviderId,
  }) async {
    lastToken = accessToken;
    lastMovedItemId = itemId;
    return DriveFileItem(
      itemId: itemId,
      driveId: 'drive-1',
      accountEmail: 'usera@gmail.com',
      fileId: 'prov-1',
      name: 'catatan.txt',
      mimeType: 'text/plain',
      parents: <String>[destinationParentProviderId ?? 'root'],
    );
  }

  @override
  Future<String> trashItem({
    required String accessToken,
    required String itemId,
  }) async {
    lastToken = accessToken;
    lastTrashedItemId = itemId;
    return 'Dipindahkan ke Sampah.';
  }
}

void main() {
  test(
    'DriveFileService routes all operations through centralized BackendFileApiClient using Bearer session',
    () async {
      final fakeBackend = _FakeBackendFileApiClient();
      final now = DateTime.now().toUtc();
      final account = DriveAccount(
        driveId: 'drive-1',
        ownerUserId: 'user-1',
        provider: DriveProvider.googleDrive,
        providerAccountId: 'sub-1',
        accountEmail: 'usera@gmail.com',
        credentialRef: '',
        connectionStatus: DriveConnectionStatus.connected,
        connectedAt: now,
        createdAt: now,
        updatedAt: now,
        isBackendManaged: true,
      );

      final seeded = DriveFileItem.fromBackendJson(<String, dynamic>{
        'item_id': 'uuid-item-1',
        'drive_id': 'drive-1',
        'account_email': 'usera@gmail.com',
        'provider_item_id': 'prov-1',
        'nama_item': 'Laporan UAS.pdf',
        'tipe_item': 'file',
        'mime_type': 'application/pdf',
        'ukuran_file': 2048,
        'parents': <String>['root'],
        'capabilities': <String, dynamic>{
          'can_download': true,
          'can_rename': true,
          'can_move_item_within_drive': true,
          'can_trash': true,
        },
      });
      fakeBackend.seededItems.add(seeded);

      final service = DriveFileService(
        accountService: DriveAccountService(
          repository: InMemoryDriveAccountRepository(),
          credentialStore: InMemoryCredentialStore(),
          googleProviderClient: FakeGoogleDriveProviderClient(),
        ),
        gateway: GoogleDriveFilesApiClient(),
        backendApiClient: fakeBackend,
        accessTokenProvider: () => 'bearer-session-xyz',
      );

      expect(service.isBackendMode, isTrue);

      final listed = await service.listAcrossAccounts(accounts: <DriveAccount>[account]);
      expect(listed.items.length, 1);
      expect(listed.items.first.itemId, 'uuid-item-1');
      expect(fakeBackend.lastToken, 'bearer-session-xyz');

      final search = await service.listAcrossAccounts(
        accounts: <DriveAccount>[account],
        searchQuery: 'Laporan',
      );
      expect(search.items.length, 1);
      expect(fakeBackend.lastSearchQuery, 'Laporan');

      final folder = await service.createFolder(account: account, name: 'Folder Baru');
      expect(folder.itemId, 'uuid-new-folder');

      final renamed = await service.renameItem(item: seeded, newName: 'Laporan Final.pdf');
      expect(renamed.name, 'Laporan Final.pdf');
      expect(fakeBackend.lastRenamedItemId, 'uuid-item-1');

      await service.downloadOrExportItem(
        item: seeded,
        destinationFile: File('dummy.pdf'),
      );
      expect(fakeBackend.lastDownloadedItemId, 'uuid-item-1');

      await service.moveItem(
        item: seeded,
        destinationDriveId: 'drive-1',
        destinationFolderId: 'prov-folder-1',
      );
      expect(fakeBackend.lastMovedItemId, 'uuid-item-1');

      await service.moveToTrash(item: seeded);
      expect(fakeBackend.lastTrashedItemId, 'uuid-item-1');
    },
  );
}
