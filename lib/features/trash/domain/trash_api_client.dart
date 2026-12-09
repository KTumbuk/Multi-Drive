import '../../file_explorer/domain/drive_file_item.dart';
import '../../file_explorer/domain/drive_file_query.dart';

/// Contract for Multi Drive backend Trash ("Sampah") management endpoints.
abstract interface class TrashApiClient {
  Future<AggregatedFileListResult> listTrashedItems({
    required String accessToken,
    String? driveId,
    String? searchQuery,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  });

  Future<DriveFileItem> restoreItem({
    required String accessToken,
    required String itemId,
  });

  Future<String> deleteItemPermanently({
    required String accessToken,
    required String itemId,
  });

  Future<String> emptyTrash({
    required String accessToken,
    String? driveId,
  });
}
