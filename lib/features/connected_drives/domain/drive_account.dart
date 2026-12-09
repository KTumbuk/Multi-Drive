/// Supported cloud storage providers in Multi Drive.
enum DriveProvider {
  googleDrive('google_drive', 'Google Drive'),
  oneDrive('onedrive', 'Microsoft OneDrive'),
  dropbox('dropbox', 'Dropbox');

  const DriveProvider(this.storageKey, this.displayName);

  final String storageKey;
  final String displayName;

  static DriveProvider fromStorageKey(String raw) {
    final normalized = raw.trim().toLowerCase();
    if (normalized == 'google_drive' ||
        normalized == 'google' ||
        normalized == 'drive') {
      return DriveProvider.googleDrive;
    }
    if (normalized == 'onedrive' ||
        normalized == 'microsoft_onedrive' ||
        normalized == 'microsoft') {
      return DriveProvider.oneDrive;
    }
    if (normalized == 'dropbox') {
      return DriveProvider.dropbox;
    }
    throw FormatException('Provider drive tidak dikenali: $raw');
  }
}

/// Connection lifecycle state for a connected cloud-drive account.
enum DriveConnectionStatus {
  connected('connected', 'Terhubung'),
  needsAuth('needs_auth', 'Perlu Otorisasi Ulang'),
  disconnected('disconnected', 'Terputus'),
  connectionFailed('connection_failed', 'Gagal Terhubung');

  const DriveConnectionStatus(this.storageKey, this.label);

  final String storageKey;
  final String label;

  static DriveConnectionStatus fromStorageKey(String raw) {
    for (final status in values) {
      if (status.storageKey == raw) {
        return status;
      }
    }
    return DriveConnectionStatus.connectionFailed;
  }
}

/// Non-sensitive metadata for a single connected cloud-drive account.
///
/// OAuth tokens are never stored on this model, never persisted in SQLite or
/// PostgreSQL in plaintext, and never returned by the backend API.
final class DriveAccount {
  const DriveAccount({
    required this.driveId,
    required this.provider,
    required this.providerAccountId,
    required this.accountEmail,
    this.displayName,
    required this.credentialRef,
    required this.connectionStatus,
    required this.connectedAt,
    this.lastVerifiedAt,
    this.lastErrorMessage,
    required this.createdAt,
    required this.updatedAt,
    this.ownerUserId,
    this.kapasitasTotal,
    this.kapasitasTerpakai,
    this.isBackendManaged = false,
  });

  final String driveId;
  final DriveProvider provider;
  final String providerAccountId;
  final String accountEmail;
  final String? displayName;
  final String credentialRef;
  final DriveConnectionStatus connectionStatus;
  final DateTime connectedAt;
  final DateTime? lastVerifiedAt;
  final String? lastErrorMessage;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? ownerUserId;
  final int? kapasitasTotal;
  final int? kapasitasTerpakai;
  final bool isBackendManaged;

  /// True when provider-reported storage quota is known and completely full.
  bool get isStorageFull {
    final total = kapasitasTotal;
    final used = kapasitasTerpakai;
    return total != null && total > 0 && used != null && used >= total;
  }

  /// Generates a unique, non-secret Windows Credential Manager target key.
  static String buildCredentialRef({
    required DriveProvider provider,
    required String driveId,
  }) {
    return 'MultiDrive:oauth:${provider.storageKey}:$driveId';
  }

