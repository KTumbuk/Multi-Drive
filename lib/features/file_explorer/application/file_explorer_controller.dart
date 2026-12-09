import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../../core/errors/app_exceptions.dart';
import '../../../core/utils/file_formatters.dart';
import '../../../core/utils/security_token_generator.dart';
import '../../../platform/file_access/file_dialog_service.dart';
import '../../connected_drives/application/drive_accounts_controller.dart';
import '../../connected_drives/domain/drive_account.dart';
import '../domain/drive_file_item.dart';
import '../domain/drive_file_query.dart';
import '../domain/file_transfer_state.dart';
import 'drive_file_service.dart';

/// UI state controller for the "File Saya" Google Drive File Explorer screen.
///
/// Preserves strict multi-account isolation, folder breadcrumbs, pagination,
/// search, sorting, Shared With Me browsing, upload/download progress, and
/// duplicate-action protection.
class FileExplorerController extends ChangeNotifier {
  FileExplorerController({
    required this._fileService,
    required this._accountsController,
    required this._fileDialogService,
  }) {
    _accountsController.addListener(_handleAccountsChanged);
  }

  final DriveFileService _fileService;
  final DriveAccountsController _accountsController;
  final FileDialogService _fileDialogService;

  String? _selectedAccountId; // null == "Semua Akun"
  DriveBrowserSection _section = DriveBrowserSection.myDrive;
  List<FolderBreadcrumb> _breadcrumbs = const <FolderBreadcrumb>[];
  String _activeSearchQuery = '';
  DriveSortField _sortField = DriveSortField.name;
  DriveSortOrder _sortOrder = DriveSortOrder.ascending;

  List<DriveFileItem> _rawItems = const <DriveFileItem>[];
  List<DriveFileItem> _sortedItems = const <DriveFileItem>[];
  Map<String, String> _nextPageTokensByDriveId = const <String, String>{};
  List<AccountListingFailure> _accountFailures =
      const <AccountListingFailure>[];

  bool _hasLoadedOnce = false;
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _isUploadingOrPicking = false;
  bool _isDownloadingOrPicking = false;
  bool _isMutating = false;
  String? _errorMessage;
  ActiveFileTransfer? _activeTransfer;
  UiFeedbackBanner? _feedbackBanner;

  int _loadGeneration = 0;
  bool _disposed = false;

  List<DriveAccount> get accounts => _accountsController.fileExplorerAccounts;
  List<DriveAccount> get readyAccounts => accounts
      .where((a) => a.connectionStatus != DriveConnectionStatus.disconnected)
      .toList(growable: false);

  String? get selectedAccountId => _selectedAccountId;
  DriveBrowserSection get section => _section;
  List<FolderBreadcrumb> get breadcrumbs => _breadcrumbs;
  String get activeSearchQuery => _activeSearchQuery;
  bool get isSearching => _activeSearchQuery.isNotEmpty;
  DriveSortField get sortField => _sortField;
  DriveSortOrder get sortOrder => _sortOrder;

  List<DriveFileItem> get items => _sortedItems;
  bool get hasMorePages => _nextPageTokensByDriveId.isNotEmpty;
  List<AccountListingFailure> get accountFailures => _accountFailures;

  bool get hasLoadedOnce => _hasLoadedOnce;
  bool get isLoading => _isLoading;
  bool get isLoadingMore => _isLoadingMore;
  bool get isUploadingOrPicking => _isUploadingOrPicking;
  bool get isDownloadingOrPicking => _isDownloadingOrPicking;
  bool get isMutating => _isMutating;
  String? get errorMessage => _errorMessage;
  ActiveFileTransfer? get activeTransfer => _activeTransfer;
  UiFeedbackBanner? get feedbackBanner => _feedbackBanner;

  /// Currently opened folder (if navigated into a subfolder).
  FolderBreadcrumb? get currentFolder =>
      _breadcrumbs.isEmpty ? null : _breadcrumbs.last;

