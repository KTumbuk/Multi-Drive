import 'dart:io';

import 'drive_file_item.dart';
import 'drive_file_query.dart';
import 'file_transfer_state.dart';

/// Provider-facing gateway for Google Drive API v3 file operations.
///
/// Every call takes an explicit [accessToken] obtained for one specific
/// connected account, keeping token isolation explicit at every boundary.
abstract interface class DriveFilesGateway {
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
  });

  Future<DriveFileItem> getFile({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String fileId,
  });

  Future<DriveFileItem> createFolder({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String name,
    String? parentFolderId,
  });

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
  });

  Future<void> downloadBinaryFile({
    required String accessToken,
    required String fileId,
    required File destinationFile,
    int? expectedSizeBytes,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  });

  Future<void> exportGoogleWorkspaceFile({
    required String accessToken,
    required String fileId,
    required String exportMimeType,
    required File destinationFile,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  });

  Future<DriveFileItem> renameItem({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String fileId,
    required String newName,
  });

  Future<DriveFileItem> moveItem({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String fileId,
    required String newParentFolderId,
    required List<String> previousParentIds,
  });

  Future<void> moveToTrash({
    required String accessToken,
    required String fileId,
  });
}
