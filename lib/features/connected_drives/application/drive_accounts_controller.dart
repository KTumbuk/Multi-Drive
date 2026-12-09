import 'package:flutter/foundation.dart';

import '../../../core/errors/app_exceptions.dart';
import '../domain/backend_drive_api_client.dart';
import '../domain/drive_account.dart';
import '../domain/drive_provider_client.dart';
import 'backend_drive_account_service.dart';
import 'drive_account_service.dart';

enum FeedbackBannerKind { info, success, warning, error }

final class UiFeedbackBanner {
  const UiFeedbackBanner({
    required this.kind,
    required this.message,
  });

  final FeedbackBannerKind kind;
  final String message;
}

/// UI state controller for the Drive Accounts screen.
///
/// Supports two cleanly separated modes:
/// - **Backend-authoritative mode** (Milestone 3): loads, connects, verifies,
///   reauthorizes, and disconnects cloud accounts strictly for the currently
///   authenticated Multi Drive user via the Ubuntu backend, while safely
///   surfacing any unlinked local SQLite accounts for explicit OAuth migration.
/// - **Local-only fallback mode**: preserves Milestone 1 isolated widget tests
///   when no backend service is wired.
class DriveAccountsController extends ChangeNotifier {
  DriveAccountsController(
    this._service, {
    this._backendService,
    this._accessTokenProvider,
    this._onSessionExpired,
    this.onAccountConnected,
  }) : assert(
          _service != null || _backendService != null,
          'Either local DriveAccountService or BackendDriveAccountService must be provided.',
        );

  final DriveAccountService? _service;
  final BackendDriveAccountService? _backendService;
  final String? Function()? _accessTokenProvider;
  final Future<void> Function()? _onSessionExpired;

  /// Optional legacy callback (used only in isolated unit tests).
  final Future<void> Function(DriveAccount account)? onAccountConnected;

  List<DriveAccount> _accounts = const <DriveAccount>[];
  bool _isInitialLoading = true;
  bool _isVerifyingAll = false;
  bool _isAuthInProgress = false;
  String? _authStatusLabel;
  String? _loadErrorMessage;
  UiFeedbackBanner? _feedbackBanner;
  AuthCancellationHandle? _activeCancelHandle;
  final Set<String> _busyAccountIds = <String>{};
  bool _backendOAuthConfigured = true;
  String? _backendOAuthIssueMessage;
  List<BackendProviderStatus> _providers = const <BackendProviderStatus>[];
  bool _disposed = false;

  bool get isBackendMode => _backendService != null;

  /// Supported cloud providers & OAuth configuration status reported by backend.
  List<BackendProviderStatus> get providers => _providers;

  bool isProviderConfigured(DriveProvider provider) {
    if (!isBackendMode) {
      return provider == DriveProvider.googleDrive && isGoogleOAuthConfigured;
    }
    for (final p in _providers) {
      if (p.provider == provider) return p.configured;
    }
    return provider == DriveProvider.googleDrive && _backendOAuthConfigured;
  }

  /// Connected accounts owned by the authenticated Multi Drive user.
  List<DriveAccount> get accounts => _accounts;

  /// Accounts usable by the File Explorer.
  List<DriveAccount> get fileExplorerAccounts => _accounts;

  bool get isInitialLoading => _isInitialLoading;
  bool get isVerifyingAll => _isVerifyingAll;
  bool get isAuthInProgress => _isAuthInProgress;
  String? get authStatusLabel => _authStatusLabel;
  String? get loadErrorMessage => _loadErrorMessage;
  UiFeedbackBanner? get feedbackBanner => _feedbackBanner;

  bool get isGoogleOAuthConfigured => isBackendMode
      ? _backendOAuthConfigured
      : (_service?.isGoogleOAuthConfigured ?? false);

  String? get googleConfigurationIssueMessage => isBackendMode
      ? _backendOAuthIssueMessage
      : _service?.googleConfigurationIssueMessage;

