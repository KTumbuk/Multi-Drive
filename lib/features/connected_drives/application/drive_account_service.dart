import '../../../core/errors/app_exceptions.dart';
import '../../../core/utils/security_token_generator.dart';
import '../../../platform/credential_storage/credential_store.dart';
import '../domain/drive_account.dart';
import '../domain/drive_account_repository.dart';
import '../domain/drive_provider_client.dart';
import '../domain/oauth_credentials.dart';

/// Outcome of connecting a Google Drive account.
final class ConnectAccountResult {
  const ConnectAccountResult({
    required this.account,
    required this.wasAlreadyConnected,
  });

  final DriveAccount account;

  /// True when the authorized Google account already existed locally and was
  /// refreshed instead of creating a duplicate record.
  final bool wasAlreadyConnected;
}

/// Reusable application service managing multiple independent cloud-drive accounts.
///
/// Coordinates real provider OAuth, OS secure credential storage, and local
/// SQLite metadata persistence without leaking provider logic into UI widgets.
class DriveAccountService {
  DriveAccountService({
    required this._repository,
    required this._credentialStore,
    required DriveProviderClient googleProviderClient,
    DateTime Function()? clock,
    String Function()? idGenerator,
  })  : _googleClient = googleProviderClient,
        _clock = clock ?? (() => DateTime.now().toUtc()),
        _idGenerator = idGenerator ?? SecurityTokenGenerator.generateUuidV4;

  final DriveAccountRepository _repository;
  final CredentialStore _credentialStore;
  final DriveProviderClient _googleClient;
  final DateTime Function() _clock;
  final String Function() _idGenerator;

  bool get isGoogleOAuthConfigured => _googleClient.isConfigured;

  String? get googleConfigurationIssueMessage =>
      _googleClient.configurationIssueMessage;

  Future<List<DriveAccount>> listAccounts() => _repository.listAll();

  /// Connects a Google Drive account via real browser OAuth.
  ///
  /// - If the Google account (`providerAccountId`) is new, creates a brand new
  ///   internal `drive_id` and independent Windows Credential Manager entry
  ///   without affecting any existing connected accounts.
  /// - If the same Google account is already connected, refreshes its stored
  ///   credentials and metadata instead of creating a duplicate record.
  Future<ConnectAccountResult> connectGoogleAccount({
    void Function(AuthCancellationHandle handle)? onCancelHandleReady,
  }) async {
    final authResult = await _googleClient.authorize(
      onCancelHandleReady: onCancelHandleReady,
    );

    final now = _clock();
    final existing = await _repository.findByProviderAccount(
      provider: DriveProvider.googleDrive,
      providerAccountId: authResult.identity.providerAccountId,
    );

    if (existing != null) {
      final mergedCreds = await _mergeWithExistingRefreshToken(
        credentialRef: existing.credentialRef,
        incoming: authResult.credentials,
      );
      await _credentialStore.write(
        key: existing.credentialRef,
        secret: mergedCreds.toJsonString(),
        label: authResult.identity.email,
      );

      final updated = existing.copyWith(
        accountEmail: authResult.identity.email,
        displayName: authResult.identity.displayName,
        clearDisplayName: authResult.identity.displayName == null,
        connectionStatus: DriveConnectionStatus.connected,
        lastVerifiedAt: now,
        clearLastErrorMessage: true,
        updatedAt: now,
      );
      await _repository.update(updated);
      return ConnectAccountResult(
        account: updated,
        wasAlreadyConnected: true,
      );
    }

    final driveId = _idGenerator();
    final credentialRef = DriveAccount.buildCredentialRef(
      provider: DriveProvider.googleDrive,
      driveId: driveId,
    );

    // Persist secret credentials first; roll back if SQLite insert fails so we
    // never leave an account marked connected without persisted credentials.
    await _credentialStore.write(
      key: credentialRef,
      secret: authResult.credentials.toJsonString(),
      label: authResult.identity.email,
    );

    final account = DriveAccount(
      driveId: driveId,
      provider: DriveProvider.googleDrive,
      providerAccountId: authResult.identity.providerAccountId,
      accountEmail: authResult.identity.email,
      displayName: authResult.identity.displayName,
      credentialRef: credentialRef,
      connectionStatus: DriveConnectionStatus.connected,
      connectedAt: now,
      lastVerifiedAt: now,
      createdAt: now,
      updatedAt: now,
    );

    try {
      await _repository.insert(account);
    } catch (_) {
      await _safeDeleteCredential(credentialRef);
      rethrow;
    }

    return ConnectAccountResult(
      account: account,
      wasAlreadyConnected: false,
    );
  }

