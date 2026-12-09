import 'dart:io';

import 'mobile_secure_credential_store.dart';
import 'windows_credential_manager_store.dart';

/// Platform-agnostic secure credential store for sensitive OAuth secrets.
///
/// Implementations must back this interface with an OS-provided secure store
/// (Windows Credential Manager on Windows; Keystore/Keychain when mobile
/// targets are added later). Plaintext files or SQLite columns must never be
/// used in production.
abstract interface class CredentialStore {
  /// Persists [secret] under opaque identifier [key].
  ///
  /// Optional [label] is non-secret display metadata shown in the OS vault
  /// (for example, the connected Google account email).
  Future<void> write({
    required String key,
    required String secret,
    String? label,
  });

  /// Reads the secret stored under [key], or returns null if absent.
  Future<String?> read(String key);

  /// Removes the secret stored under [key]. Deleting a missing key succeeds.
  Future<void> delete(String key);

  /// Returns the platform-appropriate production [CredentialStore].
  static CredentialStore createDefault() {
    if (Platform.isWindows) {
      return WindowsCredentialManagerStore();
    }
    if (Platform.isAndroid || Platform.isIOS) {
      return MobileSecureCredentialStore();
    }
    throw UnsupportedError(
      'Penyimpanan kredensial aman belum diimplementasikan untuk platform '
      '${Platform.operatingSystem}.',
    );
  }
}
