/// Domain models for Owner Guest download links and claim history (Milestone 7).
enum GuestLinkStatus {
  active,
  exhausted,
  revoked,
  fileUnavailable;

  static GuestLinkStatus fromApi(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'active':
        return GuestLinkStatus.active;
      case 'exhausted':
        return GuestLinkStatus.exhausted;
      case 'revoked':
        return GuestLinkStatus.revoked;
      case 'file_unavailable':
        return GuestLinkStatus.fileUnavailable;
      default:
        return GuestLinkStatus.revoked;
    }
  }

  String get indonesianLabel {
    switch (this) {
      case GuestLinkStatus.active:
        return 'Aktif';
      case GuestLinkStatus.exhausted:
        return 'Habis';
      case GuestLinkStatus.revoked:
        return 'Dicabut';
      case GuestLinkStatus.fileUnavailable:
        return 'File Tidak Tersedia';
    }
  }
}

class GuestLinkSummary {
  const GuestLinkSummary({
    required this.linkId,
    required this.itemId,
    required this.namaItem,
    required this.tipeItem,
    required this.batasUnduhan,
    required this.jumlahUnduhan,
    required this.remainingClaims,
    required this.isActive,
    required this.status,
    required this.createdAt,
    required this.totalDownloadEvents,
    this.mimeType,
    this.ukuranFile,
    this.accountEmail,
    this.revokedAt,
  });

  final String linkId;
  final String itemId;
  final String namaItem;
  final String tipeItem;
  final String? mimeType;
  final int? ukuranFile;
  final String? accountEmail;
  final int batasUnduhan;
  final int jumlahUnduhan;
  final int remainingClaims;
  final bool isActive;
  final GuestLinkStatus status;
  final DateTime createdAt;
  final DateTime? revokedAt;
  final int totalDownloadEvents;

  factory GuestLinkSummary.fromJson(Map<String, dynamic> json) {
    return GuestLinkSummary(
      linkId: json['link_id'] as String,
      itemId: json['item_id'] as String,
      namaItem: json['nama_item'] as String? ?? 'File',
      tipeItem: json['tipe_item'] as String? ?? 'file',
      mimeType: json['mime_type'] as String?,
      ukuranFile: (json['ukuran_file'] as num?)?.toInt(),
      accountEmail: json['account_email'] as String?,
      batasUnduhan: (json['batas_unduhan'] as num).toInt(),
      jumlahUnduhan: (json['jumlah_unduhan'] as num).toInt(),
      remainingClaims: (json['remaining_claims'] as num).toInt(),
      isActive: json['is_active'] as bool? ?? false,
      status: GuestLinkStatus.fromApi(json['status'] as String? ?? 'revoked'),
      createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
      revokedAt: json['revoked_at'] != null
          ? DateTime.parse(json['revoked_at'] as String).toLocal()
          : null,
      totalDownloadEvents:
          (json['total_download_events'] as num?)?.toInt() ?? 0,
    );
  }
}

class CreatedGuestLink extends GuestLinkSummary {
  const CreatedGuestLink({
    required super.linkId,
    required super.itemId,
    required super.namaItem,
    required super.tipeItem,
    required super.batasUnduhan,
    required super.jumlahUnduhan,
    required super.remainingClaims,
    required super.isActive,
    required super.status,
    required super.createdAt,
    required super.totalDownloadEvents,
    required this.publicUrl,
    super.mimeType,
    super.ukuranFile,
    super.accountEmail,
    super.revokedAt,
  });

  final String publicUrl;

  factory CreatedGuestLink.fromJson(Map<String, dynamic> json) {
    final summary = GuestLinkSummary.fromJson(json);
    return CreatedGuestLink(
      linkId: summary.linkId,
      itemId: summary.itemId,
      namaItem: summary.namaItem,
      tipeItem: summary.tipeItem,
      mimeType: summary.mimeType,
      ukuranFile: summary.ukuranFile,
      accountEmail: summary.accountEmail,
      batasUnduhan: summary.batasUnduhan,
      jumlahUnduhan: summary.jumlahUnduhan,
      remainingClaims: summary.remainingClaims,
      isActive: summary.isActive,
      status: summary.status,
      createdAt: summary.createdAt,
      revokedAt: summary.revokedAt,
      totalDownloadEvents: summary.totalDownloadEvents,
      publicUrl: json['public_url'] as String,
    );
  }
}

class GuestDownloadEvent {
  const GuestDownloadEvent({
    required this.eventId,
    required this.eventStatus,
    required this.attemptedAt,
    this.detail,
  });

  final String eventId;
  final String eventStatus;
  final DateTime attemptedAt;
  final String? detail;

  factory GuestDownloadEvent.fromJson(Map<String, dynamic> json) {
    return GuestDownloadEvent(
      eventId: json['event_id'] as String,
      eventStatus: json['event_status'] as String? ?? 'download_started',
      attemptedAt: DateTime.parse(json['attempted_at'] as String).toLocal(),
      detail: json['detail'] as String?,
    );
  }
}

class GuestClaimLogItem {
  const GuestClaimLogItem({
    required this.logId,
    required this.linkId,
    required this.namaGuest,
    required this.claimedAt,
    required this.status,
    required this.downloadCount,
    this.lastDownloadedAt,
    this.failureReason,
    this.downloadEvents = const <GuestDownloadEvent>[],
  });

  final String logId;
  final String linkId;
  final String namaGuest;
  final DateTime claimedAt;
  final String status;
  final int downloadCount;
  final DateTime? lastDownloadedAt;
  final String? failureReason;
  final List<GuestDownloadEvent> downloadEvents;

  factory GuestClaimLogItem.fromJson(Map<String, dynamic> json) {
    final rawEvents = json['download_events'] as List<dynamic>? ?? const [];
    return GuestClaimLogItem(
      logId: json['log_id'] as String,
      linkId: json['link_id'] as String,
      namaGuest: json['nama_guest'] as String? ?? 'Guest',
      claimedAt: DateTime.parse(json['claimed_at'] as String).toLocal(),
      status: json['status'] as String? ?? 'claimed',
      downloadCount: (json['download_count'] as num?)?.toInt() ?? 0,
      lastDownloadedAt: json['last_downloaded_at'] != null
          ? DateTime.parse(json['last_downloaded_at'] as String).toLocal()
          : null,
      failureReason: json['failure_reason'] as String?,
      downloadEvents: rawEvents
          .whereType<Map<String, dynamic>>()
          .map(GuestDownloadEvent.fromJson)
          .toList(growable: false),
    );
  }
}

class GuestClaimLogPage {
  const GuestClaimLogPage({
    required this.link,
    required this.items,
    required this.total,
    required this.limit,
    required this.offset,
    required this.hasMore,
  });

  final GuestLinkSummary link;
  final List<GuestClaimLogItem> items;
  final int total;
  final int limit;
  final int offset;
  final bool hasMore;

  factory GuestClaimLogPage.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>? ?? const [];
    return GuestClaimLogPage(
      link: GuestLinkSummary.fromJson(json['link'] as Map<String, dynamic>),
      items: rawItems
          .whereType<Map<String, dynamic>>()
          .map(GuestClaimLogItem.fromJson)
          .toList(growable: false),
      total: (json['total'] as num?)?.toInt() ?? rawItems.length,
      limit: (json['limit'] as num?)?.toInt() ?? 25,
      offset: (json['offset'] as num?)?.toInt() ?? 0,
      hasMore: json['has_more'] as bool? ?? false,
    );
  }
}
