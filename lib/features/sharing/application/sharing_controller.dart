import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../../core/errors/app_exceptions.dart';
import '../../../core/utils/security_token_generator.dart';
import '../../../platform/file_access/file_dialog_service.dart';
import '../../file_explorer/domain/backend_file_api_client.dart';
import '../../file_explorer/domain/drive_file_item.dart';
import '../../file_explorer/domain/drive_file_query.dart';
import '../../file_explorer/domain/file_transfer_state.dart';
import '../domain/sharing_api_client.dart';
import '../domain/sharing_models.dart';

final class SharingBanner {
  const SharingBanner({
    required this.message,
    this.isError = false,
  });

  final String message;
  final bool isError;
}

/// Coordinates Owner sharing/access management, Collaborator invitations,
/// and the "Dibagikan kepada Saya" browser independently of owned Google drives.
class SharingController extends ChangeNotifier {
  SharingController({
    required SharingApiClient sharingApiClient,
    required String? Function() accessTokenProvider,
    BackendFileApiClient? backendFileApiClient,
    FileDialogService? fileDialogService,
  })  : _sharingApi = sharingApiClient,
        _tokenProvider = accessTokenProvider,
        _fileApi = backendFileApiClient,
        _fileDialog = fileDialogService;

  final SharingApiClient _sharingApi;
  final String? Function() _tokenProvider;
  final BackendFileApiClient? _fileApi;
  final FileDialogService? _fileDialog;

  List<ReceivedInvitation> _invitations = const <ReceivedInvitation>[];
  bool _isLoadingInvitations = false;
  String? _invitationsError;
  String? _respondingMemberId;

  List<SharedWithMeItem> _sharedItems = const <SharedWithMeItem>[];
  SharedWithMeItem? _currentSharedRoot;
  List<FolderBreadcrumb> _sharedBreadcrumbs = const <FolderBreadcrumb>[];
  List<DriveFileItem> _folderChildren = const <DriveFileItem>[];
  bool _isLoadingShared = false;
  bool _isMutatingShared = false;
  bool _accessRevoked = false;
  String? _sharedError;
  SharingBanner? _feedbackBanner;
  ActiveFileTransfer? _activeTransfer;

  bool _disposed = false;

  List<ReceivedInvitation> get invitations => _invitations;
  int get pendingInvitationCount =>
      _invitations.where((i) => i.isActionablePending).length;
  bool get isLoadingInvitations => _isLoadingInvitations;
  String? get invitationsError => _invitationsError;
  String? get respondingMemberId => _respondingMemberId;

  List<SharedWithMeItem> get sharedItems => _sharedItems;
  SharedWithMeItem? get currentSharedRoot => _currentSharedRoot;
  List<FolderBreadcrumb> get sharedBreadcrumbs => _sharedBreadcrumbs;
  List<DriveFileItem> get folderChildren => _folderChildren;
  bool get isInsideSharedFolder => _currentSharedRoot != null;
  bool get isLoadingShared => _isLoadingShared;
  bool get isMutatingShared => _isMutatingShared;
  bool get accessRevoked => _accessRevoked;
  String? get sharedError => _sharedError;
  SharingBanner? get feedbackBanner => _feedbackBanner;
  ActiveFileTransfer? get activeTransfer => _activeTransfer;

  bool get canUploadInCurrentSharedFolder =>
      _currentSharedRoot != null &&
      _currentSharedRoot!.canUpload &&
      !_isMutatingShared &&
      _activeTransfer == null;

  void dismissFeedbackBanner() {
    _feedbackBanner = null;
    _safeNotify();
  }

  void resetForLoggedOutUser() {
    _activeTransfer?.cancelToken.cancel();
    _activeTransfer = null;
    _invitations = const <ReceivedInvitation>[];
    _isLoadingInvitations = false;
    _invitationsError = null;
    _respondingMemberId = null;
    _sharedItems = const <SharedWithMeItem>[];
    _currentSharedRoot = null;
    _sharedBreadcrumbs = const <FolderBreadcrumb>[];
    _folderChildren = const <DriveFileItem>[];
    _isLoadingShared = false;
    _isMutatingShared = false;
    _accessRevoked = false;
    _sharedError = null;
    _feedbackBanner = null;
    _safeNotify();
  }

  String _requireToken() {
    final token = _tokenProvider();
    if (token == null || token.isEmpty) {
      throw const AuthSessionExpiredException(
        'Sesi masuk Anda belum tersedia atau telah berakhir.',
        code: 'missing_session',
      );
    }
    return token;
  }

