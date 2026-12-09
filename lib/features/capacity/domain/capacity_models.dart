/// Freshness/availability state of a connected drive's storage quota.
enum DriveQuotaStatus {
  fresh('fresh', 'Terbaru'),
  stale('stale', 'Perlu Disegarkan'),
  unavailable('unavailable', 'Tidak Tersedia'),
  error('error', 'Gagal Memuat');

  const DriveQuotaStatus(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static DriveQuotaStatus fromWire(String? value) {
    final normalized = (value ?? '').trim().toLowerCase();
    for (final s in DriveQuotaStatus.values) {
      if (s.wireValue == normalized) return s;
    }
    return DriveQuotaStatus.unavailable;
  }
}

/// Per-drive storage capacity record (never merges physical provider storage).
final class DriveCapacityItem {
  const DriveCapacityItem({
    required this.driveId,
    required this.provider,
    required this.providerLabel,
    this.accountEmail,
    this.displayName,
    required this.connectionStatus,
    required this.quotaStatus,
    required this.isStale,
    this.totalBytes,
    this.usedBytes,
    this.availableBytes,
    this.usagePercent,
    this.quotaRefreshedAt,
    this.quotaErrorMessage,
  });

  final String driveId;
  final String provider;
  final String providerLabel;
  final String? accountEmail;
  final String? displayName;
  final String connectionStatus;
  final DriveQuotaStatus quotaStatus;
  final bool isStale;
  final int? totalBytes;
  final int? usedBytes;
  final int? availableBytes;
  final double? usagePercent;
  final DateTime? quotaRefreshedAt;
  final String? quotaErrorMessage;

  bool get hasValidQuota =>
      totalBytes != null && usedBytes != null && availableBytes != null;

  factory DriveCapacityItem.fromJson(Map<String, dynamic> json) {
    int? parseInt(dynamic v) => v is int ? v : (v is num ? v.toInt() : null);
    final pctRaw = json['usage_percent'];
    final pct = pctRaw is num ? pctRaw.toDouble() : null;
    final refRaw = json['quota_refreshed_at']?.toString();

    return DriveCapacityItem(
      driveId: json['drive_id'].toString(),
      provider: json['provider']?.toString() ?? 'google_drive',
      providerLabel: json['provider_label']?.toString() ?? 'Google Drive',
      accountEmail: json['account_email']?.toString(),
      displayName: json['display_name']?.toString(),
      connectionStatus: json['connection_status']?.toString() ?? 'connected',
      quotaStatus: DriveQuotaStatus.fromWire(json['quota_status']?.toString()),
      isStale: json['is_stale'] == true,
      totalBytes: parseInt(json['kapasitas_total']),
      usedBytes: parseInt(json['kapasitas_terpakai']),
      availableBytes: parseInt(json['kapasitas_tersedia']),
      usagePercent: pct,
      quotaRefreshedAt: refRaw != null && refRaw.isNotEmpty
          ? DateTime.tryParse(refRaw)?.toUtc()
          : null,
      quotaErrorMessage: json['quota_error_message']?.toString(),
    );
  }
}

/// Informational sum of separate known provider quotas (NOT physical storage pooling).
final class CapacityInformationalSummary {
  const CapacityInformationalSummary({
    required this.totalDrives,
    required this.drivesWithKnownQuota,
    this.sumKnownTotalBytes,
    this.sumKnownUsedBytes,
    this.sumKnownAvailableBytes,
    required this.disclaimer,
  });

  final int totalDrives;
  final int drivesWithKnownQuota;
  final int? sumKnownTotalBytes;
  final int? sumKnownUsedBytes;
  final int? sumKnownAvailableBytes;
  final String disclaimer;

  factory CapacityInformationalSummary.fromJson(Map<String, dynamic> json) {
    int? parseInt(dynamic v) => v is int ? v : (v is num ? v.toInt() : null);
    return CapacityInformationalSummary(
      totalDrives: parseInt(json['total_drives']) ?? 0,
      drivesWithKnownQuota: parseInt(json['drives_with_known_quota']) ?? 0,
      sumKnownTotalBytes: parseInt(json['sum_known_total_bytes']),
      sumKnownUsedBytes: parseInt(json['sum_known_used_bytes']),
      sumKnownAvailableBytes: parseInt(json['sum_known_available_bytes']),
      disclaimer: json['disclaimer']?.toString() ??
          'Penyimpanan tiap akun tetap terpisah dan tidak digabungkan.',
    );
  }
}

final class CapacityDashboardData {
  const CapacityDashboardData({
    required this.drives,
    required this.summary,
    required this.staleAfterSeconds,
    required this.generatedAt,
  });

  final List<DriveCapacityItem> drives;
  final CapacityInformationalSummary summary;
  final int staleAfterSeconds;
  final DateTime generatedAt;

  factory CapacityDashboardData.fromJson(Map<String, dynamic> json) {
    final rawDrives = json['drives'] as List<dynamic>? ?? const <dynamic>[];
    return CapacityDashboardData(
      drives: rawDrives
          .whereType<Map<String, dynamic>>()
          .map(DriveCapacityItem.fromJson)
          .toList(growable: false),
      summary: CapacityInformationalSummary.fromJson(
        json['summary'] as Map<String, dynamic>? ?? const <String, dynamic>{},
      ),
      staleAfterSeconds: (json['stale_after_seconds'] as num?)?.toInt() ?? 900,
      generatedAt: DateTime.tryParse(json['generated_at']?.toString() ?? '')
              ?.toUtc() ??
          DateTime.now().toUtc(),
    );
  }
}
