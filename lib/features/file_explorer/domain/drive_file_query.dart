import 'drive_file_item.dart';

/// Top-level File Explorer view section.
enum DriveBrowserSection {
  myDrive('Drive Saya'),
  sharedWithMe('Dibagikan dengan Saya');

  const DriveBrowserSection(this.label);

  final String label;
}

/// Supported file list sorting columns.
enum DriveSortField {
  name('Nama'),
  modifiedTime('Tanggal Diubah'),
  size('Ukuran File'),
  type('Tipe File');

  const DriveSortField(this.label);

  final String label;
}

enum DriveSortOrder {
  ascending,
  descending,
}

/// Represents one folder hop in the File Explorer breadcrumb path.
final class FolderBreadcrumb {
  const FolderBreadcrumb({
    required this.driveId,
    required this.accountEmail,
    required this.folderId,
    required this.name,
    this.itemId,
  });

  final String? itemId;
  final String driveId;
  final String accountEmail;
  final String folderId;
  final String name;
}

/// Paginated response for a single account's file listing query.
final class DriveFileListPage {
  const DriveFileListPage({
    required this.items,
    this.nextPageToken,
  });

  final List<DriveFileItem> items;
  final String? nextPageToken;

  bool get hasMore => nextPageToken != null && nextPageToken!.isNotEmpty;
}

/// Partial failure reported for one account during multi-account aggregation
/// so other accounts' files remain visible and usable.
final class AccountListingFailure {
  const AccountListingFailure({
    required this.driveId,
    required this.accountEmail,
    required this.message,
    required this.requiresReauth,
  });

  final String driveId;
  final String accountEmail;
  final String message;
  final bool requiresReauth;
}

/// Result of listing or searching files across one or all connected accounts.
final class AggregatedFileListResult {
  const AggregatedFileListResult({
    required this.items,
    required this.nextPageTokensByDriveId,
    this.accountFailures = const <AccountListingFailure>[],
  });

  final List<DriveFileItem> items;
  final Map<String, String> nextPageTokensByDriveId;
  final List<AccountListingFailure> accountFailures;

  bool get hasMore => nextPageTokensByDriveId.isNotEmpty;
}