  /// Reauthorizes a specific connected account without touching other accounts.
  ///
  /// Rejects completion if the user signs into a different Google account than
  /// the one being reauthorized, preventing silent cross-account overwrites.
  Future<DriveAccount> reauthorizeAccount(
    String driveId, {
    void Function(AuthCancellationHandle handle)? onCancelHandleReady,
  }) async {
    final existing = await _repository.findById(driveId);
    if (existing == null) {
      throw const LocalStorageException(
        'Akun drive yang akan diotorisasi ulang tidak ditemukan.',
        code: 'account_not_found',
      );
    }

    final authResult = await _googleClient.authorize(
      loginHint: existing.accountEmail,
      onCancelHandleReady: onCancelHandleReady,
    );

    if (authResult.identity.providerAccountId != existing.providerAccountId) {
      throw AccountIdentityMismatchException(
        'Akun Google yang dipilih (${authResult.identity.email}) berbeda dengan '
        'akun yang sedang diotorisasi ulang (${existing.accountEmail}). '
        'Pilih ${existing.accountEmail} saat otorisasi ulang, atau gunakan tombol '
        '"Hubungkan Google Drive" untuk menambahkan akun baru.',
        code: 'reauth_account_mismatch',
      );
    }

    final mergedCreds = await _mergeWithExistingRefreshToken(
      credentialRef: existing.credentialRef,
      incoming: authResult.credentials,
    );
    await _credentialStore.write(
      key: existing.credentialRef,
      secret: mergedCreds.toJsonString(),
      label: authResult.identity.email,
    );

    final now = _clock();
    final updated = existing.copyWith(
      accountEmail: authResult.identity.email,
      displayName: authResult.identity.displayName,
      clearDisplayName: authResult.identity.displayName == null,
      connectionStatus: DriveConnectionStatus.connected,
      lastVerifiedAt: now,
      clearLastErrorMessage: true,
      updatedAt: now,
    );
    await _repository.update(updated);
    return updated;
  }

