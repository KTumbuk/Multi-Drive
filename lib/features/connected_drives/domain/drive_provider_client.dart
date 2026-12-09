import 'drive_account.dart';
import 'oauth_credentials.dart';

/// Verified account identity returned by the cloud provider after OAuth.
final class ProviderAccountIdentity {
  const ProviderAccountIdentity({
    required this.providerAccountId,
    required this.email,
    this.displayName,
  });

  final String providerAccountId;
  final String email;
  final String? displayName;
}

/// Complete result of a real interactive OAuth authorization flow.
final class ProviderAuthorizationResult {
  const ProviderAuthorizationResult({
    required this.identity,
    required this.credentials,
  });

  final ProviderAccountIdentity identity;
  final OAuthCredentials credentials;
}

/// Handle allowing the caller/UI to cancel an in-flight browser OAuth session.
abstract interface class AuthCancellationHandle {
  Future<void> cancel();
}

/// Provider-agnostic OAuth and identity verification contract.
///
/// Keeps provider-specific endpoints, scopes, and HTTP parsing isolated from
/// application and UI layers so Dropbox/OneDrive can be added cleanly later.
abstract interface class DriveProviderClient {
  DriveProvider get provider;

  /// Whether required OAuth client configuration is available for real auth.
  bool get isConfigured;

  /// Human-readable guidance when [isConfigured] is false.
  String? get configurationIssueMessage;

  /// Returns true when [grantedScopes] includes all scopes required by current
  /// Multi Drive features (e.g., full Google Drive file management).
  bool hasRequiredScopes(List<String> grantedScopes);

  /// Starts real interactive OAuth in the system browser and retrieves verified
  /// account identity + OAuth credentials.
  ///
  /// When [loginHint] is supplied (for reauthorization), the provider can guide
  /// the user toward that email. [onCancelHandleReady] exposes a cancellation
  /// handle while waiting for the browser callback.
  Future<ProviderAuthorizationResult> authorize({
    String? loginHint,
    void Function(AuthCancellationHandle handle)? onCancelHandleReady,
  });

  /// Refreshes an expired access token using [refreshToken].
  Future<OAuthCredentials> refreshCredentials({
    required String refreshToken,
    List<String> previousScopes = const <String>[],
  });

  /// Verifies that [accessToken] is still accepted by the provider Drive API
  /// and returns the account's latest verified identity.
  Future<ProviderAccountIdentity> verifyAccessToken(String accessToken);

  /// Best-effort remote token revocation during account disconnect.
  /// Must never delete remote cloud files or throw if offline.
  Future<void> revokeTokenBestEffort(String token);
}
