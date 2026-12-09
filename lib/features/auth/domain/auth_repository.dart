import 'auth_user.dart';

/// Backend authentication and drive-ownership API contract.
///
/// Implemented by `HttpAuthApiClient` for the Ubuntu FastAPI backend and
/// faked in unit/widget tests.
abstract interface class AuthApiClient {
  Future<AuthSession> register({
    required String nama,
    required String email,
    required String password,
    required String konfirmasiPassword,
    String? clientInfo,
  });

  Future<AuthSession> login({
    required String email,
    required String password,
    String? clientInfo,
  });

  Future<AuthSession> validateSession({
    required String accessToken,
  });

  Future<void> logout({
    required String accessToken,
  });

  /// Associates a connected cloud drive's non-secret metadata with
  /// PostgreSQL `drive_accounts.user_id`. Never transmits OAuth tokens.
  Future<void> syncDriveMetadata({
    required String accessToken,
    required String provider,
    required String remoteAccountId,
    String? accountEmail,
    int? kapasitasTotal,
    int? kapasitasTerpakai,
  });
}