  bool isAccountBusy(String driveId) => _busyAccountIds.contains(driveId);

  int get connectedCount => _accounts
      .where((a) => a.connectionStatus == DriveConnectionStatus.connected)
      .length;

  int get needsAttentionCount => _accounts
      .where((a) => a.connectionStatus != DriveConnectionStatus.connected)
      .length;

  /// Clears user-specific state immediately upon logout so another user signing
  /// in on the same PC never sees the previous user's drive records.
  void resetForLoggedOutUser() {
    _activeCancelHandle?.cancel();
    _activeCancelHandle = null;
    _accounts = const <DriveAccount>[];
    _isInitialLoading = true;
    _isVerifyingAll = false;
    _isAuthInProgress = false;
    _authStatusLabel = null;
    _loadErrorMessage = null;
    _feedbackBanner = null;
    _providers = const <BackendProviderStatus>[];
    _busyAccountIds.clear();
    _safeNotify();
  }

  /// Loads connected accounts for the currently authenticated Multi Drive user.
  Future<void> initialize() async {
    _isInitialLoading = true;
    _loadErrorMessage = null;
    _feedbackBanner = null;
    _safeNotify();

    if (isBackendMode) {
      await _initializeBackendMode();
      return;
    }

    final local = _service!;
    try {
      _accounts = await local.listAccounts();
    } on MultiDriveException catch (e) {
      _loadErrorMessage = e.userMessage;
    } catch (_) {
      _loadErrorMessage =
          'Gagal memuat daftar akun drive yang tersimpan. Silakan coba muat ulang.';
    } finally {
      _isInitialLoading = false;
      _safeNotify();
    }

    if (_loadErrorMessage == null &&
        _accounts.isNotEmpty &&
        local.isGoogleOAuthConfigured) {
      await verifyAllAccounts(silentSuccess: true);
    }
  }

  Future<void> _initializeBackendMode() async {
    final backend = _backendService!;
    final token = _requireAccessTokenOrNull();
    if (token == null) {
      _accounts = const <DriveAccount>[];
      _loadErrorMessage =
          'Sesi akun Multi Drive tidak aktif. Silakan masuk kembali.';
      _isInitialLoading = false;
      _safeNotify();
      return;
    }

    try {
      final providersList = await backend.listProviders(accessToken: token);
      _providers = providersList;
      final googleEntry = providersList
          .where((p) => p.provider == DriveProvider.googleDrive)
          .firstOrNull;
      if (googleEntry != null) {
        _backendOAuthConfigured = googleEntry.configured;
        _backendOAuthIssueMessage = googleEntry.message;
      } else {
        final oauthStatus =
            await backend.getGoogleOAuthStatus(accessToken: token);
        _backendOAuthConfigured = oauthStatus.configured;
        _backendOAuthIssueMessage = oauthStatus.message;
      }

      _accounts = await backend.listConnectedDrives(accessToken: token);
    } on AuthSessionExpiredException catch (e) {
      _accounts = const <DriveAccount>[];
      _loadErrorMessage = e.userMessage;
      await _handleSessionExpired();
    } on MultiDriveException catch (e) {
      _accounts = const <DriveAccount>[];
      _loadErrorMessage = e.userMessage;
    } catch (_) {
      _accounts = const <DriveAccount>[];
      _loadErrorMessage =
          'Gagal memuat daftar akun drive dari server Multi Drive. Silakan coba muat ulang.';
    } finally {
      _isInitialLoading = false;
      _safeNotify();
    }
  }

  /// Connects an account for any supported provider (`googleDrive`, `oneDrive`, `dropbox`).
  Future<void> connectProviderAccount(
    DriveProvider provider, {
    String? loginHint,
  }) async {
    if (_isAuthInProgress) {
      return;
    }
    if (!isBackendMode) {
      if (provider == DriveProvider.googleDrive) {
        await connectGoogleAccount(loginHint: loginHint);
      }
      return;
    }
    await _connectBackendProvider(provider, loginHint: loginHint);
  }