  // -----------------------------------------------------------------------
  // Owner Sharing & Status Management
  // -----------------------------------------------------------------------

  Future<ItemShareStatus> getItemShareStatus(String itemId) {
    return _sharingApi.getItemShareStatus(
      accessToken: _requireToken(),
      itemId: itemId,
    );
  }

  Future<ItemShareSummary> createShareAndInvite({
    required String itemId,
    required String recipientEmail,
    required List<SharePermission> permissions,
  }) {
    return _sharingApi.createShare(
      accessToken: _requireToken(),
      itemId: itemId,
      recipientEmail: recipientEmail,
      permissions: permissions,
    );
  }

  Future<ShareMemberInfo> inviteCollaborator({
    required String shareId,
    required String email,
    required List<SharePermission> permissions,
  }) {
    return _sharingApi.inviteMember(
      accessToken: _requireToken(),
      shareId: shareId,
      email: email,
      permissions: permissions,
    );
  }

  Future<ShareMemberInfo> updateCollaboratorPermissions({
    required String shareId,
    required String memberId,
    required List<SharePermission> permissions,
  }) {
    return _sharingApi.updateMemberPermissions(
      accessToken: _requireToken(),
      shareId: shareId,
      memberId: memberId,
      permissions: permissions,
    );
  }

  Future<String> removeCollaborator({
    required String shareId,
    required String memberId,
  }) {
    return _sharingApi.removeMember(
      accessToken: _requireToken(),
      shareId: shareId,
      memberId: memberId,
    );
  }

  Future<String> revokeShare(String shareId) {
    return _sharingApi.revokeShare(
      accessToken: _requireToken(),
      shareId: shareId,
    );
  }

  Future<ItemShareStatus> setItemPrivateStatus({
    required String itemId,
    required bool isPrivate,
  }) {
    return _sharingApi.updateItemSharingStatus(
      accessToken: _requireToken(),
      itemId: itemId,
      isPrivate: isPrivate,
    );
  }

  // -----------------------------------------------------------------------
  // Collaborator Invitations
  // -----------------------------------------------------------------------

  Future<void> loadInvitations({InvitationStatus? status}) async {
    _isLoadingInvitations = true;
    _invitationsError = null;
    _safeNotify();
    try {
      _invitations = await _sharingApi.listInvitations(
        accessToken: _requireToken(),
        status: status,
      );
    } on MultiDriveException catch (e) {
      _invitationsError = e.userMessage;
    } catch (_) {
      _invitationsError = 'Gagal memuat daftar undangan kolaborasi.';
    } finally {
      _isLoadingInvitations = false;
      _safeNotify();
    }
  }

  Future<bool> acceptInvitation(String memberId) async {
    return _respondToInvitation(memberId, accept: true);
  }

  Future<bool> rejectInvitation(String memberId) async {
    return _respondToInvitation(memberId, accept: false);
  }

  Future<bool> _respondToInvitation(
    String memberId, {
    required bool accept,
  }) async {
    if (_respondingMemberId != null) return false;
    _respondingMemberId = memberId;
    _invitationsError = null;
    _safeNotify();
    try {
      final updated = accept
          ? await _sharingApi.acceptInvitation(
              accessToken: _requireToken(),
              memberId: memberId,
            )
          : await _sharingApi.rejectInvitation(
              accessToken: _requireToken(),
              memberId: memberId,
            );
      _invitations = _invitations
          .map((item) => item.memberId == memberId ? updated : item)
          .toList(growable: false);
      _feedbackBanner = SharingBanner(
        message: accept
            ? 'Undangan untuk "${updated.namaItem}" diterima.'
            : 'Undangan untuk "${updated.namaItem}" ditolak.',
      );
      if (accept) {
        await loadSharedWithMe(silent: true);
      }
      return true;
    } on MultiDriveException catch (e) {
      _invitationsError = e.userMessage;
      return false;
    } finally {
      _respondingMemberId = null;
      _safeNotify();
    }
  }

  // -----------------------------------------------------------------------
  // Collaborator "Dibagikan kepada Saya" Browser
  // -----------------------------------------------------------------------