  /// Parses non-secret connected-drive metadata returned by the Ubuntu backend.
  factory DriveAccount.fromBackendJson(Map<String, dynamic> json) {
    final driveId = json['drive_id']?.toString().trim() ?? '';
    final ownerUserId = json['user_id']?.toString().trim();
    final providerRaw = json['provider']?.toString().trim() ?? 'google_drive';
    final remoteId = json['remote_account_id']?.toString().trim() ?? '';
    final email = json['account_email']?.toString().trim() ?? '';
    final displayNameRaw = json['display_name']?.toString().trim();
    final statusRaw = json['connection_status']?.toString().trim() ?? 'connected';
    final connectedRaw = json['connected_at']?.toString() ?? '';
    final lastVerifiedRaw = json['last_verified_at']?.toString();
    final errorMsgRaw = json['last_error_message']?.toString().trim();

    final connectedAt =
        DateTime.tryParse(connectedRaw)?.toUtc() ?? DateTime.now().toUtc();
    final lastVerifiedAt = lastVerifiedRaw != null && lastVerifiedRaw.isNotEmpty
        ? DateTime.tryParse(lastVerifiedRaw)?.toUtc()
        : null;

    int? parseOptionalInt(Object? raw) {
      if (raw == null) return null;
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      return int.tryParse(raw.toString());
    }

    return DriveAccount(
      driveId: driveId,
      provider: DriveProvider.fromStorageKey(providerRaw),
      providerAccountId: remoteId,
      accountEmail: email.isNotEmpty ? email : remoteId,
      displayName: (displayNameRaw != null && displayNameRaw.isNotEmpty)
          ? displayNameRaw
          : null,
      // Backend never exposes credential_ref or tokens to Flutter.
      credentialRef: '',
      connectionStatus: DriveConnectionStatus.fromStorageKey(statusRaw),
      connectedAt: connectedAt,
      lastVerifiedAt: lastVerifiedAt,
      lastErrorMessage:
          (errorMsgRaw != null && errorMsgRaw.isNotEmpty) ? errorMsgRaw : null,
      createdAt: connectedAt,
      updatedAt: lastVerifiedAt ?? connectedAt,
      ownerUserId:
          (ownerUserId != null && ownerUserId.isNotEmpty) ? ownerUserId : null,
      kapasitasTotal: parseOptionalInt(json['kapasitas_total']),
      kapasitasTerpakai: parseOptionalInt(json['kapasitas_terpakai']),
      isBackendManaged: true,
    );
  }

  DriveAccount copyWith({
    String? accountEmail,
    String? displayName,
    bool clearDisplayName = false,
    DriveConnectionStatus? connectionStatus,
    DateTime? connectedAt,
    DateTime? lastVerifiedAt,
    bool clearLastVerifiedAt = false,
    String? lastErrorMessage,
    bool clearLastErrorMessage = false,
    DateTime? updatedAt,
    String? ownerUserId,
    int? kapasitasTotal,
    int? kapasitasTerpakai,
    bool? isBackendManaged,
  }) {
    return DriveAccount(
      driveId: driveId,
      provider: provider,
      providerAccountId: providerAccountId,
      accountEmail: accountEmail ?? this.accountEmail,
      displayName: clearDisplayName ? null : (displayName ?? this.displayName),
      credentialRef: credentialRef,
      connectionStatus: connectionStatus ?? this.connectionStatus,
      connectedAt: connectedAt ?? this.connectedAt,
      lastVerifiedAt: clearLastVerifiedAt
          ? null
          : (lastVerifiedAt ?? this.lastVerifiedAt),
      lastErrorMessage: clearLastErrorMessage
          ? null
          : (lastErrorMessage ?? this.lastErrorMessage),
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      ownerUserId: ownerUserId ?? this.ownerUserId,
      kapasitasTotal: kapasitasTotal ?? this.kapasitasTotal,
      kapasitasTerpakai: kapasitasTerpakai ?? this.kapasitasTerpakai,
      isBackendManaged: isBackendManaged ?? this.isBackendManaged,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is DriveAccount &&
            other.driveId == driveId &&
            other.provider == provider &&
            other.providerAccountId == providerAccountId &&
            other.accountEmail == accountEmail &&
            other.displayName == displayName &&
            other.credentialRef == credentialRef &&
            other.connectionStatus == connectionStatus &&
            other.connectedAt == connectedAt &&
            other.lastVerifiedAt == lastVerifiedAt &&
            other.lastErrorMessage == lastErrorMessage &&
            other.createdAt == createdAt &&
            other.updatedAt == updatedAt &&
            other.ownerUserId == ownerUserId &&
            other.kapasitasTotal == kapasitasTotal &&
            other.kapasitasTerpakai == kapasitasTerpakai &&
            other.isBackendManaged == isBackendManaged);
  }

  @override
  int get hashCode => Object.hash(
        driveId,
        provider,
        providerAccountId,
        accountEmail,
        displayName,
        credentialRef,
        connectionStatus,
        connectedAt,
        lastVerifiedAt,
        lastErrorMessage,
        createdAt,
        updatedAt,
        ownerUserId,
        kapasitasTotal,
        kapasitasTerpakai,
        isBackendManaged,
      );

  @override
  String toString() =>
      'DriveAccount(driveId: $driveId, provider: ${provider.storageKey}, '
      'email: $accountEmail, status: ${connectionStatus.storageKey}, '
      'backendManaged: $isBackendManaged)';
}
