import '../../../core/utils/file_formatters.dart';
import '../../connected_drives/domain/drive_account.dart';

/// Actual Google Drive permissions reported by `files.capabilities`.
final class DriveFileCapabilities {
  const DriveFileCapabilities({
    this.canEdit = false,
    this.canRename = false,
    this.canDelete = false,
    this.canTrash = false,
    this.canMoveItemWithinDrive = false,
    this.canAddChildren = false,
    this.canDownload = false,
  });

  final bool canEdit;
  final bool canRename;
  final bool canDelete;
  final bool canTrash;
  final bool canMoveItemWithinDrive;
  final bool canAddChildren;
  final bool canDownload;

  factory DriveFileCapabilities.fromJson(Map<String, Object?>? json) {
    if (json == null) {
      return const DriveFileCapabilities();
    }
    return DriveFileCapabilities(
      canEdit: json['canEdit'] == true,
      canRename: json['canRename'] == true,
      canDelete: json['canDelete'] == true,
      canTrash: json['canTrash'] == true,
      canMoveItemWithinDrive: json['canMoveItemWithinDrive'] == true,
      canAddChildren: json['canAddChildren'] == true,
      canDownload: json['canDownload'] == true,
    );
  }
}

/// Supported export format for native Google Workspace documents.
final class GoogleWorkspaceExportFormat {
  const GoogleWorkspaceExportFormat({
    required this.label,
    required this.extension,
    required this.mimeType,
  });

  final String label;
  final String extension;
  final String mimeType;
}

/// Real cloud file or folder item scoped to its owning connected Multi Drive account.
///
/// Always identify items using the combination of [driveId] and [fileId]
/// ([compositeId]); never treat [fileId] alone as globally unique across accounts.
final class DriveFileItem {
  const DriveFileItem({
    required this.driveId,
    required this.accountEmail,
    required this.fileId,
    required this.name,
    required this.mimeType,
    this.provider = DriveProvider.googleDrive,
    this.itemId,
    this.sizeBytes,
    this.modifiedTime,
    this.trashedTime,
    this.parents = const <String>[],
    this.iconLink,
    this.thumbnailLink,
    this.shared = false,
    this.ownedByMe = true,
    this.isPrivate = true,
    this.trashed = false,
    this.webViewLink,
    this.ownerName,
    this.ownerEmail,
    this.collaboratorPermissions = const <String>[],
    this.isSharedAccess = false,
    this.sharedRootItemId,
    this.capabilities = const DriveFileCapabilities(),
  });

  static const String folderMimeType = FileFormatters.googleFolderMimeType;
  static const String googleDocMimeType =
      'application/vnd.google-apps.document';
  static const String googleSheetMimeType =
      'application/vnd.google-apps.spreadsheet';
  static const String googleSlidesMimeType =
      'application/vnd.google-apps.presentation';
  static const String googleDrawingMimeType =
      'application/vnd.google-apps.drawing';

  final String? itemId;
  final DriveProvider provider;
  final String driveId;
  final String accountEmail;
  final String fileId;
  final String name;
  final String mimeType;
  final int? sizeBytes;
  final DateTime? modifiedTime;
  final DateTime? trashedTime;
  final List<String> parents;
  final String? iconLink;
  final String? thumbnailLink;
  final bool shared;
  final bool ownedByMe;
  final bool isPrivate;
  final bool trashed;
  final String? webViewLink;
  final String? ownerName;
  final String? ownerEmail;
  final List<String> collaboratorPermissions;
  final bool isSharedAccess;
  final String? sharedRootItemId;
  final DriveFileCapabilities capabilities;

  /// Composite local identifier pairing internal account ID and provider file ID.
  String get compositeId => '$driveId::$fileId';

  bool get isFolder => mimeType == folderMimeType;

  bool get isGoogleWorkspaceDocument =>
      mimeType.startsWith('application/vnd.google-apps.') && !isFolder;

  String get typeLabel => FileFormatters.friendlyTypeLabel(mimeType);

