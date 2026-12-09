import '../../../core/errors/app_exceptions.dart';
import '../../../platform/oauth_callback/browser_launcher.dart';
import '../../../platform/oauth_callback/loopback_oauth_server.dart';
import '../domain/backend_drive_api_client.dart';
import '../domain/drive_account.dart';
import '../domain/drive_provider_client.dart';

/// Factory for starting an ephemeral loopback listener prior to backend state creation.
typedef PendingLoopbackStarter = Future<LoopbackOAuthSession> Function({
  String callbackPath,
  Duration timeout,
});

final class _BackendLoopbackCancelHandle implements AuthCancellationHandle {
  const _BackendLoopbackCancelHandle(this._session);

  final LoopbackOAuthSession _session;

  @override
  Future<void> cancel() => _session.cancel();
}

/// Coordinates backend-managed Google Drive account ownership backed by PostgreSQL
/// on Ubuntu Server.
///
/// Always authenticates requests with the active Multi Drive Bearer session and
/// never persists provider tokens locally.
class BackendDriveAccountService {
  BackendDriveAccountService({
    required this._apiClient,
    required this._browserLauncher,
    PendingLoopbackStarter? loopbackStarter,
    this._authCallbackTimeout = const Duration(minutes: 5),
  }) : _loopbackStarter = loopbackStarter ?? LoopbackOAuthSession.startPending;

  final BackendDriveApiClient _apiClient;
  final BrowserLauncher _browserLauncher;
  final PendingLoopbackStarter _loopbackStarter;
  final Duration _authCallbackTimeout;

  Future<List<BackendProviderStatus>> listProviders({
    required String accessToken,
  }) async {
    final client = _apiClient;
    if (client is MultiProviderDriveApiClient) {
      try {
        return await client.listProviders(accessToken: accessToken);
      } on AuthSessionExpiredException {
        rethrow;
      } catch (_) {
        // Fall back gracefully if older test fake or minimal endpoint is used.
      }
    }
    final google = await _apiClient.getGoogleOAuthStatus(
      accessToken: accessToken,
    );
    return <BackendProviderStatus>[
      BackendProviderStatus(
        provider: DriveProvider.googleDrive,
        displayName: DriveProvider.googleDrive.displayName,
        configured: google.configured,
        message: google.message,
      ),
    ];
  }

  Future<BackendGoogleOAuthStatus> getGoogleOAuthStatus({
    required String accessToken,
  }) {
    return _apiClient.getGoogleOAuthStatus(accessToken: accessToken);
  }

  Future<List<DriveAccount>> listConnectedDrives({
    required String accessToken,
  }) {
    return _apiClient.listDrives(accessToken: accessToken);
  }

  /// Runs official OAuth flow managed by Ubuntu backend for Google Drive, OneDrive, or Dropbox.
  Future<BackendConnectResult> connectProviderAccount({
    required String accessToken,
    required DriveProvider provider,
    String? loginHint,
    void Function(AuthCancellationHandle handle)? onCancelHandleReady,
  }) {
    final client = _apiClient;
    if (provider != DriveProvider.googleDrive &&
        client is MultiProviderDriveApiClient) {
      return _runBackendOAuthFlow(
        accessToken: accessToken,
        provider: provider,
        startFlow: (redirectUri) => client.startProviderConnect(
          accessToken: accessToken,
          provider: provider,
          redirectUri: redirectUri,
          loginHint: loginHint,
        ),
        onCancelHandleReady: onCancelHandleReady,
      );
    }
    return connectGoogleAccount(
      accessToken: accessToken,
      loginHint: loginHint,
      onCancelHandleReady: onCancelHandleReady,
    );
  }

  /// Runs the official Google OAuth flow managed by the Ubuntu backend.
  Future<BackendConnectResult> connectGoogleAccount({
    required String accessToken,
    String? loginHint,
    void Function(AuthCancellationHandle handle)? onCancelHandleReady,
  }) {
    return _runBackendOAuthFlow(
      accessToken: accessToken,
      provider: DriveProvider.googleDrive,
      startFlow: (redirectUri) => _apiClient.startGoogleConnect(
        accessToken: accessToken,
        redirectUri: redirectUri,
        loginHint: loginHint,
      ),
      onCancelHandleReady: onCancelHandleReady,
    );
  }