  /// Validates stored credentials for a single account, refreshing expired
  /// access tokens automatically and detecting revoked/invalid grants.
  Future<DriveAccount> verifyAccount(String driveId) async {
    final account = await _repository.findById(driveId);
    if (account == null) {
      throw const LocalStorageException(
        'Akun drive tidak ditemukan di basis data lokal.',
        code: 'account_not_found',
      );
    }

    OAuthCredentials? storedCreds;
    try {
      final raw = await _credentialStore.read(account.credentialRef);
      if (raw != null && raw.isNotEmpty) {
        storedCreds = OAuthCredentials.fromJsonString(raw);
      }
    } on CredentialStorageException catch (e) {
      return _persistStatus(
        account,
        status: DriveConnectionStatus.connectionFailed,
        errorMessage: e.userMessage,
      );
    } on FormatException {
      storedCreds = null;
    }

    if (storedCreds == null) {
      return _persistStatus(
        account,
        status: DriveConnectionStatus.needsAuth,
        errorMessage:
            'Kredensial OAuth tidak ditemukan di Windows Credential Manager. '
            'Silakan lakukan otorisasi ulang.',
      );
    }

    var activeCreds = storedCreds;
    var refreshedInThisPass = false;

    if (activeCreds.isExpired(now: _clock())) {
      if (!activeCreds.hasRefreshToken) {
        return _persistStatus(
          account,
          status: DriveConnectionStatus.needsAuth,
          errorMessage:
              'Token akses telah kedaluwarsa dan tidak memiliki refresh token. '
              'Silakan lakukan otorisasi ulang.',
        );
      }
      try {
        activeCreds = await _refreshAndSave(account, activeCreds);
        refreshedInThisPass = true;
      } on OAuthAuthorizationRevokedException catch (e) {
        return _persistStatus(
          account,
          status: DriveConnectionStatus.needsAuth,
          errorMessage: e.userMessage,
        );
      } on MultiDriveException catch (e) {
        return _persistStatus(
          account,
          status: DriveConnectionStatus.connectionFailed,
          errorMessage: e.userMessage,
        );
      }
    }

    try {
      final identity =
          await _googleClient.verifyAccessToken(activeCreds.accessToken);
      if (!_googleClient.hasRequiredScopes(activeCreds.scopes)) {
        // Keep existing credentials untouched until reauthorization succeeds.
        return await _persistStatus(
          account,
          status: DriveConnectionStatus.needsAuth,
          errorMessage:
              'Izin akun ini belum mencakup pengelolaan file Google Drive '
              '(scope drive). Klik "Otorisasi Ulang" untuk memperbarui izin '
              'tanpa menghapus akun.',
        );
      }
      return await _persistVerified(account, identity);
    } on OAuthAuthorizationRevokedException catch (e) {
      // Token may have been revoked or invalidated before local expiry; try one refresh.
      if (!refreshedInThisPass && activeCreds.hasRefreshToken) {
        try {
          activeCreds = await _refreshAndSave(account, activeCreds);
          final identity =
              await _googleClient.verifyAccessToken(activeCreds.accessToken);
          if (!_googleClient.hasRequiredScopes(activeCreds.scopes)) {
            return await _persistStatus(
              account,
              status: DriveConnectionStatus.needsAuth,
              errorMessage:
                  'Izin akun ini belum mencakup pengelolaan file Google Drive '
                  '(scope drive). Klik "Otorisasi Ulang" untuk memperbarui izin '
                  'tanpa menghapus akun.',
            );
          }
          return await _persistVerified(account, identity);
        } on OAuthAuthorizationRevokedException catch (refreshError) {
          return _persistStatus(
            account,
            status: DriveConnectionStatus.needsAuth,
            errorMessage: refreshError.userMessage,
          );
        } on MultiDriveException catch (refreshError) {
          return _persistStatus(
            account,
            status: DriveConnectionStatus.connectionFailed,
            errorMessage: refreshError.userMessage,
          );
        }
      }

      return _persistStatus(
        account,
        status: DriveConnectionStatus.needsAuth,
        errorMessage: e.userMessage,
      );
    } on MultiDriveException catch (e) {
      return _persistStatus(
        account,
        status: DriveConnectionStatus.connectionFailed,
        errorMessage: e.userMessage,
      );
    }
  }

  /// Verifies every saved account independently.
  ///
  /// One account's authorization or network error never prevents other accounts
  /// from being verified.
  Future<List<DriveAccount>> verifyAllAccounts() async {
    final accounts = await _repository.listAll();
    final results = <DriveAccount>[];
    for (final account in accounts) {
      try {
        results.add(await verifyAccount(account.driveId));
      } catch (_) {
        results.add(account);
      }
    }
    return results;
  }

  /// Disconnects a single account locally without deleting remote Google Drive files
  /// and without affecting any other connected account.
  Future<void> disconnectAccount(String driveId) async {
    final account = await _repository.findById(driveId);
    if (account == null) {
      return;
    }

    // Best-effort remote OAuth token revocation; never fails disconnect if offline.
    try {
      final raw = await _credentialStore.read(account.credentialRef);
      if (raw != null && raw.isNotEmpty) {
        final creds = OAuthCredentials.fromJsonString(raw);
        final tokenToRevoke = creds.refreshToken ?? creds.accessToken;
        await _googleClient.revokeTokenBestEffort(tokenToRevoke);
      }
    } catch (_) {
      // Proceed with local credential and metadata cleanup.
    }

    await _credentialStore.delete(account.credentialRef);
    await _repository.deleteById(account.driveId);
  }

