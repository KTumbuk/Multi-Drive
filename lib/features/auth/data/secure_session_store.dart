import 'dart:convert';

import '../../../platform/credential_storage/credential_store.dart';
import '../domain/auth_user.dart';

/// Persists the Multi Drive authentication session token securely in
/// Windows Credential Manager via [CredentialStore].
///
/// Never stores plaintext passwords or writes session secrets to SQLite.
class SecureSessionStore {
  SecureSessionStore(this._credentialStore);

  static const String sessionCredentialKey = 'MultiDrive:auth:session';
  static const String _sessionLabel = 'Multi Drive Authenticated Session';

  final CredentialStore _credentialStore;

  Future<void> save(StoredSessionCredential credential) async {
    final encoded = jsonEncode(credential.toJson());
    await _credentialStore.write(
      key: sessionCredentialKey,
      secret: encoded,
      label: _sessionLabel,
    );
  }

  Future<StoredSessionCredential?> read() async {
    final raw = await _credentialStore.read(sessionCredentialKey);
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      return StoredSessionCredential.fromJson(decoded);
    } on FormatException { 
      return null;
    }
  }

  Future<void> clear() async {
    await _credentialStore.delete(sessionCredentialKey);
  }
}