  Future<void> loadSharedWithMe({bool silent = false}) async {
    if (!silent) {
      _isLoadingShared = true;
      _sharedError = null;
      _accessRevoked = false;
      _safeNotify();
    }
    try {
      _sharedItems = await _sharingApi.listSharedWithMe(
        accessToken: _requireToken(),
      );
      _currentSharedRoot = null;
      _sharedBreadcrumbs = const <FolderBreadcrumb>[];
      _folderChildren = const <DriveFileItem>[];
      _sharedError = null;
      _accessRevoked = false;
    } on MultiDriveException catch (e) {
      _sharedError = e.userMessage;
    } catch (_) {
      _sharedError = 'Gagal memuat daftar item yang dibagikan.';
    } finally {
      _isLoadingShared = false;
      _safeNotify();
    }
  }

  Future<void> openSharedRoot(SharedWithMeItem rootItem) async {
    if (!rootItem.isFolder) return;
    _currentSharedRoot = rootItem;
    _sharedBreadcrumbs = <FolderBreadcrumb>[
      FolderBreadcrumb(
        itemId: rootItem.itemId,
        driveId: rootItem.driveId,
        accountEmail: rootItem.accountEmail,
        folderId: rootItem.providerItemId,
        name: rootItem.namaItem,
      ),
    ];
    await _loadCurrentSharedFolderChildren();
  }

  Future<void> openSharedSubfolder(DriveFileItem folder) async {
    if (!folder.isFolder || folder.itemId == null) return;
    if (_currentSharedRoot == null) return;
    _sharedBreadcrumbs = <FolderBreadcrumb>[
      ..._sharedBreadcrumbs,
      FolderBreadcrumb(
        itemId: folder.itemId,
        driveId: folder.driveId,
        accountEmail: folder.accountEmail,
        folderId: folder.fileId,
        name: folder.name,
      ),
    ];
    await _loadCurrentSharedFolderChildren();
  }

  Future<void> navigateSharedRoot() async {
    await loadSharedWithMe();
  }

  Future<void> navigateSharedBreadcrumb(int index) async {
    if (index < 0 || index >= _sharedBreadcrumbs.length) return;
    _sharedBreadcrumbs = _sharedBreadcrumbs.sublist(0, index + 1);
    await _loadCurrentSharedFolderChildren();
  }

  Future<void> navigateSharedUp() async {
    if (_sharedBreadcrumbs.length <= 1) {
      await loadSharedWithMe();
      return;
    }
    _sharedBreadcrumbs = _sharedBreadcrumbs.sublist(
      0,
      _sharedBreadcrumbs.length - 1,
    );
    await _loadCurrentSharedFolderChildren();
  }

  Future<void> refreshCurrentSharedView() async {
    if (_currentSharedRoot == null) {
      await loadSharedWithMe();
    } else {
      await _loadCurrentSharedFolderChildren();
    }
  }

  Future<void> _loadCurrentSharedFolderChildren() async {
    final fileApi = _fileApi;
    if (fileApi == null || _sharedBreadcrumbs.isEmpty) return;
    final activeFolder = _sharedBreadcrumbs.last;
    final parentItemId = activeFolder.itemId;
    if (parentItemId == null || parentItemId.isEmpty) return;

    _isLoadingShared = true;
    _sharedError = null;
    _accessRevoked = false;
    _safeNotify();

    try {
      final result = await fileApi.listItems(
        accessToken: _requireToken(),
        parentItemId: parentItemId,
      );
      _folderChildren = result.items;
    } on DrivePermissionException catch (e) {
      _accessRevoked = true;
      _sharedError = e.userMessage;
    } on MultiDriveException catch (e) {
      _sharedError = e.userMessage;
    } finally {
      _isLoadingShared = false;
      _safeNotify();
    }
  }