  /// Resolves a fresh, valid access token for [driveId] for future Drive API operations.
  Future<String> getValidAccessToken(String driveId) async {
    final account = await _repository.findById(driveId);
    if (account == null) {
      throw const LocalStorageException(
        'Akun drive tidak ditemukan.',
        code: 'account_not_found',
      );
    }

    final raw = await _credentialStore.read(account.credentialRef);
    if (raw == null || raw.isEmpty) {
      await _persistStatus(
        account,
        status: DriveConnectionStatus.needsAuth,
        errorMessage:
            'Kredensial OAuth tidak ditemukan di Windows Credential Manager. '
            'Silakan lakukan otorisasi ulang.',
      );
      throw const OAuthAuthorizationRevokedException(
        'Kredensial akun tidak ditemukan. Silakan lakukan otorisasi ulang.',
        code: 'missing_credentials',
      );
    }

    final creds = OAuthCredentials.fromJsonString(raw);
    if (!creds.isExpired(now: _clock())) {
      return creds.accessToken;
    }

    if (!creds.hasRefreshToken) {
      await _persistStatus(
        account,
        status: DriveConnectionStatus.needsAuth,
        errorMessage:
            'Token akses telah kedaluwarsa. Silakan lakukan otorisasi ulang.',
      );
      throw const OAuthAuthorizationRevokedException(
        'Token akses kedaluwarsa dan tidak dapat diperbarui otomatis.',
        code: 'missing_refresh_token',
      );
    }

    try {
      final refreshed = await _refreshAndSave(account, creds);
      return refreshed.accessToken;
    } on OAuthAuthorizationRevokedException catch (e) {
      await _persistStatus(
        account,
        status: DriveConnectionStatus.needsAuth,
        errorMessage: e.userMessage,
      );
      rethrow;
    }
  }

  /// Runs a Google Drive API action strictly using [driveId]'s own credentials.
  ///
  /// Enforces required Drive scopes, refreshes expired tokens automatically,
  /// retries once if Google rejects a stale access token (HTTP 401), and marks
  /// only this account as [DriveConnectionStatus.needsAuth] if authorization fails.
  Future<T> runWithValidToken<T>(
    String driveId,
    Future<T> Function(String accessToken) action,
  ) async {
    final account = await _repository.findById(driveId);
    if (account == null) {
      throw const LocalStorageException(
        'Akun drive tidak ditemukan.',
        code: 'account_not_found',
      );
    }

    final raw = await _credentialStore.read(account.credentialRef);
    if (raw == null || raw.isEmpty) {
      await _persistStatus(
        account,
        status: DriveConnectionStatus.needsAuth,
        errorMessage:
            'Kredensial OAuth tidak ditemukan di Windows Credential Manager. '
            'Silakan lakukan otorisasi ulang.',
      );
      throw const OAuthAuthorizationRevokedException(
        'Kredensial akun tidak ditemukan. Silakan lakukan otorisasi ulang.',
        code: 'missing_credentials',
      );
    }

    OAuthCredentials creds;
    try {
      creds = OAuthCredentials.fromJsonString(raw);
    } on FormatException {
      await _persistStatus(
        account,
        status: DriveConnectionStatus.needsAuth,
        errorMessage:
            'Format kredensial OAuth tidak valid. Silakan lakukan otorisasi ulang.',
      );
      throw const OAuthAuthorizationRevokedException(
        'Kredensial akun tidak valid. Silakan lakukan otorisasi ulang.',
        code: 'corrupt_credentials',
      );
    }

    if (!_googleClient.hasRequiredScopes(creds.scopes)) {
      await _persistStatus(
        account,
        status: DriveConnectionStatus.needsAuth,
        errorMessage:
            'Izin akun ini belum mencakup pengelolaan file Google Drive '
            '(scope drive). Klik "Otorisasi Ulang" untuk memperbarui izin '
            'tanpa menghapus akun.',
      );
      throw OAuthAuthorizationRevokedException(
        'Akun ${account.accountEmail} perlu otorisasi ulang untuk mengaktifkan '
        'izin pengelolaan file Google Drive.',
        code: 'insufficient_oauth_scope',
      );
    }

    var activeCreds = creds;
    var refreshedInThisCall = false;

    if (activeCreds.isExpired(now: _clock())) {
      if (!activeCreds.hasRefreshToken) {
        await _persistStatus(
          account,
          status: DriveConnectionStatus.needsAuth,
          errorMessage:
              'Token akses telah kedaluwarsa. Silakan lakukan otorisasi ulang.',
        );
        throw const OAuthAuthorizationRevokedException(
          'Token akses kedaluwarsa dan tidak dapat diperbarui otomatis.',
          code: 'missing_refresh_token',
        );
      }
      try {
        activeCreds = await _refreshAndSave(account, activeCreds);
        refreshedInThisCall = true;
      } on OAuthAuthorizationRevokedException catch (e) {
        await _persistStatus(
          account,
          status: DriveConnectionStatus.needsAuth,
          errorMessage: e.userMessage,
        );
        rethrow;
      }
    }

    try {
      return await action(activeCreds.accessToken);
    } on OAuthAuthorizationRevokedException catch (e) {
      if (!refreshedInThisCall &&
          e.code != 'insufficient_oauth_scope' &&
          activeCreds.hasRefreshToken) {
        try {
          activeCreds = await _refreshAndSave(account, activeCreds);
          return await action(activeCreds.accessToken);
        } on OAuthAuthorizationRevokedException catch (retryError) {
          await _persistStatus(
            account,
            status: DriveConnectionStatus.needsAuth,
            errorMessage: retryError.userMessage,
          );
          rethrow;
        }
      }
      await _persistStatus(
        account,
        status: DriveConnectionStatus.needsAuth,
        errorMessage: e.userMessage,
      );
      rethrow;
    }
  }

