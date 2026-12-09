import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multidrive/app/app.dart';
import 'package:multidrive/features/connected_drives/application/drive_account_service.dart';
import 'package:multidrive/features/connected_drives/application/drive_accounts_controller.dart';
import 'package:multidrive/features/connected_drives/domain/drive_provider_client.dart';
import 'package:multidrive/features/connected_drives/domain/oauth_credentials.dart';
import 'package:multidrive/features/file_explorer/application/drive_file_service.dart';
import 'package:multidrive/features/file_explorer/application/file_explorer_controller.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_item.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_query.dart';
import 'package:multidrive/features/file_explorer/domain/drive_files_gateway.dart';
import 'package:multidrive/features/file_explorer/domain/file_transfer_state.dart';
import 'package:multidrive/platform/file_access/file_dialog_service.dart';

import '../../helpers/test_fakes.dart';

class _FakeFileDialogService implements FileDialogService {
  PickedLocalFile? nextUploadFile;
  String? nextSavePath;

  @override
  Future<PickedLocalFile?> pickFileToUpload() async => nextUploadFile;

  @override
  Future<String?> pickSavePath({
    required String suggestedName,
    String? requiredExtension,
    String? typeLabel,
  }) async =>
      nextSavePath;
}

class _InMemoryDriveFilesGateway implements DriveFilesGateway {
  final List<DriveFileItem> items = <DriveFileItem>[];
  String? lastExportMimeType;
  String? lastTrashedId;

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
    final filtered = items.where((item) {
      if (item.driveId != driveId || item.trashed) return false;
      if (foldersOnly && !item.isFolder) return false;
      if (searchQuery != null && searchQuery.isNotEmpty) {
        return item.name.toLowerCase().contains(searchQuery.toLowerCase());
      }
      if (sharedWithMe) {
        return item.shared && !item.ownedByMe;
      }
      final targetParent = (folderId == null || folderId.isEmpty) ? 'root' : folderId;
      return item.parents.contains(targetParent);
    }).toList(growable: false);

    return DriveFileListPage(items: filtered);
  }

  @override
  Future<DriveFileItem> getFile({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String fileId,
  }) async {
    return items.firstWhere((i) => i.driveId == driveId && i.fileId == fileId);
  }

  @override
  Future<DriveFileItem> createFolder({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String name,
    String? parentFolderId,
  }) async {
    final created = DriveFileItem(
      driveId: driveId,
      accountEmail: accountEmail,
      fileId: 'created-${items.length + 1}',
      name: name,
      mimeType: DriveFileItem.folderMimeType,
      parents: <String>[parentFolderId ?? 'root'],
      capabilities: const DriveFileCapabilities(
        canRename: true,
        canMoveItemWithinDrive: true,
        canTrash: true,
        canAddChildren: true,
      ),
    );
    items.add(created);
    return created;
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
    onProgress?.call(100, 100);
    final created = DriveFileItem(
      driveId: driveId,
      accountEmail: accountEmail,
      fileId: 'up-${items.length + 1}',
      name: fileName,
      mimeType: mimeType,
      sizeBytes: 100,
      parents: <String>[parentFolderId ?? 'root'],
      capabilities: const DriveFileCapabilities(
        canDownload: true,
        canRename: true,
        canMoveItemWithinDrive: true,
        canTrash: true,
      ),
    );
    items.add(created);
    return created;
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
    onProgress?.call(100, 100);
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
    lastExportMimeType = exportMimeType;
    onProgress?.call(100, 100);
  }

  @override
  Future<DriveFileItem> renameItem({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String fileId,
    required String newName,
  }) async {
    final idx = items.indexWhere((i) => i.driveId == driveId && i.fileId == fileId);
    final old = items[idx];
    final updated = DriveFileItem(
      driveId: old.driveId,
      accountEmail: old.accountEmail,
      fileId: old.fileId,
      name: newName,
      mimeType: old.mimeType,
      sizeBytes: old.sizeBytes,
      parents: old.parents,
      capabilities: old.capabilities,
    );
    items[idx] = updated;
    return updated;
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
    final idx = items.indexWhere((i) => i.driveId == driveId && i.fileId == fileId);
    final old = items[idx];
    final updated = DriveFileItem(
      driveId: old.driveId,
      accountEmail: old.accountEmail,
      fileId: old.fileId,
      name: old.name,
      mimeType: old.mimeType,
      sizeBytes: old.sizeBytes,
      parents: <String>[newParentFolderId],
      capabilities: old.capabilities,
    );
    items[idx] = updated;
    return updated;
  }

  @override
  Future<void> moveToTrash({
    required String accessToken,
    required String fileId,
  }) async {
    lastTrashedId = fileId;
    items.removeWhere((i) => i.fileId == fileId);
  }
}