  /// Starts official Google OAuth to connect a new (or refresh an existing) account.
  Future<void> connectGoogleAccount({String? loginHint}) async {
    if (_isAuthInProgress) {
      return;
    }

    if (isBackendMode) {
      await _connectBackendProvider(
        DriveProvider.googleDrive,
        loginHint: loginHint,
      );
      return;
    }

    _isAuthInProgress = true;
    _authStatusLabel =
        'Menunggu autentikasi Google di browser sistem. Pilih akun Google yang ingin dihubungkan...';
    _feedbackBanner = null;
    _safeNotify();

    final local = _service!;
    try {
      final result = await local.connectGoogleAccount(
        onCancelHandleReady: (handle) {
          _activeCancelHandle = handle;
        },
      );
      if (onAccountConnected != null) {
        await onAccountConnected!(result.account);
      }
      _accounts = await local.listAccounts();
      _loadErrorMessage = null;
      _feedbackBanner = UiFeedbackBanner(
        kind: result.wasAlreadyConnected
            ? FeedbackBannerKind.info
            : FeedbackBannerKind.success,
        message: result.wasAlreadyConnected
            ? 'Akun ${result.account.accountEmail} sudah terhubung sebelumnya. '
                'Kredensial dan status koneksinya telah diperbarui tanpa membuat duplikat.'
            : 'Akun Google Drive ${result.account.accountEmail} berhasil dihubungkan.',
      );
    } on OAuthCancelledException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.warning,
        message: e.userMessage,
      );
    } on MultiDriveException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
    } catch (_) {
      _feedbackBanner = const UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message:
            'Terjadi kesalahan yang tidak terduga saat menghubungkan akun Google Drive. '
            'Silakan coba lagi.',
      );
    } finally {
      _activeCancelHandle = null;
      _isAuthInProgress = false;
      _authStatusLabel = null;
      _safeNotify();
    }
  }

  Future<void> _connectBackendProvider(
    DriveProvider provider, {
    String? loginHint,
  }) async {
    final backend = _backendService!;
    final token = _requireAccessTokenOrNull();
    if (token == null) {
      _feedbackBanner = const UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: 'Sesi Anda telah berakhir. Silakan masuk kembali.',
      );
      _safeNotify();
      await _handleSessionExpired();
      return;
    }

    _isAuthInProgress = true;
    _authStatusLabel =
        'Menunggu autentikasi ${provider.displayName} di browser sistem...';
    _feedbackBanner = null;
    _safeNotify();

    try {
      final result = await backend.connectProviderAccount(
        accessToken: token,
        provider: provider,
        loginHint: loginHint,
        onCancelHandleReady: (handle) {
          _activeCancelHandle = handle;
        },
      );
      _accounts = await backend.listConnectedDrives(accessToken: token);
      _loadErrorMessage = null;
      _feedbackBanner = UiFeedbackBanner(
        kind: result.wasAlreadyConnected
            ? FeedbackBannerKind.info
            : FeedbackBannerKind.success,
        message: result.message,
      );
    } on AuthSessionExpiredException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
      await _handleSessionExpired();
    } on OAuthCancelledException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.warning,
        message: e.userMessage,
      );
    } on MultiDriveException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
    } catch (_) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message:
            'Terjadi kesalahan saat menghubungkan akun ${provider.displayName} melalui server. '
            'Silakan coba lagi.',
      );
    } finally {
      _activeCancelHandle = null;
      _isAuthInProgress = false;
      _authStatusLabel = null;
      _safeNotify();
    }
  }

  /// Cancels an active browser OAuth session immediately.
  Future<void> cancelActiveAuthorization() async {
    final handle = _activeCancelHandle;
    if (handle != null) {
      await handle.cancel();
    }
  }

  /// Starts real Google OAuth to reauthorize one specific connected account.
  Future<void> reauthorizeAccount(DriveAccount account) async {
    if (_isAuthInProgress || _busyAccountIds.contains(account.driveId)) {
      return;
    }

    if (isBackendMode) {
      await _reauthorizeAccountBackend(account);
      return;
    }

    _isAuthInProgress = true;
    _authStatusLabel =
        'Menunggu otorisasi ulang untuk ${account.accountEmail} di browser sistem...';
    _busyAccountIds.add(account.driveId);
    _feedbackBanner = null;
    _safeNotify();

    final local = _service!;
    try {
      final updated = await local.reauthorizeAccount(
        account.driveId,
        onCancelHandleReady: (handle) {
          _activeCancelHandle = handle;
        },
      );
      _accounts = await local.listAccounts();
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.success,
        message:
            'Otorisasi ulang untuk ${updated.accountEmail} berhasil. Status akun kembali terhubung.',
      );
    } on OAuthCancelledException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.warning,
        message: e.userMessage,
      );
    } on MultiDriveException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
    } catch (_) {
      _feedbackBanner = const UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message:
            'Gagal menyelesaikan otorisasi ulang akun Google Drive. Silakan coba lagi.',
      );
    } finally {
      _activeCancelHandle = null;
      _isAuthInProgress = false;
      _authStatusLabel = null;
      _busyAccountIds.remove(account.driveId);
      _safeNotify();
    }
  }

  Future<void> _reauthorizeAccountBackend(DriveAccount account) async {
    final backend = _backendService!;
    final token = _requireAccessTokenOrNull();
    if (token == null) {
      await _handleSessionExpired();
      return;
    }

    _isAuthInProgress = true;
    _authStatusLabel =
        'Menunggu otorisasi ulang untuk ${account.accountEmail} di browser sistem...';
    _busyAccountIds.add(account.driveId);
    _feedbackBanner = null;
    _safeNotify();

    try {
      final result = await backend.reauthorizeAccount(
        accessToken: token,
        driveId: account.driveId,
        provider: account.provider,
        onCancelHandleReady: (handle) {
          _activeCancelHandle = handle;
        },
      );
      _accounts = await backend.listConnectedDrives(accessToken: token);
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.success,
        message: result.message,
      );
    } on AuthSessionExpiredException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
      await _handleSessionExpired();
    } on OAuthCancelledException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.warning,
        message: e.userMessage,
      );
    } on MultiDriveException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
    } catch (_) {
      _feedbackBanner = const UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message:
            'Gagal menyelesaikan otorisasi ulang akun Google Drive. Silakan coba lagi.',
      );
    } finally {
      _activeCancelHandle = null;
      _isAuthInProgress = false;
      _authStatusLabel = null;
      _busyAccountIds.remove(account.driveId);
      _safeNotify();
    }
  }

  /// Verifies and refreshes one specific account without blocking other accounts.
  Future<void> verifyAccount(DriveAccount account) async {
    if (_busyAccountIds.contains(account.driveId)) {
      return;
    }
    _busyAccountIds.add(account.driveId);
    _safeNotify();

    try {
      final DriveAccount updated;
      if (isBackendMode) {
        final token = _requireAccessTokenOrNull();
        if (token == null) {
          await _handleSessionExpired();
          return;
        }
        updated = await _backendService!.verifyAccount(
          accessToken: token,
          driveId: account.driveId,
        );
        _accounts =
            await _backendService.listConnectedDrives(accessToken: token);
      } else {
        final local = _service!;
        updated = await local.verifyAccount(account.driveId);
        _accounts = await local.listAccounts();
      }

      if (updated.connectionStatus == DriveConnectionStatus.connected) {
        _feedbackBanner = UiFeedbackBanner(
          kind: FeedbackBannerKind.success,
          message:
              'Status koneksi ${updated.accountEmail} terverifikasi aktif.',
        );
      } else {
        _feedbackBanner = UiFeedbackBanner(
          kind: updated.connectionStatus == DriveConnectionStatus.needsAuth
              ? FeedbackBannerKind.warning
              : FeedbackBannerKind.error,
          message: updated.lastErrorMessage ??
              'Koneksi ${updated.accountEmail} memerlukan perhatian.',
        );
      }
    } on AuthSessionExpiredException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
      await _handleSessionExpired();
    } on MultiDriveException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
    } catch (_) {
      _feedbackBanner = const UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: 'Gagal memverifikasi status akun Google Drive.',
      );
    } finally {
      _busyAccountIds.remove(account.driveId);
      _safeNotify();
    }
  }

  /// Verifies every saved account independently.
  Future<void> verifyAllAccounts({bool silentSuccess = false}) async {
    if (_isVerifyingAll || _accounts.isEmpty) {
      return;
    }
    _isVerifyingAll = true;
    _safeNotify();

    try {
      if (isBackendMode) {
        final token = _requireAccessTokenOrNull();
        if (token == null) {
          await _handleSessionExpired();
          return;
        }
        _accounts =
            await _backendService!.verifyAllAccounts(accessToken: token);
      } else {
        _accounts = await _service!.verifyAllAccounts();
      }

      if (!silentSuccess) {
        final attention = needsAttentionCount;
        _feedbackBanner = attention == 0
            ? const UiFeedbackBanner(
                kind: FeedbackBannerKind.success,
                message: 'Seluruh akun Google Drive terverifikasi aktif.',
              )
            : UiFeedbackBanner(
                kind: FeedbackBannerKind.warning,
                message:
                    'Verifikasi selesai: $connectedCount terhubung, $attention akun memerlukan perhatian.',
              );
      }
    } on AuthSessionExpiredException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
      await _handleSessionExpired();
    } on MultiDriveException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
    } catch (_) {
      _feedbackBanner = const UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: 'Terjadi gangguan saat memverifikasi daftar akun.',
      );
    } finally {
      _isVerifyingAll = false;
      _safeNotify();
    }
  }

  /// Disconnects one account without affecting other accounts or remote files.
  Future<void> disconnectAccount(DriveAccount account) async {
    if (_busyAccountIds.contains(account.driveId)) {
      return;
    }
    _busyAccountIds.add(account.driveId);
    _safeNotify();

    try {
      if (isBackendMode) {
        final token = _requireAccessTokenOrNull();
        if (token == null) {
          await _handleSessionExpired();
          return;
        }
        final message = await _backendService!.disconnectAccount(
          accessToken: token,
          driveId: account.driveId,
        );
        _accounts =
            await _backendService.listConnectedDrives(accessToken: token);
        _feedbackBanner = UiFeedbackBanner(
          kind: FeedbackBannerKind.info,
          message: message,
        );
      } else {
        final local = _service!;
        await local.disconnectAccount(account.driveId);
        _accounts = await local.listAccounts();
        _feedbackBanner = UiFeedbackBanner(
          kind: FeedbackBannerKind.info,
          message:
              'Akun ${account.accountEmail} telah dilepas dari Multi Drive. '
              'File di Google Drive Anda tidak dihapus.',
        );
      }
    } on AuthSessionExpiredException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
      await _handleSessionExpired();
    } on MultiDriveException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
    } catch (_) {
      _feedbackBanner = const UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: 'Gagal memutuskan koneksi akun Google Drive. Silakan coba lagi.',
      );
    } finally {
      _busyAccountIds.remove(account.driveId);
      _safeNotify();
    }
  }

  void dismissFeedbackBanner() {
    if (_feedbackBanner != null) {
      _feedbackBanner = null;
      _safeNotify();
    }
  }

  String? _requireAccessTokenOrNull() {
    final token = _accessTokenProvider?.call()?.trim();
    if (token == null || token.isEmpty) {
      return null;
    }
    return token;
  }

  Future<void> _handleSessionExpired() async {
    final callback = _onSessionExpired;
    if (callback != null) {
      await callback();
    }
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _activeCancelHandle?.cancel();
    super.dispose();
  }
}
