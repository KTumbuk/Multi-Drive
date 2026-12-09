import '../../file_explorer/domain/drive_file_item.dart';

/// Canonical collaborator permissions supported by Multi Drive.
enum SharePermission {
  view('view', 'Lihat & Unduh'),
  upload('upload', 'Unggah'),
  delete('delete', 'Hapus');

  const SharePermission(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static SharePermission? tryFromWire(String value) {
    final normalized = value.trim().toLowerCase();
    for (final perm in SharePermission.values) {
      if (perm.wireValue == normalized) {
        return perm;
      }
    }
    return null;
  }

  static List<SharePermission> parseList(Iterable<dynamic>? raw) {
    if (raw == null) return const <SharePermission>[];
    final parsed = <SharePermission>{};
    for (final item in raw) {
      final perm = tryFromWire(item.toString());
      if (perm != null) {
        parsed.add(perm);
      }
    }
    return SharePermission.values
        .where(parsed.contains)
        .toList(growable: false);
  }

  static String formatSummary(List<SharePermission> permissions) {
    if (permissions.isEmpty) return 'Tidak ada izin';
    return permissions.map((p) => p.label).join(' · ');
  }
}

/// Lifecycle state of a collaborator invitation in `share_members`.
enum InvitationStatus {
  pending('pending', 'Menunggu'),
  accepted('accepted', 'Diterima'),
  rejected('rejected', 'Ditolak'),
  revoked('revoked', 'Dicabut');

  const InvitationStatus(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static InvitationStatus fromWire(String? value) {
    final normalized = (value ?? '').trim().toLowerCase();
    for (final status in InvitationStatus.values) {
      if (status.wireValue == normalized) {
        return status;
      }
    }
    return InvitationStatus.pending;
  }
}

final class ShareMemberInfo {
  const ShareMemberInfo({
    required this.memberId,
    required this.shareId,
    required this.userId,
    required this.nama,
    required this.email,
    required this.permission,
    required this.permissions,
    required this.invitationStatus,
    required this.invitedAt,
    this.respondedAt,
    required this.updatedAt,
  });

  final String memberId;
  final String shareId;
  final String userId;
  final String nama;
  final String email;
  final String permission;
  final List<SharePermission> permissions;
  final InvitationStatus invitationStatus;
  final DateTime invitedAt;
  final DateTime? respondedAt;
  final DateTime updatedAt;

  bool get isActiveOrPending =>
      invitationStatus == InvitationStatus.pending ||
      invitationStatus == InvitationStatus.accepted;

  factory ShareMemberInfo.fromJson(Map<String, dynamic> json) {
    return ShareMemberInfo(
      memberId: json['member_id'].toString(),
      shareId: json['share_id'].toString(),
      userId: json['user_id'].toString(),
      nama: json['nama']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      permission: json['permission']?.toString() ?? 'view',
      permissions: SharePermission.parseList(
        json['permissions'] as List<dynamic>?,
      ),
      invitationStatus: InvitationStatus.fromWire(
        json['invitation_status']?.toString(),
      ),
      invitedAt: DateTime.parse(json['invited_at'].toString()).toUtc(),
      respondedAt: json['responded_at'] != null
          ? DateTime.tryParse(json['responded_at'].toString())?.toUtc()
          : null,
      updatedAt: DateTime.parse(json['updated_at'].toString()).toUtc(),
    );
  }
}

final class ItemShareSummary {
  const ItemShareSummary({
    required this.shareId,
    required this.itemId,
    required this.namaItem,
    required this.tipeItem,
    required this.ownerId,
    required this.ownerName,
    required this.ownerEmail,
    required this.isPrivate,
    required this.isActive,
    required this.sharedAt,
    required this.members,
  });

  final String shareId;
  final String itemId;
  final String namaItem;
  final String tipeItem;
  final String ownerId;
  final String ownerName;
  final String ownerEmail;
  final bool isPrivate;
  final bool isActive;
  final DateTime sharedAt;
  final List<ShareMemberInfo> members;

