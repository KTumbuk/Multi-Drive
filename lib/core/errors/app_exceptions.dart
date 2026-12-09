/// Typed application exceptions with safe, user-facing Indonesian messages.
///
/// Exception messages must never contain raw OAuth tokens, authorization codes,
/// client secrets, or raw authorization headers.
sealed class MultiDriveException implements Exception {
  const MultiDriveException(this.userMessage, {this.code});

  final String userMessage;
  final String? code;

  @override
  String toString() =>
      code == null ? '$runtimeType: $userMessage' : '$runtimeType($code): $userMessage';
}

/// Raised when required Google OAuth client configuration is missing or invalid.
final class OAuthConfigurationException extends MultiDriveException {
  const OAuthConfigurationException(super.userMessage, {super.code});
}

/// Raised when the user cancels OAuth or denies requested Google permissions.
final class OAuthCancelledException extends MultiDriveException {
  const OAuthCancelledException(super.userMessage, {super.code});
}

/// Raised when the loopback OAuth callback is malformed, missing parameters,
/// or fails CSRF state verification.
final class OAuthInvalidCallbackException extends MultiDriveException {
  const OAuthInvalidCallbackException(super.userMessage, {super.code});
}

/// Raised when Google's OAuth/Drive API rejects an expired or revoked grant.
final class OAuthAuthorizationRevokedException extends MultiDriveException {
  const OAuthAuthorizationRevokedException(super.userMessage, {super.code});
}

/// Raised when a network or timeout failure prevents contacting the provider.
final class ProviderNetworkException extends MultiDriveException {
  const ProviderNetworkException(super.userMessage, {super.code});
}

/// Raised for non-auth provider API failures (e.g., API disabled, HTTP 5xx).
final class ProviderApiException extends MultiDriveException {
  const ProviderApiException(super.userMessage, {super.code});
}

/// Raised when reauthorizing an account completes with a different Google identity.
final class AccountIdentityMismatchException extends MultiDriveException {
  const AccountIdentityMismatchException(super.userMessage, {super.code});
}

/// Raised when reading, writing, or deleting secure OS credentials fails.
final class CredentialStorageException extends MultiDriveException {
  const CredentialStorageException(super.userMessage, {super.code});
}

/// Raised when local SQLite persistence fails.
final class LocalStorageException extends MultiDriveException {
  const LocalStorageException(super.userMessage, {super.code});
}

/// Raised when Google Drive denies an operation due to file/folder permissions.
final class DrivePermissionException extends MultiDriveException {
  const DrivePermissionException(super.userMessage, {super.code});
}

/// Raised when a user cancels an active upload or download transfer.
final class FileTransferCancelledException extends MultiDriveException {
  const FileTransferCancelledException(super.userMessage, {super.code});
}

/// Raised when user-supplied input (file/folder name, move target) is invalid.
final class InvalidOperationException extends MultiDriveException {
  const InvalidOperationException(super.userMessage, {super.code});
}

/// Raised when authentication form input fails client or server validation.
final class AuthValidationException extends MultiDriveException {
  const AuthValidationException(super.userMessage, {super.code});
}

/// Raised when login credentials are rejected by the backend.
final class AuthCredentialsException extends MultiDriveException {
  const AuthCredentialsException(super.userMessage, {super.code});
}

/// Raised when registration attempts to use an email already registered in PostgreSQL.
final class AuthDuplicateEmailException extends MultiDriveException {
  const AuthDuplicateEmailException(super.userMessage, {super.code});
}

/// Raised when a persisted session token is invalid, revoked, or expired.
final class AuthSessionExpiredException extends MultiDriveException {
  const AuthSessionExpiredException(super.userMessage, {super.code});
}

/// Raised when the backend rate-limits login or registration attempts.
final class AuthRateLimitException extends MultiDriveException {
  const AuthRateLimitException(super.userMessage, {super.code});
}

/// Raised when the Multi Drive backend server is unreachable or returns HTTP 5xx.
final class BackendUnavailableException extends MultiDriveException {
  const BackendUnavailableException(super.userMessage, {super.code});
}