  /// Selected single account object, or null when "Semua Akun" is active.
  DriveAccount? get selectedAccount {
    final id = _selectedAccountId;
    if (id == null) return null;
    return _findAccountById(id);
  }

  /// Active owning account for operations inside the current folder or filter.
  ///
  /// When inside a folder opened from "Semua Akun", this returns that folder's
  /// owning account so Upload and Create Folder always stay inside the right Drive.
  DriveAccount? get activeContextAccount {
    final folder = currentFolder;
    if (folder != null) {
      return _findAccountById(folder.driveId);
    }
    return selectedAccount;
  }

  /// True when the current view allows creating folders or uploading files.
  ///
  /// Disallowed in "Dibagikan dengan Saya" root or while viewing search results.
  bool get canCreateOrUploadHere {
    if (readyAccounts.isEmpty || isSearching) {
      return false;
    }
    if (_section == DriveBrowserSection.sharedWithMe && currentFolder == null) {
      return false;
    }
    return true;
  }

  /// True when uploading is allowed in the current view (false if the resolved target drive is full).
  bool get canUploadHere {
    if (!canCreateOrUploadHere) {
      return false;
    }
    final target = activeContextAccount ??
        (readyAccounts.length == 1 ? readyAccounts.first : null);
    if (target != null && target.isStorageFull) {
      return false;
    }
    return true;
  }

  /// Clears all user-specific file listings, breadcrumbs, and search state on logout.
  void resetForLoggedOutUser() {
    _loadGeneration++;
    _activeTransfer?.cancelToken.cancel();
    _activeTransfer = null;
    _selectedAccountId = null;
    _section = DriveBrowserSection.myDrive;
    _breadcrumbs = const <FolderBreadcrumb>[];
    _activeSearchQuery = '';
    _rawItems = const <DriveFileItem>[];
    _sortedItems = const <DriveFileItem>[];
    _nextPageTokensByDriveId = const <String, String>{};
    _accountFailures = const <AccountListingFailure>[];
    _hasLoadedOnce = false;
    _isLoading = false;
    _isLoadingMore = false;
    _isUploadingOrPicking = false;
    _isDownloadingOrPicking = false;
    _isMutating = false;
    _errorMessage = null;
    _feedbackBanner = null;
    _safeNotify();
  }

  /// Initializes the File Explorer the first time the user opens "File Saya".
  Future<void> ensureLoaded() async {
    if (_hasLoadedOnce || _isLoading) {
      return;
    }
    await loadCurrentView();
  }

  /// Switches between "Semua Akun" (null) and an individual Google account.
  Future<void> selectAccount(String? driveId) async {
    if (_selectedAccountId == driveId && _breadcrumbs.isEmpty && !isSearching) {
      return;
    }
    _selectedAccountId = driveId;
    _breadcrumbs = const <FolderBreadcrumb>[];
    _activeSearchQuery = '';
    await loadCurrentView();
  }

  /// Switches between "Drive Saya" and "Dibagikan dengan Saya".
  Future<void> selectSection(DriveBrowserSection nextSection) async {
    if (_section == nextSection && _breadcrumbs.isEmpty && !isSearching) {
      return;
    }
    _section = nextSection;
    _breadcrumbs = const <FolderBreadcrumb>[];
    _activeSearchQuery = '';
    await loadCurrentView();
  }