  Future<void> downloadSharedItem(
    DriveFileItem item, {
    GoogleWorkspaceExportFormat? exportFormat,
  }) async {
    final fileApi = _fileApi;
    final fileDialog = _fileDialog;
    if (fileApi == null || fileDialog == null || item.itemId == null) return;

    final suggestedName = exportFormat != null
        ? '${p.basenameWithoutExtension(item.name)}.${exportFormat.extension}'
        : item.name;
    final savePath = await fileDialog.pickSavePath(
      suggestedName: suggestedName,
      requiredExtension: exportFormat?.extension,
      typeLabel: exportFormat?.label,
    );
    if (savePath == null || savePath.trim().isEmpty) return;

    final cancelToken = TransferCancelToken();
    _activeTransfer = ActiveFileTransfer(
      id: SecurityTokenGenerator.generateUuidV4(),
      kind: exportFormat != null
          ? FileTransferKind.export
          : FileTransferKind.download,
      fileName: p.basename(savePath),
      accountEmail: item.ownerEmail ?? item.accountEmail,
      transferredBytes: 0,
      totalBytes: item.sizeBytes,
      cancelToken: cancelToken,
    );
    _safeNotify();

    try {
      await fileApi.downloadItem(
        accessToken: _requireToken(),
        itemId: item.itemId!,
        destinationFile: File(savePath),
        exportMimeType: exportFormat?.mimeType,
        expectedSizeBytes: item.sizeBytes,
        cancelToken: cancelToken,
        onProgress: (received, total) {
          final active = _activeTransfer;
          if (active == null || _disposed) return;
          _activeTransfer = active.copyWith(
            transferredBytes: received,
            totalBytes: total ?? active.totalBytes,
          );
          _safeNotify();
        },
      );
      _activeTransfer = null;
      _feedbackBanner = SharingBanner(
        message: 'File "${p.basename(savePath)}" berhasil diunduh.',
      );
    } on FileTransferCancelledException {
      _activeTransfer = null;
      _feedbackBanner = const SharingBanner(
        message: 'Proses unduh dibatalkan.',
      );
    } on DrivePermissionException catch (e) {
      _activeTransfer = null;
      _accessRevoked = true;
      _feedbackBanner = SharingBanner(message: e.userMessage, isError: true);
    } on MultiDriveException catch (e) {
      _activeTransfer = null;
      _feedbackBanner = SharingBanner(message: e.userMessage, isError: true);
    } finally {
      _safeNotify();
    }
  }

  Future<void> pickAndUploadToSharedFolder() async {
    final fileApi = _fileApi;
    final fileDialog = _fileDialog;
    final activeFolder =
        _sharedBreadcrumbs.isEmpty ? null : _sharedBreadcrumbs.last;
    if (fileApi == null ||
        fileDialog == null ||
        _currentSharedRoot == null ||
        activeFolder?.itemId == null) {
      return;
    }

    final picked = await fileDialog.pickFileToUpload();
    if (picked == null) return;

    final cancelToken = TransferCancelToken();
    _activeTransfer = ActiveFileTransfer(
      id: SecurityTokenGenerator.generateUuidV4(),
      kind: FileTransferKind.upload,
      fileName: picked.name,
      accountEmail: _currentSharedRoot!.ownerEmail,
      transferredBytes: 0,
      totalBytes: picked.sizeBytes,
      cancelToken: cancelToken,
    );
    _safeNotify();

    try {
      await fileApi.uploadFile(
        accessToken: _requireToken(),
        driveId: _currentSharedRoot!.driveId,
        localFile: File(picked.path),
        fileName: picked.name,
        mimeType: 'application/octet-stream',
        parentItemId: activeFolder!.itemId,
        cancelToken: cancelToken,
        onProgress: (sent, total) {
          final active = _activeTransfer;
          if (active == null || _disposed) return;
          _activeTransfer = active.copyWith(
            transferredBytes: sent,
            totalBytes: total ?? active.totalBytes,
          );
          _safeNotify();
        },
      );
      _activeTransfer = null;
      _feedbackBanner = SharingBanner(
        message: 'File "${picked.name}" berhasil diunggah ke folder bersama.',
      );
      await _loadCurrentSharedFolderChildren();
    } on FileTransferCancelledException {
      _activeTransfer = null;
      _feedbackBanner = const SharingBanner(
        message: 'Proses unggah dibatalkan.',
      );
    } on MultiDriveException catch (e) {
      _activeTransfer = null;
      _feedbackBanner = SharingBanner(message: e.userMessage, isError: true);
    } finally {
      _safeNotify();
    }
  }

  Future<void> deleteSharedChildItem(DriveFileItem item) async {
    final fileApi = _fileApi;
    if (fileApi == null || item.itemId == null) return;
    _isMutatingShared = true;
    _safeNotify();
    try {
      final msg = await fileApi.trashItem(
        accessToken: _requireToken(),
        itemId: item.itemId!,
      );
      _feedbackBanner = SharingBanner(message: msg);
      await _loadCurrentSharedFolderChildren();
    } on MultiDriveException catch (e) {
      _feedbackBanner = SharingBanner(message: e.userMessage, isError: true);
    } finally {
      _isMutatingShared = false;
      _safeNotify();
    }
  }

  void cancelActiveTransfer() {
    _activeTransfer?.cancelToken.cancel();
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _activeTransfer?.cancelToken.cancel();
    super.dispose();
  }
}
