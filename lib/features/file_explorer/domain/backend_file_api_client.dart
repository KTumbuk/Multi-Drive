import 'dart:io';

import 'drive_file_item.dart';
import 'drive_file_query.dart';
import 'file_transfer_state.dart';

/// Contract for centralized Multi Drive backend File Explorer & Search APIs.
///
/// Always authenticates with the Multi Drive user's Bearer session token and
/// never touches provider OAuth credentials directly.
abstract interface class BackendFileApiClient {
  Future<AggregatedFileListResult> listItems({
    required String accessToken,
    String? driveId,
    String? parentItemId,
    String? parentProviderId,
    bool sharedWithMe = false,
    bool foldersOnly = false,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  });

  Future<AggregatedFileListResult> searchItems({
    required String accessToken,
    required String query,
    String? driveId,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  });

  Future<List<FolderBreadcrumb>> getBreadcrumbs({
    required String accessToken,
    required String itemId,
  });

  Future<DriveFileItem> createFolder({
    required String accessToken,
    String? driveId,
    required String name,
    String? parentItemId,
    String? parentProviderId,
  });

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
  });

  Future<void> downloadItem({
    required String accessToken,
    required String itemId,
    required File destinationFile,
    String? exportMimeType,
    int? expectedSizeBytes,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  });

  Future<DriveFileItem> renameItem({
    required String accessToken,
    required String itemId,
    required String newName,
  });

  Future<DriveFileItem> moveItem({
    required String accessToken,
    required String itemId,
    String? destinationParentItemId,
    String? destinationParentProviderId,
  });

  Future<String> trashItem({
    required String accessToken,
    required String itemId,
  });
}