  /// Opens a folder while preserving its exact owning Google Drive account.
  Future<void> openFolder(DriveFileItem folder) async {
    if (!folder.isFolder) {
      return;
    }
    final nextCrumb = FolderBreadcrumb(
      itemId: folder.itemId,
      driveId: folder.driveId,
      accountEmail: folder.accountEmail,
      folderId: folder.fileId,
      name: folder.name,
    );

    if (isSearching) {
      // Opening a folder directly from search results jumps to that folder cleanly.
      final account = _findAccountById(folder.driveId);
      _activeSearchQuery = '';
      _section = DriveBrowserSection.myDrive;
      if (account != null) {
        _breadcrumbs = await _fileService.resolveBreadcrumbChain(
          account: account,
          folderId: folder.fileId,
          itemId: folder.itemId,
        );
        if (_breadcrumbs.isEmpty) {
          _breadcrumbs = <FolderBreadcrumb>[nextCrumb];
        }
      } else {
        _breadcrumbs = <FolderBreadcrumb>[nextCrumb];
      }
    } else if (_breadcrumbs.isNotEmpty &&
        _breadcrumbs.last.driveId == folder.driveId) {
      _breadcrumbs = <FolderBreadcrumb>[..._breadcrumbs, nextCrumb];
    } else {
      _breadcrumbs = <FolderBreadcrumb>[nextCrumb];
    }

    await loadCurrentView();
  }

  /// Opens the containing folder of a search result inside its owning account.
  Future<void> openContainingFolder(DriveFileItem item) async {
    final account = _findAccountById(item.driveId);
    if (account == null) {
      _setBanner(
        FeedbackBannerKind.error,
        'Akun pemilik item ini tidak lagi terhubung.',
      );
      return;
    }

    _activeSearchQuery = '';
    _selectedAccountId = account.driveId;
    _section = DriveBrowserSection.myDrive;

    if (item.parents.isEmpty) {
      _breadcrumbs = const <FolderBreadcrumb>[];
      await loadCurrentView();
      return;
    }

    _isLoading = true;
    _errorMessage = null;
    _safeNotify();

    try {
      final parentId = item.parents.first;
      _breadcrumbs = await _fileService.resolveBreadcrumbChain(
        account: account,
        folderId: parentId,
        itemId: item.itemId,
      );
    } on MultiDriveException catch (e) {
      _breadcrumbs = const <FolderBreadcrumb>[];
      _setBanner(FeedbackBannerKind.warning, e.userMessage);
    }

    await loadCurrentView();
  }

  Future<void> navigateToRoot() async {
    if (_breadcrumbs.isEmpty && !isSearching) {
      return;
    }
    _breadcrumbs = const <FolderBreadcrumb>[];
    _activeSearchQuery = '';
    await loadCurrentView();
  }

  Future<void> navigateUp() async {
    if (_breadcrumbs.isEmpty) {
      return;
    }
    _breadcrumbs = _breadcrumbs.sublist(0, _breadcrumbs.length - 1);
    await loadCurrentView();
  }

  Future<void> navigateToBreadcrumb(int index) async {
    if (index < 0 || index >= _breadcrumbs.length) {
      return;
    }
    _breadcrumbs = _breadcrumbs.sublist(0, index + 1);
    _activeSearchQuery = '';
    await loadCurrentView();
  }

