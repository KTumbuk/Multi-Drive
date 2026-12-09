import 'dart:io';

import 'package:mime/mime.dart';

import '../../../core/errors/app_exceptions.dart';
import '../../connected_drives/application/drive_account_service.dart';
import '../../connected_drives/domain/drive_account.dart';
import '../domain/backend_file_api_client.dart';
import '../domain/drive_file_item.dart';
import '../domain/drive_file_query.dart';
import '../domain/drive_files_gateway.dart';
import '../domain/file_transfer_state.dart';

/// Application service coordinating real Google Drive file operations with
/// strict per-account isolation.
///
/// In Milestone 4 backend-authoritative mode ([backendApiClient] provided), all
/// operations go exclusively through the Ubuntu Multi Drive backend API using
/// the authenticated Multi Drive Bearer session — Flutter never touches Google
/// Drive tokens or PostgreSQL directly.
class DriveFileService {
  DriveFileService({
    this._accountService,
    this._gateway,
    this._backendApiClient,
    this._accessTokenProvider,
  }) : assert(
          _backendApiClient != null ||
              (_accountService != null && _gateway != null),
          'Provide backendApiClient or local accountService + gateway.',
        );

  final DriveAccountService? _accountService;
  final DriveFilesGateway? _gateway;
  final BackendFileApiClient? _backendApiClient;
  final String? Function()? _accessTokenProvider;

  static const int _maxFolderDepthGuard = 64;

  bool get isBackendMode => _backendApiClient != null;

  String _requireAccessToken() {
    final token = _accessTokenProvider?.call()?.trim();
    if (token == null || token.isEmpty) {
      throw const AuthSessionExpiredException(
        'Sesi Multi Drive tidak aktif. Silakan masuk kembali.',
        code: 'session_expired',
      );
    }
    return token;
  }

  /// Lists files for a single connected Google Drive account.
  Future<DriveFileListPage> listForAccount({
    required DriveAccount account,
    String? folderId,
    String? parentItemId,
    bool sharedWithMe = false,
    String? searchQuery,
    bool foldersOnly = false,
    String? pageToken,
    int pageSize = 50,
  }) async {
    final backend = _backendApiClient;
    if (backend != null) {
      final token = _requireAccessToken();
      final pageTokens = (pageToken != null && pageToken.isNotEmpty)
          ? <String, String>{account.driveId: pageToken}
          : const <String, String>{};
      final result = (searchQuery != null && searchQuery.trim().isNotEmpty)
          ? await backend.searchItems(
              accessToken: token,
              query: searchQuery.trim(),
              driveId: account.driveId,
              pageTokensByDriveId: pageTokens,
              pageSize: pageSize,
            )
          : await backend.listItems(
              accessToken: token,
              driveId: account.driveId,
              parentItemId: parentItemId,
              parentProviderId:
                  (parentItemId == null || parentItemId.isEmpty) ? folderId : null,
              sharedWithMe: sharedWithMe,
              foldersOnly: foldersOnly,
              pageTokensByDriveId: pageTokens,
              pageSize: pageSize,
            );
      if (result.items.isEmpty && result.accountFailures.isNotEmpty) {
        final f = result.accountFailures.first;
        if (f.requiresReauth) {
          throw OAuthAuthorizationRevokedException(f.message);
        }
        throw ProviderApiException(f.message);
      }
      return DriveFileListPage(
        items: result.items,
        nextPageToken: result.nextPageTokensByDriveId[account.driveId],
      );
    }

    return _accountService!.runWithValidToken(
      account.driveId,
      (accessToken) => _gateway!.listFiles(
        accessToken: accessToken,
        driveId: account.driveId,
        accountEmail: account.accountEmail,
        folderId: folderId,
        sharedWithMe: sharedWithMe,
        searchQuery: searchQuery,
        foldersOnly: foldersOnly,
        pageToken: pageToken,
        pageSize: pageSize,
      ),
    );
  }

