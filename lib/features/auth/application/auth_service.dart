import 'dart:io';

import '../../../core/errors/app_exceptions.dart';
import '../data/secure_session_store.dart';
import '../domain/auth_repository.dart';
import '../domain/auth_user.dart';

/// Result of attempting to restore a saved session at application startup.
final class SessionRestoreResult {
  const SessionRestoreResult({
    this.session,
    this.wasExpiredOrInvalid = false,
    this.noticeMessage,
  });

  final AuthSession? session;
  final bool wasExpiredOrInvalid;
  final String? noticeMessage;

  bool get isAuthenticated => session != null;
}

/// Application service orchestrating Multi Drive authentication and secure
/// session persistence via Windows Credential Manager.
class AuthService {
  AuthService({
    required this._apiClient,
    required this._sessionStore,
    DateTime Function()? clock,
    String? clientInfo,
  })  : _clock = clock ?? (() => DateTime.now().toUtc()),
        _clientInfo = clientInfo ?? 'MultiDrive-Flutter-${Platform.operatingSystem}';

  final AuthApiClient _apiClient;
  final SecureSessionStore _sessionStore;
  final DateTime Function() _clock;
  final String _clientInfo;

  /// Checks Windows Credential Manager for a saved session token and validates
  /// it against the Ubuntu backend (`/api/v1/auth/me`).
  Future<SessionRestoreResult> restoreSession() async {
    StoredSessionCredential? stored;
    try {
      stored = await _sessionStore.read();
    } on CredentialStorageException {
      return const SessionRestoreResult();
    }

    if (stored == null) {
      return const SessionRestoreResult();
    }

    if (stored.isExpired(now: _clock())) {
      await _safeClearStoredSession();
      return const SessionRestoreResult(
        wasExpiredOrInvalid: true,
        noticeMessage: 'Sesi Anda telah berakhir. Silakan masuk kembali.',
      );
    }

    try {
      final session = await _apiClient.validateSession(
        accessToken: stored.accessToken,
      );
      await _sessionStore.save(
        StoredSessionCredential(
          accessToken: session.accessToken,
          expiresAt: session.expiresAt,
        ),
      );
      return SessionRestoreResult(session: session);
    } on AuthSessionExpiredException catch (e) {
      await _safeClearStoredSession();
      return SessionRestoreResult(
        wasExpiredOrInvalid: true,
        noticeMessage: e.userMessage,
      );
    } on BackendUnavailableException catch (e) {
      // Do not allow unverified entry to the main app when backend cannot validate.
      return SessionRestoreResult(
        noticeMessage:
            '${e.userMessage} Silakan masuk kembali setelah server tersedia.',
      );
    }
  }

  /// Registers a new Multi Drive account and persists the returned session.
  Future<AuthSession> register({
    required String nama,
    required String email,
    required String password,
    required String konfirmasiPassword,
  }) async {
    final session = await _apiClient.register(
      nama: nama,
      email: email,
      password: password,
      konfirmasiPassword: konfirmasiPassword,
      clientInfo: _clientInfo,
    );
    await _sessionStore.save(
      StoredSessionCredential(
        accessToken: session.accessToken,
        expiresAt: session.expiresAt,
      ),
    );
    return session;
  }

  /// Logs in with email + password and persists the returned session securely.
  Future<AuthSession> login({
    required String email,
    required String password,
  }) async {
    final session = await _apiClient.login(
      email: email,
      password: password,
      clientInfo: _clientInfo,
    );
    await _sessionStore.save(
      StoredSessionCredential(
        accessToken: session.accessToken,
        expiresAt: session.expiresAt,
      ),
    );
    return session;
  }

  /// Invalidates the server-side session and deletes the locally stored session token.
  ///
  /// Never disconnects Google Drive accounts or deletes cloud files.
  Future<void> logout({String? activeAccessToken}) async {
    var token = activeAccessToken;
    if (token == null || token.isEmpty) {
      try {
        token = (await _sessionStore.read())?.accessToken;
      } catch (_) {
        token = null;
      }
    }

    if (token != null && token.isNotEmpty) {
      try {
        await _apiClient.logout(accessToken: token);
      } catch (_) {
        // Always proceed with local session cleanup so the user can log out cleanly.
      }
    }

    await _safeClearStoredSession();
  }

  /// Best-effort association of a connected Google Drive account's non-secret
  /// metadata with PostgreSQL `drive_accounts.user_id`.
  Future<void> syncConnectedDriveMetadataBestEffort({
    required String accessToken,
    required String provider,
    required String remoteAccountId,
    String? accountEmail,
    int? kapasitasTotal,
    int? kapasitasTerpakai,
  }) async {
    try {
      await _apiClient.syncDriveMetadata(
        accessToken: accessToken,
        provider: provider,
        remoteAccountId: remoteAccountId,
        accountEmail: accountEmail,
        kapasitasTotal: kapasitasTotal,
        kapasitasTerpakai: kapasitasTerpakai,
      );
    } catch (_) {
      // Never disrupt working local Google Drive OAuth if backend sync fails.
    }
  }

  Future<void> _safeClearStoredSession() async {
    try {
      await _sessionStore.clear();
    } catch (_) {
      // Best-effort cleanup.
    }
  }
}