  /// Searches files by name in the selected account or across all accounts.
  Future<void> submitSearch(String rawQuery) async {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) {
      await clearSearch();
      return;
    }
    _activeSearchQuery = trimmed;
    _breadcrumbs = const <FolderBreadcrumb>[];
    await loadCurrentView();
  }

  Future<void> clearSearch() async {
    if (_activeSearchQuery.isEmpty) {
      return;
    }
    _activeSearchQuery = '';
    await loadCurrentView();
  }

  void setSort(DriveSortField field, {DriveSortOrder? order}) {
    if (order != null) {
      _sortField = field;
      _sortOrder = order;
    } else if (_sortField == field) {
      _sortOrder = _sortOrder == DriveSortOrder.ascending
          ? DriveSortOrder.descending
          : DriveSortOrder.ascending;
    } else {
      _sortField = field;
      _sortOrder = field == DriveSortField.modifiedTime ||
              field == DriveSortField.size
          ? DriveSortOrder.descending
          : DriveSortOrder.ascending;
    }
    _recomputeSortedItems();
    _safeNotify();
  }

  /// Retrieves the latest files from Google Drive for the current view.
  Future<void> loadCurrentView() async {
    final generation = ++_loadGeneration;
    _isLoading = true;
    _errorMessage = null;
    _accountFailures = const <AccountListingFailure>[];
    _safeNotify();

    try {
      final folder = currentFolder;
      if (folder != null) {
        final ownerAccount = _findAccountById(folder.driveId);
        if (ownerAccount == null) {
          _rawItems = const <DriveFileItem>[];
          _sortedItems = const <DriveFileItem>[];
          _nextPageTokensByDriveId = const <String, String>{};
          _errorMessage =
              'Akun Google pemilik folder ini sudah tidak terhubung.';
          return;
        }
        final page = await _fileService.listForAccount(
          account: ownerAccount,
          folderId: folder.folderId,
          parentItemId: folder.itemId,
        );
        if (generation != _loadGeneration) return;
        _rawItems = page.items;
        _nextPageTokensByDriveId = page.hasMore
            ? <String, String>{ownerAccount.driveId: page.nextPageToken!}
            : const <String, String>{};
      } else {
        final targetAccounts = _resolveTargetAccountsForRootOrSearch();
        if (targetAccounts.isEmpty) {
          _rawItems = const <DriveFileItem>[];
          _sortedItems = const <DriveFileItem>[];
          _nextPageTokensByDriveId = const <String, String>{};
          return;
        }
        final result = await _fileService.listAcrossAccounts(
          accounts: targetAccounts,
          explicitDriveId: _selectedAccountId,
          sharedWithMe:
              !isSearching && _section == DriveBrowserSection.sharedWithMe,
          searchQuery: isSearching ? _activeSearchQuery : null,
        );
        if (generation != _loadGeneration) return;
        _rawItems = result.items;
        _nextPageTokensByDriveId = result.nextPageTokensByDriveId;
        _accountFailures = result.accountFailures;

        if (_rawItems.isEmpty &&
            _accountFailures.length == targetAccounts.length &&
            targetAccounts.length == 1) {
          _errorMessage = _accountFailures.first.message;
        }
      }

      _recomputeSortedItems();
    } on OAuthAuthorizationRevokedException catch (e) {
      if (generation != _loadGeneration) return;
      final folder = currentFolder;
      _rawItems = const <DriveFileItem>[];
      _sortedItems = const <DriveFileItem>[];
      _nextPageTokensByDriveId = const <String, String>{};
      _errorMessage = e.userMessage;
      if (folder != null) {
        _accountFailures = <AccountListingFailure>[
          AccountListingFailure(
            driveId: folder.driveId,
            accountEmail: folder.accountEmail,
            message: e.userMessage,
            requiresReauth: true,
          ),
        ];
      }
    } on MultiDriveException catch (e) {
      if (generation != _loadGeneration) return;
      _rawItems = const <DriveFileItem>[];
      _sortedItems = const <DriveFileItem>[];
      _nextPageTokensByDriveId = const <String, String>{};
      _errorMessage = e.userMessage;
    } catch (_) {
      if (generation != _loadGeneration) return;
      _rawItems = const <DriveFileItem>[];
      _sortedItems = const <DriveFileItem>[];
      _nextPageTokensByDriveId = const <String, String>{};
      _errorMessage =
          'Gagal memuat daftar file dari Google Drive. Silakan coba lagi.';
    } finally {
      if (generation == _loadGeneration) {
        _hasLoadedOnce = true;
        _isLoading = false;
        _safeNotify();
      }
    }
  }

  Future<void> refresh() => loadCurrentView();

  /// Loads the next page from Google Drive for every account with a pageToken.
  Future<void> loadMore() async {
    if (_isLoading || _isLoadingMore || _nextPageTokensByDriveId.isEmpty) {
      return;
    }
    final generation = _loadGeneration;
    _isLoadingMore = true;
    _safeNotify();

    try {
      final folder = currentFolder;
      if (folder != null) {
        final ownerAccount = _findAccountById(folder.driveId);
        final token = _nextPageTokensByDriveId[folder.driveId];
        if (ownerAccount == null || token == null) return;
        final page = await _fileService.listForAccount(
          account: ownerAccount,
          folderId: folder.folderId,
          parentItemId: folder.itemId,
          pageToken: token,
        );
        if (generation != _loadGeneration) return;
        _appendDeduplicatedItems(page.items);
        _nextPageTokensByDriveId = page.hasMore
            ? <String, String>{ownerAccount.driveId: page.nextPageToken!}
            : const <String, String>{};
      } else {
        final pendingAccounts = _nextPageTokensByDriveId.keys
            .map(_findAccountById)
            .whereType<DriveAccount>()
            .toList(growable: false);
        final result = await _fileService.listAcrossAccounts(
          accounts: pendingAccounts,
          sharedWithMe:
              !isSearching && _section == DriveBrowserSection.sharedWithMe,
          searchQuery: isSearching ? _activeSearchQuery : null,
          pageTokensByDriveId: _nextPageTokensByDriveId,
        );
        if (generation != _loadGeneration) return;
        _appendDeduplicatedItems(result.items);
        _nextPageTokensByDriveId = result.nextPageTokensByDriveId;
        if (result.accountFailures.isNotEmpty) {
          _accountFailures = <AccountListingFailure>[
            ..._accountFailures,
            ...result.accountFailures,
          ];
        }
      }
      _recomputeSortedItems();
    } on MultiDriveException catch (e) {
      if (generation != _loadGeneration) return;
      _setBanner(FeedbackBannerKind.error, e.userMessage);
    } finally {
      if (generation == _loadGeneration) {
        _isLoadingMore = false;
        _safeNotify();
      }
    }
  }

  /// Creates a new folder in the current folder (or selected destination account root).
  Future<bool> createFolder({
    required String name,
    String? explicitTargetDriveId,
  }) async {
    if (_isMutating) return false;
    final targetAccount = _resolveDestinationAccount(explicitTargetDriveId);
    if (targetAccount == null) {
      _setBanner(
        FeedbackBannerKind.warning,
        'Pilih akun Google Drive tujuan terlebih dahulu untuk membuat folder.',
      );
      return false;
    }

    _isMutating = true;
    _safeNotify();

    try {
      final created = await _fileService.createFolder(
        account: targetAccount,
        name: name,
        parentFolderId: currentFolder?.folderId,
        parentItemId: currentFolder?.itemId,
      );
      _setBanner(
        FeedbackBannerKind.success,
        'Folder "${created.name}" berhasil dibuat di ${targetAccount.accountEmail}.',
      );
      await loadCurrentView();
      return true;
    } on MultiDriveException catch (e) {
      _setBanner(FeedbackBannerKind.error, e.userMessage);
      return false;
    } catch (_) {
      _setBanner(
        FeedbackBannerKind.error,
        'Operasi gagal saat membuat folder baru. Silakan coba lagi.',
      );
      return false;
    } finally {
      _isMutating = false;
      _safeNotify();
    }
  }

  /// Picks a local Windows file and uploads it with real progress and duplicate-click guard.
  Future<void> pickAndUploadFile({String? explicitTargetDriveId}) async {
    if (_isUploadingOrPicking || _activeTransfer != null) {
      return;
    }
    final targetAccount = _resolveDestinationAccount(explicitTargetDriveId);
    if (targetAccount == null) {
      _setBanner(
        FeedbackBannerKind.warning,
        'Pilih akun Google Drive tujuan terlebih dahulu sebelum mengunggah file.',
      );
      return;
    }
    if (targetAccount.isStorageFull) {
      _setBanner(
        FeedbackBannerKind.warning,
        'Penyimpanan ${targetAccount.accountEmail} penuh sehingga file tidak dapat diunggah.',
      );
      return;
    }

    _isUploadingOrPicking = true;
    _safeNotify();

    try {
      final picked = await _fileDialogService.pickFileToUpload();
      if (picked == null) {
        return;
      }

      final cancelToken = TransferCancelToken();
      _activeTransfer = ActiveFileTransfer(
        id: SecurityTokenGenerator.generateUuidV4(),
        kind: FileTransferKind.upload,
        fileName: picked.name,
        accountEmail: targetAccount.accountEmail,
        transferredBytes: 0,
        totalBytes: picked.sizeBytes,
        cancelToken: cancelToken,
      );
      _safeNotify();

      final uploaded = await _fileService.uploadFile(
        account: targetAccount,
        localFile: File(picked.path),
        fileName: picked.name,
        parentFolderId: currentFolder?.folderId,
        parentItemId: currentFolder?.itemId,
        cancelToken: cancelToken,
        onProgress: (sent, total) {
          final current = _activeTransfer;
          if (current != null) {
            _activeTransfer = current.copyWith(
              transferredBytes: sent,
              totalBytes: total,
            );
            _safeNotify();
          }
        },
      );

      _activeTransfer = null;
      _setBanner(
        FeedbackBannerKind.success,
        'Upload berhasil: "${uploaded.name}" tersimpan di ${targetAccount.accountEmail}.',
      );
      await loadCurrentView();
    } on FileTransferCancelledException catch (e) {
      _setBanner(FeedbackBannerKind.warning, e.userMessage);
    } on MultiDriveException catch (e) {
      _setBanner(FeedbackBannerKind.error, e.userMessage);
    } catch (_) {
      _setBanner(
        FeedbackBannerKind.error,
        'Operasi gagal saat mengunggah file ke Google Drive.',
      );
    } finally {
      _activeTransfer = null;
      _isUploadingOrPicking = false;
      _safeNotify();
    }
  }

  /// Downloads an ordinary file or exports a Google Workspace document to a user-chosen path.
  Future<void> downloadOrExportItem(
    DriveFileItem item, {
    GoogleWorkspaceExportFormat? exportFormat,
  }) async {
    if (_isDownloadingOrPicking || _activeTransfer != null) {
      return;
    }
    if (!item.capabilities.canDownload) {
      _setBanner(
        FeedbackBannerKind.warning,
        'Pemilik file tidak mengizinkan pengunduhan untuk "${item.name}".',
      );
      return;
    }
    if (item.isGoogleWorkspaceDocument && item.exportFormats.isEmpty) {
      _setBanner(
        FeedbackBannerKind.warning,
        'Tipe "${item.typeLabel}" tidak dapat diekspor langsung melalui Google Drive API.',
      );
      return;
    }

    _isDownloadingOrPicking = true;
    _safeNotify();

    try {
      final sanitizedBase = FileFormatters.sanitizeWindowsFilename(item.name);
      final isExport = item.isGoogleWorkspaceDocument;
      final selectedFormat =
          isExport ? (exportFormat ?? item.exportFormats.first) : null;

      final suggestedName = selectedFormat != null
          ? (sanitizedBase
                  .toLowerCase()
                  .endsWith('.${selectedFormat.extension.toLowerCase()}')
              ? sanitizedBase
              : '$sanitizedBase.${selectedFormat.extension}')
          : sanitizedBase;

      final savePath = await _fileDialogService.pickSavePath(
        suggestedName: suggestedName,
        requiredExtension: selectedFormat?.extension,
        typeLabel: selectedFormat?.label,
      );
      if (savePath == null) {
        return;
      }

      final cancelToken = TransferCancelToken();
      _activeTransfer = ActiveFileTransfer(
        id: SecurityTokenGenerator.generateUuidV4(),
        kind: isExport ? FileTransferKind.export : FileTransferKind.download,
        fileName: p.basename(savePath),
        accountEmail: item.accountEmail,
        transferredBytes: 0,
        totalBytes: isExport ? null : item.sizeBytes,
        cancelToken: cancelToken,
      );
      _safeNotify();

      await _fileService.downloadOrExportItem(
        item: item,
        destinationFile: File(savePath),
        exportFormat: selectedFormat,
        cancelToken: cancelToken,
        onProgress: (received, total) {
          final current = _activeTransfer;
          if (current != null) {
            _activeTransfer = current.copyWith(
              transferredBytes: received,
              totalBytes: total,
            );
            _safeNotify();
          }
        },
      );

      _activeTransfer = null;
      _setBanner(
        FeedbackBannerKind.success,
        'Download berhasil: "${p.basename(savePath)}" disimpan ke $savePath.',
      );
    } on FileTransferCancelledException catch (e) {
      _setBanner(FeedbackBannerKind.warning, e.userMessage);
    } on MultiDriveException catch (e) {
      _setBanner(FeedbackBannerKind.error, e.userMessage);
    } catch (_) {
      _setBanner(
        FeedbackBannerKind.error,
        'Operasi gagal saat mengunduh "${item.name}".',
      );
    } finally {
      _activeTransfer = null;
      _isDownloadingOrPicking = false;
      _safeNotify();
    }
  }

  void cancelActiveTransfer() {
    _activeTransfer?.cancelToken.cancel();
  }

  /// Renames a file or folder in its owning Google Drive account.
  Future<bool> renameItem(DriveFileItem item, String newName) async {
    if (_isMutating) return false;
    _isMutating = true;
    _safeNotify();

    try {
      final renamed = await _fileService.renameItem(
        item: item,
        newName: newName,
      );
      _setBanner(
        FeedbackBannerKind.success,
        '${item.isFolder ? 'Folder' : 'File'} berhasil diubah menjadi "${renamed.name}".',
      );
      await loadCurrentView();
      return true;
    } on MultiDriveException catch (e) {
      _setBanner(FeedbackBannerKind.error, e.userMessage);
      return false;
    } catch (_) {
      _setBanner(
        FeedbackBannerKind.error,
        'Operasi gagal saat mengubah nama "${item.name}".',
      );
      return false;
    } finally {
      _isMutating = false;
      _safeNotify();
    }
  }

  /// Lists subfolders inside ONE specific account for the Move destination dialog.
  Future<List<DriveFileItem>> listFoldersInAccount({
    required String driveId,
    String? parentFolderId,
  }) async {
    final account = _findAccountById(driveId);
    if (account == null) {
      throw const LocalStorageException(
        'Akun pemilik item tidak ditemukan.',
        code: 'account_not_found',
      );
    }
    final allFolders = <DriveFileItem>[];
    String? pageToken;
    do {
      final page = await _fileService.listForAccount(
        account: account,
        folderId: parentFolderId,
        foldersOnly: true,
        pageToken: pageToken,
        pageSize: 100,
      );
      allFolders.addAll(page.items);
      pageToken = page.nextPageToken;
    } while (pageToken != null && pageToken.isNotEmpty && allFolders.length < 500);
    return allFolders;
  }

  /// Moves [item] to [destinationFolderId] within the same Google Drive account.
  Future<bool> moveItem(
    DriveFileItem item, {
    required String destinationFolderId,
    required String destinationFolderLabel,
  }) async {
    if (_isMutating) return false;
    _isMutating = true;
    _safeNotify();

    try {
      await _fileService.moveItem(
        item: item,
        destinationDriveId: item.driveId,
        destinationFolderId: destinationFolderId,
      );
      _setBanner(
        FeedbackBannerKind.success,
        '${item.isFolder ? 'Folder' : 'File'} "${item.name}" berhasil dipindahkan ke "$destinationFolderLabel".',
      );
      await loadCurrentView();
      return true;
    } on MultiDriveException catch (e) {
      _setBanner(FeedbackBannerKind.error, e.userMessage);
      return false;
    } catch (_) {
      _setBanner(
        FeedbackBannerKind.error,
        'Operasi gagal saat memindahkan "${item.name}".',
      );
      return false;
    } finally {
      _isMutating = false;
      _safeNotify();
    }
  }

  /// Moves [item] to Google Drive Trash (never permanently deletes).
  Future<bool> trashItem(DriveFileItem item) async {
    if (_isMutating) return false;
    _isMutating = true;
    _safeNotify();

    try {
      await _fileService.moveToTrash(item: item);
      _setBanner(
        FeedbackBannerKind.success,
        '${item.isFolder ? 'Folder' : 'File'} "${item.name}" berhasil dipindahkan ke sampah.',
      );
      await loadCurrentView();
      return true;
    } on MultiDriveException catch (e) {
      _setBanner(FeedbackBannerKind.error, e.userMessage);
      return false;
    } catch (_) {
      _setBanner(
        FeedbackBannerKind.error,
        'Operasi gagal saat memindahkan "${item.name}" ke sampah.',
      );
      return false;
    } finally {
      _isMutating = false;
      _safeNotify();
    }
  }

  /// Triggers safe reauthorization for an account needing Drive scope upgrade.
  Future<void> reauthorizeAccountById(String driveId) async {
    final account = _findAccountById(driveId);
    if (account == null) return;
    await _accountsController.reauthorizeAccount(account);
    if (_accountsController.feedbackBanner != null) {
      _feedbackBanner = _accountsController.feedbackBanner;
    }
    await loadCurrentView();
  }

  void dismissFeedbackBanner() {
    if (_feedbackBanner != null) {
      _feedbackBanner = null;
      _safeNotify();
    }
  }

  List<DriveAccount> _resolveTargetAccountsForRootOrSearch() {
    final selected = selectedAccount;
    if (selected != null) {
      return <DriveAccount>[selected];
    }
    return readyAccounts;
  }

  DriveAccount? _resolveDestinationAccount(String? explicitDriveId) {
    final folder = currentFolder;
    if (folder != null) {
      return _findAccountById(folder.driveId);
    }
    if (explicitDriveId != null) {
      return _findAccountById(explicitDriveId);
    }
    final selected = selectedAccount;
    if (selected != null) {
      return selected;
    }
    if (readyAccounts.length == 1) {
      return readyAccounts.first;
    }
    return null;
  }

  DriveAccount? _findAccountById(String driveId) {
    for (final account in accounts) {
      if (account.driveId == driveId) {
        return account;
      }
    }
    return null;
  }

  void _appendDeduplicatedItems(List<DriveFileItem> incoming) {
    final seen = _rawItems.map((i) => i.compositeId).toSet();
    final merged = List<DriveFileItem>.of(_rawItems);
    for (final item in incoming) {
      if (seen.add(item.compositeId)) {
        merged.add(item);
      }
    }
    _rawItems = merged;
  }

  void _recomputeSortedItems() {
    _sortedItems = DriveFileService.sortItems(
      _rawItems,
      field: _sortField,
      order: _sortOrder,
    );
  }

  void _setBanner(FeedbackBannerKind kind, String message) {
    _feedbackBanner = UiFeedbackBanner(kind: kind, message: message);
  }

  void _handleAccountsChanged() {
    if (_disposed) return;

    // Reset account filter or breadcrumbs if a selected account was disconnected.
    if (_selectedAccountId != null && _findAccountById(_selectedAccountId!) == null) {
      _selectedAccountId = null;
      _breadcrumbs = const <FolderBreadcrumb>[];
    }
    if (_breadcrumbs.isNotEmpty &&
        _findAccountById(_breadcrumbs.last.driveId) == null) {
      _breadcrumbs = const <FolderBreadcrumb>[];
    }
    _safeNotify();
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _accountsController.removeListener(_handleAccountsChanged);
    _activeTransfer?.cancelToken.cancel();
    super.dispose();
  }
}