  /// Lists or searches files across multiple connected accounts independently.
  Future<AggregatedFileListResult> listAcrossAccounts({
    required List<DriveAccount> accounts,
    String? explicitDriveId,
    bool sharedWithMe = false,
    String? searchQuery,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  }) async {
    if (accounts.isEmpty) {
      return const AggregatedFileListResult(
        items: <DriveFileItem>[],
        nextPageTokensByDriveId: <String, String>{},
      );
    }

    final backend = _backendApiClient;
    if (backend != null) {
      final token = _requireAccessToken();
      final targetDriveId =
          explicitDriveId ?? (accounts.length == 1 ? accounts.first.driveId : null);
      if (searchQuery != null && searchQuery.trim().isNotEmpty) {
        return backend.searchItems(
          accessToken: token,
          query: searchQuery.trim(),
          driveId: targetDriveId,
          pageTokensByDriveId: pageTokensByDriveId,
          pageSize: pageSize,
        );
      }
      return backend.listItems(
        accessToken: token,
        driveId: targetDriveId,
        sharedWithMe: sharedWithMe,
        pageTokensByDriveId: pageTokensByDriveId,
        pageSize: pageSize,
      );
    }

    final items = <DriveFileItem>[];
    final nextTokens = <String, String>{};
    final failures = <AccountListingFailure>[];

    await Future.wait(
      accounts.map((account) async {
        final pageToken = pageTokensByDriveId[account.driveId];
        try {
          final page = await listForAccount(
            account: account,
            sharedWithMe: sharedWithMe,
            searchQuery: searchQuery,
            pageToken: pageToken,
            pageSize: pageSize,
          );
          items.addAll(page.items);
          if (page.hasMore) {
            nextTokens[account.driveId] = page.nextPageToken!;
          }
        } on OAuthAuthorizationRevokedException catch (e) {
          failures.add(
            AccountListingFailure(
              driveId: account.driveId,
              accountEmail: account.accountEmail,
              message: e.userMessage,
              requiresReauth: true,
            ),
          );
        } on MultiDriveException catch (e) {
          failures.add(
            AccountListingFailure(
              driveId: account.driveId,
              accountEmail: account.accountEmail,
              message: e.userMessage,
              requiresReauth: false,
            ),
          );
        } catch (_) {
          failures.add(
            AccountListingFailure(
              driveId: account.driveId,
              accountEmail: account.accountEmail,
              message:
                  'Gagal memuat file untuk ${account.accountEmail}. Silakan coba segarkan.',
              requiresReauth: false,
            ),
          );
        }
      }),
    );

    return AggregatedFileListResult(
      items: items,
      nextPageTokensByDriveId: nextTokens,
      accountFailures: failures,
    );
  }

  /// Creates a real folder inside [parentFolderId] (or root) of [account].
  Future<DriveFileItem> createFolder({
    required DriveAccount account,
    required String name,
    String? parentFolderId,
    String? parentItemId,
  }) async {
    final validatedName = validateItemName(name, itemLabel: 'folder');

    final backend = _backendApiClient;
    if (backend != null) {
      return backend.createFolder(
        accessToken: _requireAccessToken(),
        driveId: account.driveId,
        name: validatedName,
        parentItemId: parentItemId,
        parentProviderId:
            (parentItemId == null || parentItemId.isEmpty) ? parentFolderId : null,
      );
    }

    return _accountService!.runWithValidToken(
      account.driveId,
      (accessToken) => _gateway!.createFolder(
        accessToken: accessToken,
        driveId: account.driveId,
        accountEmail: account.accountEmail,
        name: validatedName,
        parentFolderId: parentFolderId,
      ),
    );
  }