  bool get isFolder => tipeItem == 'folder';

  factory ItemShareSummary.fromJson(Map<String, dynamic> json) {
    final rawMembers = json['members'] as List<dynamic>? ?? const <dynamic>[];
    return ItemShareSummary(
      shareId: json['share_id'].toString(),
      itemId: json['item_id'].toString(),
      namaItem: json['nama_item']?.toString() ?? '',
      tipeItem: json['tipe_item']?.toString() ?? 'file',
      ownerId: json['owner_id'].toString(),
      ownerName: json['owner_name']?.toString() ?? '',
      ownerEmail: json['owner_email']?.toString() ?? '',
      isPrivate: json['is_private'] == true,
      isActive: json['is_active'] == true,
      sharedAt: DateTime.parse(json['shared_at'].toString()).toUtc(),
      members: rawMembers
          .whereType<Map<String, dynamic>>()
          .map(ShareMemberInfo.fromJson)
          .toList(growable: false),
    );
  }
}

final class ItemShareStatus {
  const ItemShareStatus({
    required this.itemId,
    required this.namaItem,
    required this.tipeItem,
    required this.isPrivate,
    this.activeShare,
  });

  final String itemId;
  final String namaItem;
  final String tipeItem;
  final bool isPrivate;
  final ItemShareSummary? activeShare;

  bool get isFolder => tipeItem == 'folder';

  factory ItemShareStatus.fromJson(Map<String, dynamic> json) {
    final rawShare = json['active_share'];
    return ItemShareStatus(
      itemId: json['item_id'].toString(),
      namaItem: json['nama_item']?.toString() ?? '',
      tipeItem: json['tipe_item']?.toString() ?? 'file',
      isPrivate: json['is_private'] == true,
      activeShare: rawShare is Map<String, dynamic>
          ? ItemShareSummary.fromJson(rawShare)
          : null,
    );
  }
}

final class ReceivedInvitation {
  const ReceivedInvitation({
    required this.memberId,
    required this.shareId,
    required this.itemId,
    required this.namaItem,
    required this.tipeItem,
    required this.mimeType,
    required this.ownerId,
    required this.ownerName,
    required this.ownerEmail,
    required this.provider,
    required this.accountEmail,
    required this.permission,
    required this.permissions,
    required this.invitationStatus,
    required this.invitedAt,
    this.respondedAt,
    required this.shareIsActive,
  });

  final String memberId;
  final String shareId;
  final String itemId;
  final String namaItem;
  final String tipeItem;
  final String mimeType;
  final String ownerId;
  final String ownerName;
  final String ownerEmail;
  final String provider;
  final String accountEmail;
  final String permission;
  final List<SharePermission> permissions;
  final InvitationStatus invitationStatus;
  final DateTime invitedAt;
  final DateTime? respondedAt;
  final bool shareIsActive;

  bool get isFolder => tipeItem == 'folder';
  bool get isActionablePending =>
      invitationStatus == InvitationStatus.pending && shareIsActive;

