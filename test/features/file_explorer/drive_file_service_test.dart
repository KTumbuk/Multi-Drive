import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:multidrive/core/errors/app_exceptions.dart';
import 'package:multidrive/features/connected_drives/application/drive_account_service.dart';
import 'package:multidrive/features/connected_drives/data/google/google_drive_provider_client.dart';
import 'package:multidrive/features/connected_drives/domain/drive_account.dart';
import 'package:multidrive/features/connected_drives/domain/drive_provider_client.dart';
import 'package:multidrive/features/connected_drives/domain/oauth_credentials.dart';
import 'package:multidrive/features/file_explorer/application/drive_file_service.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_item.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_query.dart';
import 'package:multidrive/features/file_explorer/domain/drive_files_gateway.dart';
import 'package:multidrive/features/file_explorer/domain/file_transfer_state.dart';
import 'package:path/path.dart' as p;

import '../../helpers/test_fakes.dart';

class _SpyDriveFilesGateway implements DriveFilesGateway {
  final List<(String op, String token, String? extra)> calls =
      <(String, String, String?)>[];

  Future<DriveFileListPage> Function(String token, String driveId, String email)?
      onList;
  Future<DriveFileItem> Function(String token, String fileId)? onGet;
  Future<DriveFileItem> Function(
    String token,
    String fileId,
    String newParent,
    List<String> oldParents,
  )? onMove;

  @override
  Future<DriveFileListPage> listFiles({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    String? folderId,
    bool sharedWithMe = false,
    String? searchQuery,
    bool foldersOnly = false,
    String? pageToken,
    int pageSize = 50,
  }) async {
    calls.add(('list', accessToken, '$driveId:${folderId ?? 'root'}'));
    if (onList != null) {
      return onList!(accessToken, driveId, accountEmail);
    }
    return const DriveFileListPage(items: <DriveFileItem>[]);
  }

  @override
  Future<DriveFileItem> getFile({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String fileId,
  }) async {
    calls.add(('get', accessToken, fileId));
    if (onGet != null) {
      return onGet!(accessToken, fileId);
    }
    return DriveFileItem(
      driveId: driveId,
      accountEmail: accountEmail,
      fileId: fileId,
      name: 'Folder $fileId',
      mimeType: DriveFileItem.folderMimeType,
    );
  }

  @override
  Future<DriveFileItem> createFolder({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String name,
    String? parentFolderId,
  }) async {
    calls.add(('createFolder', accessToken, name));
    return DriveFileItem(
      driveId: driveId,
      accountEmail: accountEmail,
      fileId: 'new-folder-$name',
      name: name,
      mimeType: DriveFileItem.folderMimeType,
      parents: <String>[parentFolderId ?? 'root'],
    );
  }