  /// Uploads a local file into [parentFolderId] (or root) of [account].
  ///
  /// Never modifies or deletes [localFile].
  Future<DriveFileItem> uploadFile({
    required DriveAccount account,
    required File localFile,
    required String fileName,
    String? parentFolderId,
    String? parentItemId,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) async {
    final validatedName = validateItemName(fileName, itemLabel: 'file');
    final mimeType = lookupMimeType(validatedName) ?? 'application/octet-stream';

    final backend = _backendApiClient;
    if (backend != null) {
      return backend.uploadFile(
        accessToken: _requireAccessToken(),
        driveId: account.driveId,
        localFile: localFile,
        fileName: validatedName,
        mimeType: mimeType,
        parentItemId: parentItemId,
        parentProviderId:
            (parentItemId == null || parentItemId.isEmpty) ? parentFolderId : null,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    }

    return _accountService!.runWithValidToken(
      account.driveId,
      (accessToken) => _gateway!.uploadFile(
        accessToken: accessToken,
        driveId: account.driveId,
        accountEmail: account.accountEmail,
        localFile: localFile,
        fileName: validatedName,
        mimeType: mimeType,
        parentFolderId: parentFolderId,
        onProgress: onProgress,
        cancelToken: cancelToken,
      ),
    );
  }

  /// Downloads an ordinary file or exports a native Google Workspace document.
  Future<void> downloadOrExportItem({
    required DriveFileItem item,
    required File destinationFile,
    GoogleWorkspaceExportFormat? exportFormat,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) async {
    if (item.isFolder) {
      throw const InvalidOperationException(
        'Folder tidak dapat diunduh langsung. Buka folder lalu unduh file di dalamnya.',
        code: 'cannot_download_folder',
      );
    }
    if (!item.capabilities.canDownload) {
      throw const DrivePermissionException(
        'Pemilik file tidak mengizinkan pengunduhan untuk item ini.',
        code: 'download_not_permitted',
      );
    }

    String? resolvedExportMime;
    if (item.isGoogleWorkspaceDocument) {
      final supported = item.exportFormats;
      if (supported.isEmpty) {
        throw InvalidOperationException(
          'Tipe dokumen Google Workspace "${item.typeLabel}" tidak mendukung ekspor langsung melalui Google Drive API.',
          code: 'unsupported_workspace_export',
        );
      }
      resolvedExportMime = (exportFormat ?? supported.first).mimeType;
    }

    final backend = _backendApiClient;
    if (backend != null) {
      final backendItemId = item.itemId;
      if (backendItemId == null || backendItemId.isEmpty) {
        throw const InvalidOperationException(
          'ID item terpusat tidak tersedia. Segarkan daftar file lalu coba lagi.',
          code: 'missing_item_id',
        );
      }
      return backend.downloadItem(
        accessToken: _requireAccessToken(),
        itemId: backendItemId,
        destinationFile: destinationFile,
        exportMimeType: resolvedExportMime,
        expectedSizeBytes: item.sizeBytes,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    }

    if (resolvedExportMime != null) {
      return _accountService!.runWithValidToken(
        item.driveId,
        (accessToken) => _gateway!.exportGoogleWorkspaceFile(
          accessToken: accessToken,
          fileId: item.fileId,
          exportMimeType: resolvedExportMime!,
          destinationFile: destinationFile,
          onProgress: onProgress,
          cancelToken: cancelToken,
        ),
      );
    }

    return _accountService!.runWithValidToken(
      item.driveId,
      (accessToken) => _gateway!.downloadBinaryFile(
        accessToken: accessToken,
        fileId: item.fileId,
        destinationFile: destinationFile,
        expectedSizeBytes: item.sizeBytes,
        onProgress: onProgress,
        cancelToken: cancelToken,
      ),
    );
  }

  /// Renames [item] in its owning Google Drive account.
  Future<DriveFileItem> renameItem({
    required DriveFileItem item,
    required String newName,
  }) async {
    if (!item.capabilities.canRename) {
      throw const DrivePermissionException(
        'Anda tidak memiliki izin untuk mengubah nama item ini di Google Drive.',
        code: 'rename_not_permitted',
      );
    }
    final validatedName = validateItemName(
      newName,
      itemLabel: item.isFolder ? 'folder' : 'file',
    );
    if (validatedName == item.name) {
      throw const InvalidOperationException(
        'Nama baru harus berbeda dari nama saat ini.',
        code: 'name_unchanged',
      );
    }

    final backend = _backendApiClient;
    if (backend != null) {
      final backendItemId = item.itemId;
      if (backendItemId == null || backendItemId.isEmpty) {
        throw const InvalidOperationException(
          'ID item terpusat tidak tersedia. Segarkan daftar file lalu coba lagi.',
          code: 'missing_item_id',
        );
      }
      return backend.renameItem(
        accessToken: _requireAccessToken(),
        itemId: backendItemId,
        newName: validatedName,
      );
    }

    return _accountService!.runWithValidToken(
      item.driveId,
      (accessToken) => _gateway!.renameItem(
        accessToken: accessToken,
        driveId: item.driveId,
        accountEmail: item.accountEmail,
        fileId: item.fileId,
        newName: validatedName,
      ),
    );
  }

  /// Moves [item] to [destinationFolderId] within the SAME Google Drive account.
  Future<DriveFileItem> moveItem({
    required DriveFileItem item,
    required String destinationDriveId,
    required String destinationFolderId,
    String? destinationFolderItemId,
  }) async {
    if (destinationDriveId != item.driveId) {
      throw const InvalidOperationException(
        'Pemindahan file antar akun Google Drive yang berbeda belum didukung. '
        'Pilih folder tujuan di akun yang sama.',
        code: 'cross_account_move_unsupported',
      );
    }
    if (!item.capabilities.canMoveItemWithinDrive) {
      throw const DrivePermissionException(
        'Anda tidak memiliki izin untuk memindahkan item ini di Google Drive.',
        code: 'move_not_permitted',
      );
    }
    if (destinationFolderId.trim().isEmpty) {
      throw const InvalidOperationException(
        'Folder tujuan tidak valid.',
        code: 'invalid_destination',
      );
    }
    if (item.isFolder && destinationFolderId == item.fileId) {
      throw const InvalidOperationException(
        'Folder tidak dapat dipindahkan ke dalam dirinya sendiri.',
        code: 'move_into_self',
      );
    }

    final backend = _backendApiClient;
    if (backend != null) {
      final backendItemId = item.itemId;
      if (backendItemId == null || backendItemId.isEmpty) {
        throw const InvalidOperationException(
          'ID item terpusat tidak tersedia. Segarkan daftar file lalu coba lagi.',
          code: 'missing_item_id',
        );
      }
      return backend.moveItem(
        accessToken: _requireAccessToken(),
        itemId: backendItemId,
        destinationParentItemId: destinationFolderItemId,
        destinationParentProviderId: destinationFolderId,
      );
    }

    return _accountService!.runWithValidToken(
      item.driveId,
      (accessToken) async {
        var previousParents = item.parents;
        if (previousParents.isEmpty) {
          final latest = await _gateway!.getFile(
            accessToken: accessToken,
            driveId: item.driveId,
            accountEmail: item.accountEmail,
            fileId: item.fileId,
          );
          previousParents = latest.parents;
        }

        if (previousParents.length == 1 &&
            previousParents.first == destinationFolderId) {
          throw const InvalidOperationException(
            'Item sudah berada di folder tujuan yang dipilih.',
            code: 'already_in_destination',
          );
        }

        if (item.isFolder && destinationFolderId != 'root') {
          await _ensureNotDescendant(
            accessToken: accessToken,
            driveId: item.driveId,
            accountEmail: item.accountEmail,
            movingFolderId: item.fileId,
            candidateDestinationId: destinationFolderId,
          );
        }

        return _gateway!.moveItem(
          accessToken: accessToken,
          driveId: item.driveId,
          accountEmail: item.accountEmail,
          fileId: item.fileId,
          newParentFolderId: destinationFolderId,
          previousParentIds: previousParents,
        );
      },
    );
  }

  /// Moves [item] to Google Drive Trash (never permanently deletes).
  Future<void> moveToTrash({required DriveFileItem item}) async {
    if (!item.capabilities.canTrash) {
      throw const DrivePermissionException(
        'Anda tidak memiliki izin untuk memindahkan item ini ke sampah.',
        code: 'trash_not_permitted',
      );
    }

    final backend = _backendApiClient;
    if (backend != null) {
      final backendItemId = item.itemId;
      if (backendItemId == null || backendItemId.isEmpty) {
        throw const InvalidOperationException(
          'ID item terpusat tidak tersedia. Segarkan daftar file lalu coba lagi.',
          code: 'missing_item_id',
        );
      }
      await backend.trashItem(
        accessToken: _requireAccessToken(),
        itemId: backendItemId,
      );
      return;
    }

    return _accountService!.runWithValidToken(
      item.driveId,
      (accessToken) => _gateway!.moveToTrash(
        accessToken: accessToken,
        fileId: item.fileId,
      ),
    );
  }

  /// Resolves the ordered breadcrumb chain for a folder or item.
  Future<List<FolderBreadcrumb>> resolveBreadcrumbChain({
    required DriveAccount account,
    required String folderId,
    String? itemId,
  }) async {
    final backend = _backendApiClient;
    if (backend != null && itemId != null && itemId.isNotEmpty) {
      return backend.getBreadcrumbs(
        accessToken: _requireAccessToken(),
        itemId: itemId,
      );
    }

    if (folderId.isEmpty || folderId == 'root') {
      return const <FolderBreadcrumb>[];
    }

    return _accountService!.runWithValidToken(
      account.driveId,
      (accessToken) async {
        final reversed = <FolderBreadcrumb>[];
        final visited = <String>{};
        String? currentId = folderId;

        for (var depth = 0;
            depth < 16 && currentId != null && currentId.isNotEmpty;
            depth++) {
          if (currentId == 'root' || !visited.add(currentId)) {
            break;
          }
          try {
            final folder = await _gateway!.getFile(
              accessToken: accessToken,
              driveId: account.driveId,
              accountEmail: account.accountEmail,
              fileId: currentId,
            );
            if (folder.parents.isEmpty &&
                (folder.name == 'My Drive' || folder.name == 'Drive Saya')) {
              break;
            }
            reversed.add(
              FolderBreadcrumb(
                itemId: folder.itemId,
                driveId: account.driveId,
                accountEmail: account.accountEmail,
                folderId: folder.fileId,
                name: folder.name,
              ),
            );
            currentId =
                folder.parents.isNotEmpty ? folder.parents.first : null;
          } on MultiDriveException {
            break;
          }
        }

        return reversed.reversed.toList(growable: false);
      },
    );
  }

  /// Sorts files and folders consistently with folders grouped first.
  static List<DriveFileItem> sortItems(
    List<DriveFileItem> source, {
    required DriveSortField field,
    required DriveSortOrder order,
  }) {
    final sorted = List<DriveFileItem>.of(source);
    final direction = order == DriveSortOrder.ascending ? 1 : -1;

    sorted.sort((a, b) {
      if (a.isFolder != b.isFolder) {
        return a.isFolder ? -1 : 1;
      }
      final primary = switch (field) {
        DriveSortField.name =>
          a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        DriveSortField.modifiedTime => _compareNullableDate(
            a.modifiedTime,
            b.modifiedTime,
          ),
        DriveSortField.size => _compareNullableInt(a.sizeBytes, b.sizeBytes),
        DriveSortField.type =>
          a.typeLabel.toLowerCase().compareTo(b.typeLabel.toLowerCase()),
      };
      if (primary != 0) {
        return primary * direction;
      }
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      if (byName != 0) {
        return byName;
      }
      return a.accountEmail
          .toLowerCase()
          .compareTo(b.accountEmail.toLowerCase());
    });

    return sorted;
  }

  /// Validates user-entered folder or file names before invoking the API.
  static String validateItemName(
    String rawName, {
    required String itemLabel,
  }) {
    final trimmed = rawName.trim();
    if (trimmed.isEmpty) {
      throw InvalidOperationException(
        'Nama $itemLabel tidak boleh kosong.',
        code: 'empty_name',
      );
    }
    if (trimmed.length > 255) {
      throw InvalidOperationException(
        'Nama $itemLabel maksimal 255 karakter.',
        code: 'name_too_long',
      );
    }
    if (RegExp(r'[\x00-\x1F]').hasMatch(trimmed)) {
      throw InvalidOperationException(
        'Nama $itemLabel mengandung karakter kontrol yang tidak valid.',
        code: 'invalid_characters',
      );
    }
    if (trimmed == '.' || trimmed == '..') {
      throw InvalidOperationException(
        'Nama $itemLabel tidak valid.',
        code: 'reserved_name',
      );
    }
    return trimmed;
  }

  Future<void> _ensureNotDescendant({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String movingFolderId,
    required String candidateDestinationId,
  }) async {
    final visited = <String>{};
    String? currentId = candidateDestinationId;

    for (var depth = 0;
        depth < _maxFolderDepthGuard &&
            currentId != null &&
            currentId.isNotEmpty &&
            currentId != 'root';
        depth++) {
      if (currentId == movingFolderId) {
        throw const InvalidOperationException(
          'Folder tidak dapat dipindahkan ke dalam subfoldernya sendiri.',
          code: 'move_into_descendant',
        );
      }
      if (!visited.add(currentId)) {
        break;
      }
      final parentMeta = await _gateway!.getFile(
        accessToken: accessToken,
        driveId: driveId,
        accountEmail: accountEmail,
        fileId: currentId,
      );
      if (parentMeta.parents.contains(movingFolderId)) {
        throw const InvalidOperationException(
          'Folder tidak dapat dipindahkan ke dalam subfoldernya sendiri.',
          code: 'move_into_descendant',
        );
      }
      currentId =
          parentMeta.parents.isNotEmpty ? parentMeta.parents.first : null;
    }
  }

  static int _compareNullableDate(DateTime? a, DateTime? b) {
    if (a == null && b == null) return 0;
    if (a == null) return -1;
    if (b == null) return 1;
    return a.compareTo(b);
  }

  static int _compareNullableInt(int? a, int? b) {
    if (a == null && b == null) return 0;
    if (a == null) return -1;
    if (b == null) return 1;
    return a.compareTo(b);
  }
}