  factory ReceivedInvitation.fromJson(Map<String, dynamic> json) {
    return ReceivedInvitation(
      memberId: json['member_id'].toString(),
      shareId: json['share_id'].toString(),
      itemId: json['item_id'].toString(),
      namaItem: json['nama_item']?.toString() ?? '',
      tipeItem: json['tipe_item']?.toString() ?? 'file',
      mimeType: json['mime_type']?.toString() ?? 'application/octet-stream',
      ownerId: json['owner_id'].toString(),
      ownerName: json['owner_name']?.toString() ?? '',
      ownerEmail: json['owner_email']?.toString() ?? '',
      provider: json['provider']?.toString() ?? 'google_drive',
      accountEmail: json['account_email']?.toString() ?? '',
      permission: json['permission']?.toString() ?? 'view',
      permissions: SharePermission.parseList(
        json['permissions'] as List<dynamic>?,
      ),
      invitationStatus: InvitationStatus.fromWire(
        json['invitation_status']?.toString(),
      ),
      invitedAt: DateTime.parse(json['invited_at'].toString()).toUtc(),
      respondedAt: json['responded_at'] != null
          ? DateTime.tryParse(json['responded_at'].toString())?.toUtc()
          : null,
      shareIsActive: json['share_is_active'] == true,
    );
  }
}

final class SharedWithMeItem {
  const SharedWithMeItem({
    required this.itemId,
    required this.shareId,
    required this.memberId,
    required this.driveId,
    required this.providerItemId,
    required this.namaItem,
    required this.tipeItem,
    required this.mimeType,
    this.ukuranFile,
    required this.ownerId,
    required this.ownerName,
    required this.ownerEmail,
    required this.provider,
    required this.accountEmail,
    required this.sharedAt,
    this.acceptedAt,
    required this.permission,
    required this.permissions,
    required this.capabilities,
  });

  final String itemId;
  final String shareId;
  final String memberId;
  final String driveId;
  final String providerItemId;
  final String namaItem;
  final String tipeItem;
  final String mimeType;
  final int? ukuranFile;
  final String ownerId;
  final String ownerName;
  final String ownerEmail;
  final String provider;
  final String accountEmail;
  final DateTime sharedAt;
  final DateTime? acceptedAt;
  final String permission;
  final List<SharePermission> permissions;
  final DriveFileCapabilities capabilities;

  bool get isFolder => tipeItem == 'folder';

  bool get canUpload => permissions.contains(SharePermission.upload);
  bool get canDelete => permissions.contains(SharePermission.delete);

  DriveFileItem toDriveFileItem() {
    return DriveFileItem(
      itemId: itemId,
      driveId: driveId,
      accountEmail: accountEmail,
      fileId: providerItemId,
      name: namaItem,
      mimeType: mimeType,
      sizeBytes: ukuranFile,
      modifiedTime: acceptedAt ?? sharedAt,
      shared: true,
      ownedByMe: false,
      isPrivate: false,
      ownerName: ownerName,
      ownerEmail: ownerEmail,
      collaboratorPermissions: permissions.map((p) => p.wireValue).toList(),
      isSharedAccess: true,
      sharedRootItemId: itemId,
      capabilities: capabilities,
    );
  }

  factory SharedWithMeItem.fromJson(Map<String, dynamic> json) {
    final rawSize = json['ukuran_file'];
    int? parsedSize;
    if (rawSize is int) {
      parsedSize = rawSize;
    } else if (rawSize is num) {
      parsedSize = rawSize.toInt();
    }
    final capsRaw = json['capabilities'];
    final caps = capsRaw is Map<String, dynamic>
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

    return SharedWithMeItem(
      itemId: json['item_id'].toString(),
      shareId: json['share_id'].toString(),
      memberId: json['member_id'].toString(),
      driveId: json['drive_id'].toString(),
      providerItemId: json['provider_item_id']?.toString() ?? '',
      namaItem: json['nama_item']?.toString() ?? '',
      tipeItem: json['tipe_item']?.toString() ?? 'file',
      mimeType: json['mime_type']?.toString() ?? 'application/octet-stream',
      ukuranFile: parsedSize,
      ownerId: json['owner_id'].toString(),
      ownerName: json['owner_name']?.toString() ?? '',
      ownerEmail: json['owner_email']?.toString() ?? '',
      provider: json['provider']?.toString() ?? 'google_drive',
      accountEmail: json['account_email']?.toString() ?? '',
      sharedAt: DateTime.parse(json['shared_at'].toString()).toUtc(),
      acceptedAt: json['accepted_at'] != null
          ? DateTime.tryParse(json['accepted_at'].toString())?.toUtc()
          : null,
      permission: json['permission']?.toString() ?? 'view',
      permissions: SharePermission.parseList(
        json['permissions'] as List<dynamic>?,
      ),
      capabilities: caps,
    );
  }
}