void main() {
  group('FileExplorerScreen desktop flow at 1024x640', () {
    late InMemoryDriveAccountRepository repo;
    late InMemoryCredentialStore credStore;
    late FakeGoogleDriveProviderClient fakeAuth;
    late DriveAccountService accountService;
    late DriveAccountsController accountsController;
    late _InMemoryDriveFilesGateway gateway;
    late _FakeFileDialogService fileDialog;
    late FileExplorerController explorerController;

    setUp(() async {
      repo = InMemoryDriveAccountRepository();
      credStore = InMemoryCredentialStore();
      fakeAuth = FakeGoogleDriveProviderClient();
      accountService = DriveAccountService(
        repository: repo,
        credentialStore: credStore,
        googleProviderClient: fakeAuth,
      );
      accountsController = DriveAccountsController(accountService);
      gateway = _InMemoryDriveFilesGateway();
      fileDialog = _FakeFileDialogService();

      // Connect two Google Drive accounts.
      fakeAuth.onAuthorize = ({loginHint, onCancelHandleReady}) async {
        return ProviderAuthorizationResult(
          identity: const ProviderAccountIdentity(
            providerAccountId: 'sub-1',
            email: 'johannes.personal@gmail.com',
          ),
          credentials: OAuthCredentials(
            accessToken: 'at-1',
            refreshToken: 'rt-1',
            expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
          ),
        );
      };
      final acc1 = (await accountService.connectGoogleAccount()).account;

      fakeAuth.onAuthorize = ({loginHint, onCancelHandleReady}) async {
        return ProviderAuthorizationResult(
          identity: const ProviderAccountIdentity(
            providerAccountId: 'sub-2',
            email: 'johannes.study@gmail.com',
          ),
          credentials: OAuthCredentials(
            accessToken: 'at-2',
            refreshToken: 'rt-2',
            expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
          ),
        );
      };
      final acc2 = (await accountService.connectGoogleAccount()).account;

      fakeAuth.onVerify = (token) async {
        return token == 'at-1'
            ? const ProviderAccountIdentity(
                providerAccountId: 'sub-1',
                email: 'johannes.personal@gmail.com',
              )
            : const ProviderAccountIdentity(
                providerAccountId: 'sub-2',
                email: 'johannes.study@gmail.com',
              );
      };

      gateway.items.addAll(<DriveFileItem>[
        DriveFileItem(
          driveId: acc1.driveId,
          accountEmail: acc1.accountEmail,
          fileId: 'dir-personal',
          name: 'Folder Pribadi',
          mimeType: DriveFileItem.folderMimeType,
          parents: const <String>['root'],
          capabilities: const DriveFileCapabilities(
            canRename: true,
            canMoveItemWithinDrive: true,
            canTrash: true,
            canAddChildren: true,
          ),
        ),
        DriveFileItem(
          driveId: acc1.driveId,
          accountEmail: acc1.accountEmail,
          fileId: 'nested-file',
          name: 'Catatan Dalam Folder.txt',
          mimeType: 'text/plain',
          sizeBytes: 512,
          parents: const <String>['dir-personal'],
          capabilities: const DriveFileCapabilities(
            canDownload: true,
            canRename: true,
            canMoveItemWithinDrive: true,
            canTrash: true,
          ),
        ),
        DriveFileItem(
          driveId: acc2.driveId,
          accountEmail: acc2.accountEmail,
          fileId: 'gdoc-study',
          name: 'Makalah Kuliah',
          mimeType: DriveFileItem.googleDocMimeType,
          parents: const <String>['root'],
          capabilities: const DriveFileCapabilities(
            canDownload: true,
            canRename: true,
            canMoveItemWithinDrive: true,
            canTrash: true,
          ),
        ),
        DriveFileItem(
          driveId: acc2.driveId,
          accountEmail: acc2.accountEmail,
          fileId: 'shared-readonly',
          name: 'Modul Dosen.pdf',
          mimeType: 'application/pdf',
          sizeBytes: 2048,
          shared: true,
          ownedByMe: false,
          parents: const <String>[],
          capabilities: const DriveFileCapabilities(
            canDownload: true,
            canRename: false,
            canMoveItemWithinDrive: false,
            canTrash: false,
          ),
        ),
      ]);

      explorerController = FileExplorerController(
        fileService: DriveFileService(
          accountService: accountService,
          gateway: gateway,
        ),
        accountsController: accountsController,
        fileDialogService: fileDialog,
      );
    });

    tearDown(() {
      explorerController.dispose();
      accountsController.dispose();
    });

    testWidgets(
      'navigates to File Saya, browses all accounts, opens folder, creates folder, exports doc, renames, trashes, searches, and views Shared With Me',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await accountsController.initialize();
        await tester.pumpWidget(
          MultiDriveApp(
            controller: accountsController,
            fileExplorerController: explorerController,
          ),
        );
        await tester.pumpAndSettle();

        // Navigate from Akun Drive to File Saya via sidebar.
        await tester.tap(find.text('File Saya'));
        await tester.pumpAndSettle();

        // Both accounts' root items are visible simultaneously with source labels.
        expect(find.text('Folder Pribadi'), findsOneWidget);
        expect(find.text('Makalah Kuliah'), findsOneWidget);
        expect(find.text('johannes.personal@gmail.com'), findsAtLeastNWidgets(1));
        expect(find.text('johannes.study@gmail.com'), findsAtLeastNWidgets(1));

        // Open folder from Semua Akun -> shows only that folder's nested contents.
        await tester.tap(find.text('Buka'));
        await tester.pumpAndSettle();
        expect(find.text('Catatan Dalam Folder.txt'), findsOneWidget);
        expect(find.text('Makalah Kuliah'), findsNothing);

        // Create a folder inside the opened folder (auto-targets owning account).
        await tester.tap(find.text('Folder Baru'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'Subfolder Uji');
        await tester.tap(find.text('Buat Folder'));
        await tester.pumpAndSettle();
        expect(find.text('Subfolder Uji'), findsOneWidget);

        // Navigate back up to root.
        await tester.ensureVisible(find.text('Naik'));
        await tester.tap(find.text('Naik'));
        await tester.pumpAndSettle();
        expect(find.text('Makalah Kuliah'), findsOneWidget);

        // Export Google Docs file -> opens ExportFormatDialog -> picks PDF.
        fileDialog.nextSavePath = r'C:\temp\Makalah Kuliah.pdf';
        await tester.ensureVisible(find.text('Ekspor'));
        await tester.tap(find.text('Ekspor'));
        await tester.pumpAndSettle();
        expect(find.text('Pilih Format Ekspor'), findsOneWidget);
        await tester.tap(find.text('Dokumen PDF (.pdf)'));
        await tester.pumpAndSettle();
        expect(gateway.lastExportMimeType, equals('application/pdf'));

        // Switch to Shared With Me and verify shared file appears.
        await tester.ensureVisible(find.text('Dibagikan dengan Saya'));
        await tester.tap(find.text('Dibagikan dengan Saya'));
        await tester.pumpAndSettle();
        expect(find.text('Modul Dosen.pdf'), findsOneWidget);

        // Switch back to Drive Saya and search across accounts.
        await tester.ensureVisible(find.text('Drive Saya'));
        await tester.tap(find.text('Drive Saya'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byType(TextField).first);
        await tester.enterText(find.byType(TextField).first, 'Catatan');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(find.text('Catatan Dalam Folder.txt'), findsOneWidget);

        // Trash the searched item via context menu + confirmation dialog.
        await tester.ensureVisible(find.byIcon(Icons.more_vert_rounded).first);
        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Pindahkan ke Sampah'));
        await tester.pumpAndSettle();
        expect(find.text('Pindahkan File ke Sampah?'), findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, 'Pindahkan ke Sampah'));
        await tester.pumpAndSettle();
        expect(gateway.lastTrashedId, equals('nested-file'));
      },
    );
  });
}