  /// Runs backend-managed OAuth reauthorization for ONE owned drive.
  Future<BackendConnectResult> reauthorizeAccount({
    required String accessToken,
    required String driveId,
    DriveProvider provider = DriveProvider.googleDrive,
    void Function(AuthCancellationHandle handle)? onCancelHandleReady,
  }) {
    return _runBackendOAuthFlow(
      accessToken: accessToken,
      provider: provider,
      startFlow: (redirectUri) => _apiClient.startGoogleReauthorize(
        accessToken: accessToken,
        driveId: driveId,
        redirectUri: redirectUri,
      ),
      onCancelHandleReady: onCancelHandleReady,
    );
  }

  Future<DriveAccount> verifyAccount({
    required String accessToken,
    required String driveId,
  }) {
    return _apiClient.verifyDrive(
      accessToken: accessToken,
      driveId: driveId,
    );
  }

  Future<List<DriveAccount>> verifyAllAccounts({
    required String accessToken,
  }) async {
    final accounts = await _apiClient.listDrives(accessToken: accessToken);
    final results = <DriveAccount>[];
    for (final account in accounts) {
      try {
        results.add(
          await _apiClient.verifyDrive(
            accessToken: accessToken,
            driveId: account.driveId,
          ),
        );
      } on AuthSessionExpiredException {
        rethrow;
      } catch (_) {
        results.add(account);
      }
    }
    return results;
  }

  Future<String> disconnectAccount({
    required String accessToken,
    required String driveId,
  }) {
    return _apiClient.disconnectDrive(
      accessToken: accessToken,
      driveId: driveId,
    );
  }

  Future<BackendConnectResult> _runBackendOAuthFlow({
    required String accessToken,
    required DriveProvider provider,
    required Future<BackendOAuthStartResult> Function(String redirectUri)
        startFlow,
    void Function(AuthCancellationHandle handle)? onCancelHandleReady,
  }) async {
    final session = await _loopbackStarter(
      callbackPath: '/oauth2callback',
      timeout: _authCallbackTimeout,
    );

    String? issuedState;
    final client = _apiClient;
    try {
      onCancelHandleReady?.call(_BackendLoopbackCancelHandle(session));

      final startResult = await startFlow(session.redirectUri.toString());
      issuedState = startResult.state;
      session.bindExpectedState(startResult.state);

      await _browserLauncher.launchExternalUrl(startResult.authorizationUrl);
      final callback = await session.result;

      if (provider != DriveProvider.googleDrive &&
          client is MultiProviderDriveApiClient) {
        return await client.completeProviderCallback(
          accessToken: accessToken,
          provider: provider,
          state: callback.state,
          code: callback.authorizationCode,
        );
      }
      return await _apiClient.completeGoogleCallback(
        accessToken: accessToken,
        state: callback.state,
        code: callback.authorizationCode,
      );
    } on OAuthCancelledException catch (e) {
      if (issuedState != null && e.code == 'access_denied') {
        await _consumeDeniedStateBestEffort(
          accessToken: accessToken,
          provider: provider,
          state: issuedState,
          error: 'access_denied',
        );
      }
      rethrow;
    } finally {
      await session.close();
    }
  }

  Future<void> _consumeDeniedStateBestEffort({
    required String accessToken,
    required DriveProvider provider,
    required String state,
    required String error,
  }) async {
    try {
      final client = _apiClient;
      if (provider != DriveProvider.googleDrive &&
          client is MultiProviderDriveApiClient) {
        await client.completeProviderCallback(
          accessToken: accessToken,
          provider: provider,
          state: state,
          error: error,
        );
        return;
      }
      await _apiClient.completeGoogleCallback(
        accessToken: accessToken,
        state: state,
        error: error,
      );
    } catch (_) {
      // Best-effort state cleanup on denial.
    }
  }
}