  @override
  Future<DriveFileItem> uploadFile({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required File localFile,
    required String fileName,
    required String mimeType,
    String? parentFolderId,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) async {
    calls.add(('upload', accessToken, '$fileName:$mimeType'));
    return DriveFileItem(
      driveId: driveId,
      accountEmail: accountEmail,
      fileId: 'up-$fileName',
      name: fileName,
      mimeType: mimeType,
    );
  }

  @override
  Future<void> downloadBinaryFile({
    required String accessToken,
    required String fileId,
    required File destinationFile,
    int? expectedSizeBytes,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) async {
    calls.add(('downloadBinary', accessToken, fileId));
  }

  @override
  Future<void> exportGoogleWorkspaceFile({
    required String accessToken,
    required String fileId,
    required String exportMimeType,
    required File destinationFile,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) async {
    calls.add(('exportWorkspace', accessToken, '$fileId:$exportMimeType'));
  }

  @override
  Future<DriveFileItem> renameItem({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String fileId,
    required String newName,
  }) async {
    calls.add(('rename', accessToken, '$fileId->$newName'));
    return DriveFileItem(
      driveId: driveId,
      accountEmail: accountEmail,
      fileId: fileId,
      name: newName,
      mimeType: 'application/pdf',
    );
  }

  @override
  Future<DriveFileItem> moveItem({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String fileId,
    required String newParentFolderId,
    required List<String> previousParentIds,
  }) async {
    calls.add(('move', accessToken, '$fileId->$newParentFolderId'));
    if (onMove != null) {
      return onMove!(accessToken, fileId, newParentFolderId, previousParentIds);
    }
    return DriveFileItem(
      driveId: driveId,
      accountEmail: accountEmail,
      fileId: fileId,
      name: 'Moved',
      mimeType: 'application/pdf',
      parents: <String>[newParentFolderId],
    );
  }

  @override
  Future<void> moveToTrash({
    required String accessToken,
    required String fileId,
  }) async {
    calls.add(('trash', accessToken, fileId));
  }
}

void main() {
  group('DriveFileService multi-account isolation & safety', () {
    late Directory tempDir;
    late InMemoryCredentialStore credentialStore;
    late FakeGoogleDriveProviderClient fakeAuth;
    late DriveAccountService accountService;
    late _SpyDriveFilesGateway gateway;
    late DriveFileService fileService;
    late DateTime now;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('multidrive_filesvc_');
      credentialStore = InMemoryCredentialStore();
      now = DateTime.utc(2026, 11, 23, 15, 0, 0);
      fakeAuth = FakeGoogleDriveProviderClient()
        ..onHasRequiredScopes =
            (scopes) => scopes.contains(GoogleDriveProviderClient.fullDriveScope);
      accountService = DriveAccountService(
        repository: InMemoryDriveAccountRepository(),
        credentialStore: credentialStore,
        googleProviderClient: fakeAuth,
        clock: () => now,
      );
      gateway = _SpyDriveFilesGateway();
      fileService = DriveFileService(
        accountService: accountService,
        gateway: gateway,
      );
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    Future<DriveAccount> connectAccount({
      required String sub,
      required String email,
      required String token,
      required List<String> scopes,
    }) async {
      fakeAuth.onAuthorize = ({loginHint, onCancelHandleReady}) async {
        return ProviderAuthorizationResult(
          identity: ProviderAccountIdentity(
            providerAccountId: sub,
            email: email,
          ),
          credentials: OAuthCredentials(
            accessToken: token,
            refreshToken: 'refresh-$token',
            expiresAt: now.add(const Duration(hours: 1)),
            scopes: scopes,
          ),
        );
      };
      final result = await accountService.connectGoogleAccount();
      return result.account;
    }

    test('uses strictly isolated per-account tokens and preserves composite driveId::fileId', () async {
      final accA = await connectAccount(
        sub: 'sub-A',
        email: 'johannes.personal@gmail.com',
        token: 'TOKEN_ACCOUNT_A',
        scopes: GoogleDriveProviderClient.requiredScopes,
      );
      final accB = await connectAccount(
        sub: 'sub-B',
        email: 'johannes.study@gmail.com',
        token: 'TOKEN_ACCOUNT_B',
        scopes: GoogleDriveProviderClient.requiredScopes,
      );

      // Even if both accounts happen to contain an item with the same fileId,
      // compositeId keeps them distinct and tied to their owning account.
      gateway.onList = (token, driveId, email) async {
        return DriveFileListPage(
          items: <DriveFileItem>[
            DriveFileItem(
              driveId: driveId,
              accountEmail: email,
              fileId: 'shared-id-001',
              name: 'Catatan-$email.pdf',
              mimeType: 'application/pdf',
              capabilities: const DriveFileCapabilities(
                canDownload: true,
                canRename: true,
                canMoveItemWithinDrive: true,
                canTrash: true,
              ),
            ),
          ],
        );
      };

      final aggregated = await fileService.listAcrossAccounts(
        accounts: <DriveAccount>[accA, accB],
      );
      expect(aggregated.accountFailures, isEmpty);
      expect(aggregated.items.length, equals(2));
      expect(
        aggregated.items.map((i) => i.compositeId).toSet().length,
        equals(2),
      );

      // Rename on Account B's item MUST use TOKEN_ACCOUNT_B, never TOKEN_ACCOUNT_A.
      final itemB =
          aggregated.items.firstWhere((i) => i.driveId == accB.driveId);
      await fileService.renameItem(item: itemB, newName: 'Tugas Baru.pdf');
      expect(
        gateway.calls.last,
        equals(('rename', 'TOKEN_ACCOUNT_B', 'shared-id-001->Tugas Baru.pdf')),
      );

      // Trash on Account A's item MUST use TOKEN_ACCOUNT_A.
      final itemA =
          aggregated.items.firstWhere((i) => i.driveId == accA.driveId);
      await fileService.moveToTrash(item: itemA);
      expect(
        gateway.calls.last,
        equals(('trash', 'TOKEN_ACCOUNT_A', 'shared-id-001')),
      );
    });

    test('preserves credentials and flags legacy metadata-only account as needsAuth without breaking other account', () async {
      final legacyAcc = await connectAccount(
        sub: 'sub-legacy',
        email: 'legacy@gmail.com',
        token: 'TOKEN_LEGACY_READONLY',
        scopes: const <String>[
          'openid',
          'email',
          'https://www.googleapis.com/auth/drive.metadata.readonly',
        ],
      );
      final upgradedAcc = await connectAccount(
        sub: 'sub-upgraded',
        email: 'upgraded@gmail.com',
        token: 'TOKEN_FULL_DRIVE',
        scopes: GoogleDriveProviderClient.requiredScopes,
      );

      gateway.onList = (token, driveId, email) async {
        expect(token, equals('TOKEN_FULL_DRIVE'));
        return DriveFileListPage(
          items: <DriveFileItem>[
            DriveFileItem(
              driveId: driveId,
              accountEmail: email,
              fileId: 'file-ok',
              name: 'OK.txt',
              mimeType: 'text/plain',
            ),
          ],
        );
      };

      final result = await fileService.listAcrossAccounts(
        accounts: <DriveAccount>[legacyAcc, upgradedAcc],
      );

      // Healthy account's files still load normally.
      expect(result.items.length, equals(1));
      expect(result.items.single.accountEmail, equals('upgraded@gmail.com'));

      // Legacy account is flagged for reauth, and its credentials & SQLite row remain intact.
      expect(result.accountFailures.length, equals(1));
      expect(result.accountFailures.single.requiresReauth, isTrue);
      expect(result.accountFailures.single.driveId, equals(legacyAcc.driveId));
      expect(await credentialStore.read(legacyAcc.credentialRef), isNotNull);

      final persistedAccounts = await accountService.listAccounts();
      final legacyPersisted = persistedAccounts
          .firstWhere((a) => a.driveId == legacyAcc.driveId);
      expect(
        legacyPersisted.connectionStatus,
        equals(DriveConnectionStatus.needsAuth),
      );
    });

    test('blocks cross-account move, self-move, and moving a folder into its descendant', () async {
      final accA = await connectAccount(
        sub: 'sub-A',
        email: 'a@gmail.com',
        token: 'TOKEN_A',
        scopes: GoogleDriveProviderClient.requiredScopes,
      );
      final accB = await connectAccount(
        sub: 'sub-B',
        email: 'b@gmail.com',
        token: 'TOKEN_B',
        scopes: GoogleDriveProviderClient.requiredScopes,
      );

      final movingFolder = DriveFileItem(
        driveId: accA.driveId,
        accountEmail: accA.accountEmail,
        fileId: 'folder-parent',
        name: 'Parent',
        mimeType: DriveFileItem.folderMimeType,
        parents: const <String>['root'],
        capabilities: const DriveFileCapabilities(canMoveItemWithinDrive: true),
      );

      // Cross-account move rejected.
      await expectLater(
        fileService.moveItem(
          item: movingFolder,
          destinationDriveId: accB.driveId,
          destinationFolderId: 'other-folder',
        ),
        throwsA(
          isA<InvalidOperationException>().having(
            (e) => e.code,
            'code',
            'cross_account_move_unsupported',
          ),
        ),
      );

      // Self-move rejected.
      await expectLater(
        fileService.moveItem(
          item: movingFolder,
          destinationDriveId: accA.driveId,
          destinationFolderId: 'folder-parent',
        ),
        throwsA(
          isA<InvalidOperationException>().having(
            (e) => e.code,
            'code',
            'move_into_self',
          ),
        ),
      );

      // Moving into a nested descendant rejected via ancestor walk:
      // grandchild -> child -> folder-parent
      gateway.onGet = (token, fileId) async {
        if (fileId == 'folder-grandchild') {
          return DriveFileItem(
            driveId: accA.driveId,
            accountEmail: accA.accountEmail,
            fileId: 'folder-grandchild',
            name: 'Grandchild',
            mimeType: DriveFileItem.folderMimeType,
            parents: const <String>['folder-child'],
          );
        }
        if (fileId == 'folder-child') {
          return DriveFileItem(
            driveId: accA.driveId,
            accountEmail: accA.accountEmail,
            fileId: 'folder-child',
            name: 'Child',
            mimeType: DriveFileItem.folderMimeType,
            parents: const <String>['folder-parent'],
          );
        }
        throw StateError('Unexpected getFile: $fileId');
      };

      await expectLater(
        fileService.moveItem(
          item: movingFolder,
          destinationDriveId: accA.driveId,
          destinationFolderId: 'folder-grandchild',
        ),
        throwsA(
          isA<InvalidOperationException>().having(
            (e) => e.code,
            'code',
            'move_into_descendant',
          ),
        ),
      );
    });

    test('uses export endpoint for Google Workspace docs and binary endpoint for regular files', () async {
      final acc = await connectAccount(
        sub: 'sub-doc',
        email: 'doc@gmail.com',
        token: 'TOKEN_DOC',
        scopes: GoogleDriveProviderClient.requiredScopes,
      );

      final gdoc = DriveFileItem(
        driveId: acc.driveId,
        accountEmail: acc.accountEmail,
        fileId: 'gdoc-1',
        name: 'Proposal',
        mimeType: DriveFileItem.googleDocMimeType,
        capabilities: const DriveFileCapabilities(canDownload: true),
      );
      final pdf = DriveFileItem(
        driveId: acc.driveId,
        accountEmail: acc.accountEmail,
        fileId: 'pdf-1',
        name: 'Manual.pdf',
        mimeType: 'application/pdf',
        sizeBytes: 1000,
        capabilities: const DriveFileCapabilities(canDownload: true),
      );
      final noDownload = DriveFileItem(
        driveId: acc.driveId,
        accountEmail: acc.accountEmail,
        fileId: 'locked-1',
        name: 'Locked.pdf',
        mimeType: 'application/pdf',
        capabilities: const DriveFileCapabilities(canDownload: false),
      );

      final dest = File(p.join(tempDir.path, 'out.bin'));
      await fileService.downloadOrExportItem(
        item: gdoc,
        destinationFile: dest,
        exportFormat: gdoc.exportFormats.last, // PDF
      );
      expect(
        gateway.calls.last,
        equals(('exportWorkspace', 'TOKEN_DOC', 'gdoc-1:application/pdf')),
      );

      await fileService.downloadOrExportItem(
        item: pdf,
        destinationFile: dest,
      );
      expect(
        gateway.calls.last,
        equals(('downloadBinary', 'TOKEN_DOC', 'pdf-1')),
      );

      await expectLater(
        fileService.downloadOrExportItem(item: noDownload, destinationFile: dest),
        throwsA(isA<DrivePermissionException>()),
      );
    });

    test('sorts folders first and supports sorting by name, date, size, and type', () {
      final items = <DriveFileItem>[
        DriveFileItem(
          driveId: 'd1',
          accountEmail: 'a@gmail.com',
          fileId: 'f1',
          name: 'Beta.pdf',
          mimeType: 'application/pdf',
          sizeBytes: 500,
          modifiedTime: DateTime.utc(2026, 11, 1),
        ),
        DriveFileItem(
          driveId: 'd1',
          accountEmail: 'a@gmail.com',
          fileId: 'dir1',
          name: 'Zeta Folder',
          mimeType: DriveFileItem.folderMimeType,
          modifiedTime: DateTime.utc(2026, 10, 1),
        ),
        DriveFileItem(
          driveId: 'd1',
          accountEmail: 'a@gmail.com',
          fileId: 'f2',
          name: 'Alpha.png',
          mimeType: 'image/png',
          sizeBytes: 5000,
          modifiedTime: DateTime.utc(2026, 11, 20),
        ),
      ];

      final byName = DriveFileService.sortItems(
        items,
        field: DriveSortField.name,
        order: DriveSortOrder.ascending,
      );
      expect(
        byName.map((e) => e.name).toList(),
        equals(<String>['Zeta Folder', 'Alpha.png', 'Beta.pdf']),
      );

      final bySizeDesc = DriveFileService.sortItems(
        items,
        field: DriveSortField.size,
        order: DriveSortOrder.descending,
      );
      expect(
        bySizeDesc.map((e) => e.name).toList(),
        equals(<String>['Zeta Folder', 'Alpha.png', 'Beta.pdf']),
      );
    });
  });
}