  /// Export options for native Google Workspace files (Docs, Sheets, Slides, Drawings).
  List<GoogleWorkspaceExportFormat> get exportFormats {
    return switch (mimeType) {
      googleDocMimeType => const <GoogleWorkspaceExportFormat>[
          GoogleWorkspaceExportFormat(
            label: 'Microsoft Word (.docx)',
            extension: 'docx',
            mimeType:
                'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
          ),
          GoogleWorkspaceExportFormat(
            label: 'Dokumen PDF (.pdf)',
            extension: 'pdf',
            mimeType: 'application/pdf',
          ),
        ],
      googleSheetMimeType => const <GoogleWorkspaceExportFormat>[
          GoogleWorkspaceExportFormat(
            label: 'Microsoft Excel (.xlsx)',
            extension: 'xlsx',
            mimeType:
                'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          ),
          GoogleWorkspaceExportFormat(
            label: 'Dokumen PDF (.pdf)',
            extension: 'pdf',
            mimeType: 'application/pdf',
          ),
        ],
      googleSlidesMimeType => const <GoogleWorkspaceExportFormat>[
          GoogleWorkspaceExportFormat(
            label: 'Microsoft PowerPoint (.pptx)',
            extension: 'pptx',
            mimeType:
                'application/vnd.openxmlformats-officedocument.presentationml.presentation',
          ),
          GoogleWorkspaceExportFormat(
            label: 'Dokumen PDF (.pdf)',
            extension: 'pdf',
            mimeType: 'application/pdf',
          ),
        ],
      googleDrawingMimeType => const <GoogleWorkspaceExportFormat>[
          GoogleWorkspaceExportFormat(
            label: 'Gambar PNG (.png)',
            extension: 'png',
            mimeType: 'image/png',
          ),
          GoogleWorkspaceExportFormat(
            label: 'Dokumen PDF (.pdf)',
            extension: 'pdf',
            mimeType: 'application/pdf',
          ),
        ],
      _ => const <GoogleWorkspaceExportFormat>[],
    };
  }

  /// True if the item can be downloaded directly or exported in a supported format.
  bool get isDownloadableOrExportable {
    if (isFolder || !capabilities.canDownload) {
      return false;
    }
    if (isGoogleWorkspaceDocument) {
      return exportFormats.isNotEmpty;
    }
    return true;
  }

  factory DriveFileItem.fromGoogleJson(
    Map<String, Object?> json, {
    required String driveId,
    required String accountEmail,
  }) {
    final rawSize = json['size'];
    int? parsedSize;
    if (rawSize is int) {
      parsedSize = rawSize;
    } else if (rawSize is String && rawSize.isNotEmpty) {
      parsedSize = int.tryParse(rawSize);
    }

    final rawModified = json['modifiedTime'] as String?;
    final parsedModified = rawModified != null && rawModified.isNotEmpty
        ? DateTime.tryParse(rawModified)?.toUtc()
        : null;

    final rawParents = json['parents'];
    final parents = rawParents is List
        ? rawParents.whereType<String>().toList(growable: false)
        : const <String>[];

    final capabilitiesMap = json['capabilities'] is Map<String, Object?>
        ? json['capabilities']! as Map<String, Object?>
        : null;

    return DriveFileItem(
      driveId: driveId,
      accountEmail: accountEmail,
      fileId: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '(Tanpa Nama)',
      mimeType: json['mimeType'] as String? ?? 'application/octet-stream',
      sizeBytes: parsedSize,
      modifiedTime: parsedModified,
      parents: parents,
      iconLink: json['iconLink'] as String?,
      thumbnailLink: json['thumbnailLink'] as String?,
      shared: json['shared'] == true,
      ownedByMe: json['ownedByMe'] == true,
      trashed: json['trashed'] == true,
      webViewLink: json['webViewLink'] as String?,
      capabilities: DriveFileCapabilities.fromJson(capabilitiesMap),
    );
  }

  /// Parses normalized file/folder metadata returned by the Ubuntu Multi Drive backend.
  factory DriveFileItem.fromBackendJson(Map<String, dynamic> json) {
    final rawSize = json['ukuran_file'];
    int? parsedSize;
    if (rawSize is int) {
      parsedSize = rawSize;
    } else if (rawSize is num) {
      parsedSize = rawSize.toInt();
    } else if (rawSize is String && rawSize.isNotEmpty) {
      parsedSize = int.tryParse(rawSize);
    }

    final rawModified = json['updated_at']?.toString();
    final parsedModified = rawModified != null && rawModified.isNotEmpty
        ? DateTime.tryParse(rawModified)?.toUtc()
        : null;

    final rawTrashedAt = json['trashed_at']?.toString();
    final parsedTrashedAt = rawTrashedAt != null && rawTrashedAt.isNotEmpty
        ? DateTime.tryParse(rawTrashedAt)?.toUtc()
        : null;

    final rawParents = json['parents'];
    final parents = rawParents is List
        ? rawParents.whereType<String>().toList(growable: false)
        : const <String>[];

    final capsRaw = json['capabilities'];
    final capabilities = capsRaw is Map<String, dynamic>
        ? DriveFileCapabilities(
            canEdit: capsRaw['can_edit'] == true,
            canRename: capsRaw['can_rename'] == true,
            canDelete: capsRaw['can_delete'] == true,
            canTrash: capsRaw['can_trash'] == true,
            canMoveItemWithinDrive:
                capsRaw['can_move_item_within_drive'] == true,
            canAddChildren: capsRaw['can_add_children'] == true,
            canDownload: capsRaw['can_download'] == true,
          )
        : const DriveFileCapabilities();

    final tipe = json['tipe_item']?.toString().toLowerCase() ?? 'file';
    final mimeType = json['mime_type']?.toString().trim() ??
        (tipe == 'folder' ? folderMimeType : 'application/octet-stream');

    final rawPerms = json['collaborator_permissions'];
    final collaboratorPermissions = rawPerms is List
        ? rawPerms.whereType<String>().toList(growable: false)
        : const <String>[];

    final providerRaw = json['provider']?.toString().trim();
    DriveProvider resolvedProvider = DriveProvider.googleDrive;
    if (providerRaw != null && providerRaw.isNotEmpty) {
      try {
        resolvedProvider = DriveProvider.fromStorageKey(providerRaw);
      } catch (_) {}
    }

    return DriveFileItem(
      itemId: json['item_id']?.toString().trim(),
      provider: resolvedProvider,
      driveId: json['drive_id']?.toString().trim() ?? '',
      accountEmail: json['account_email']?.toString().trim() ?? '',
      fileId: json['provider_item_id']?.toString().trim() ?? '',
      name: json['nama_item']?.toString() ?? '(Tanpa Nama)',
      mimeType: mimeType,
      sizeBytes: parsedSize,
      modifiedTime: parsedModified,
      trashedTime: parsedTrashedAt,
      parents: parents,
      shared: json['shared'] == true,
      ownedByMe: json['owned_by_me'] != false,
      isPrivate: json['is_private'] != false,
      trashed: json['trashed'] == true,
      webViewLink: json['web_view_link']?.toString(),
      ownerName: json['owner_name']?.toString(),
      ownerEmail: json['owner_email']?.toString(),
      collaboratorPermissions: collaboratorPermissions,
      isSharedAccess: json['is_shared_access'] == true,
      sharedRootItemId: json['shared_root_item_id']?.toString(),
      capabilities: capabilities,
    );
  }
}