  Future<OAuthCredentials> _refreshAndSave(
    DriveAccount account,
    OAuthCredentials current,
  ) async {
    final refreshed = await _googleClient.refreshCredentials(
      refreshToken: current.refreshToken!,
      previousScopes: current.scopes,
    );
    await _credentialStore.write(
      key: account.credentialRef,
      secret: refreshed.toJsonString(),
      label: account.accountEmail,
    );
    return refreshed;
  }

  Future<OAuthCredentials> _mergeWithExistingRefreshToken({
    required String credentialRef,
    required OAuthCredentials incoming,
  }) async {
    if (incoming.hasRefreshToken) {
      return incoming;
    }
    try {
      final existingRaw = await _credentialStore.read(credentialRef);
      if (existingRaw != null && existingRaw.isNotEmpty) {
        final existing = OAuthCredentials.fromJsonString(existingRaw);
        if (existing.hasRefreshToken) {
          return incoming.copyWith(refreshToken: existing.refreshToken);
        }
      }
    } catch (_) {
      // Ignore unreadable legacy credential when replacing with fresh auth.
    }
    return incoming;
  }

  Future<DriveAccount> _persistVerified(
    DriveAccount account,
    ProviderAccountIdentity identity,
  ) async {
    final now = _clock();
    final updated = account.copyWith(
      accountEmail: identity.email,
      displayName: identity.displayName,
      clearDisplayName: identity.displayName == null,
      connectionStatus: DriveConnectionStatus.connected,
      lastVerifiedAt: now,
      clearLastErrorMessage: true,
      updatedAt: now,
    );
    await _repository.update(updated);
    return updated;
  }

  Future<DriveAccount> _persistStatus(
    DriveAccount account, {
    required DriveConnectionStatus status,
    required String errorMessage,
  }) async {
    final now = _clock();
    final updated = account.copyWith(
      connectionStatus: status,
      lastErrorMessage: errorMessage,
      updatedAt: now,
    );
    await _repository.update(updated);
    return updated;
  }

  Future<void> _safeDeleteCredential(String credentialRef) async {
    try {
      await _credentialStore.delete(credentialRef);
    } catch (_) {
      // Best-effort rollback cleanup.
    }
  }
}
