import 'drive_account.dart';

/// Server-side Google OAuth configuration availability (never contains secrets).
final class BackendGoogleOAuthStatus {
  const BackendGoogleOAuthStatus({
    required this.configured,
    this.message,
  });

  final bool configured;
  final String? message;
}

/// Response returned when the backend initiates an official Google OAuth flow.
final class BackendOAuthStartResult {
  const BackendOAuthStartResult({
    required this.authorizationUrl,
    required this.state,
    required this.expiresAt,
    required this.mode,
  });

  final Uri authorizationUrl;
  final String state;
  final DateTime expiresAt;
  final String mode;
}

/// Result returned when the backend completes Google OAuth account linking or reauth.
final class BackendConnectResult {
  const BackendConnectResult({
    required this.account,
    required this.wasAlreadyConnected,
    required this.mode,
    required this.message,
  });

  final DriveAccount account;
  final bool wasAlreadyConnected;
  final String mode;
  final String message;
}

/// Contract for communicating with the Multi Drive Ubuntu backend drive APIs.
abstract interface class BackendDriveApiClient {
  Future<BackendGoogleOAuthStatus> getGoogleOAuthStatus({
    required String accessToken,
  });

  Future<List<DriveAccount>> listDrives({
    required String accessToken,
  });

  Future<DriveAccount> getDrive({
    required String accessToken,
    required String driveId,
  });

  Future<BackendOAuthStartResult> startGoogleConnect({
    required String accessToken,
    required String redirectUri,
    String? loginHint,
  });

  Future<BackendOAuthStartResult> startGoogleReauthorize({
    required String accessToken,
    required String driveId,
    required String redirectUri,
  });

  Future<BackendConnectResult> completeGoogleCallback({
    required String accessToken,
    required String state,
    String? code,
    String? error,
  });

  Future<DriveAccount> verifyDrive({
    required String accessToken,
    required String driveId,
  });

  Future<String> disconnectDrive({
    required String accessToken,
    required String driveId,
  });
}

/// Provider-level capability metadata returned by `/api/v1/drives/providers`.
final class BackendProviderStatus {
  const BackendProviderStatus({
    required this.provider,
    required this.displayName,
    required this.configured,
    this.message,
    this.deleteSemantics = 'trash',
    this.limitations = const <String>[],
  });

  final DriveProvider provider;
  final String displayName;
  final bool configured;
  final String? message;
  final String deleteSemantics;
  final List<String> limitations;

  factory BackendProviderStatus.fromJson(Map<String, dynamic> json) {
    final caps = json['capabilities'] as Map<String, dynamic>?;
    final rawLimits = caps?['limitations'];
    final limits = rawLimits is List
        ? rawLimits.whereType<String>().toList(growable: false)
        : const <String>[];
    return BackendProviderStatus(
      provider: DriveProvider.fromStorageKey(
        json['provider']?.toString() ?? 'google_drive',
      ),
      displayName: json['display_name']?.toString() ?? 'Cloud Drive',
      configured: json['configured'] == true,
      message: json['message']?.toString(),
      deleteSemantics: caps?['delete_semantics']?.toString() ?? 'trash',
      limitations: limits,
    );
  }
}

/// Optional multi-provider extension implemented by [HttpBackendDriveApiClient].
abstract interface class MultiProviderDriveApiClient
    implements BackendDriveApiClient {
  Future<List<BackendProviderStatus>> listProviders({
    required String accessToken,
  });

  Future<BackendOAuthStartResult> startProviderConnect({
    required String accessToken,
    required DriveProvider provider,
    required String redirectUri,
    String? loginHint,
  });

  Future<BackendConnectResult> completeProviderCallback({
    required String accessToken,
    required DriveProvider provider,
    required String state,
    String? code,
    String? error,
  });
}
