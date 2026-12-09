import 'package:flutter/foundation.dart';

import '../../../core/errors/app_exceptions.dart';
import '../domain/auth_user.dart';
import 'auth_service.dart';

enum AuthStatus {
  checkingSession,
  unauthenticated,
  authenticated,
}

enum AuthBannerKind { info, success, warning, error }

final class AuthBannerMessage {
  const AuthBannerMessage({
    required this.kind,
    required this.text,
  });

  final AuthBannerKind kind;
  final String text;
}

/// Application state controller for Multi Drive user authentication.
class AuthController extends ChangeNotifier {
  AuthController(this._service);

  final AuthService _service;

  AuthStatus _status = AuthStatus.checkingSession;
  AuthSession? _session;
  bool _isSubmitting = false;
  AuthBannerMessage? _banner;
  bool _disposed = false;

  AuthStatus get status => _status;
  AuthSession? get session => _session;
  AuthUser? get currentUser => _session?.user;
  String? get activeAccessToken => _session?.accessToken;
  bool get isAuthenticated => _status == AuthStatus.authenticated && _session != null;
  bool get isCheckingSession => _status == AuthStatus.checkingSession;
  bool get isSubmitting => _isSubmitting;
  AuthBannerMessage? get banner => _banner;

  /// Validates any persisted session at app startup.
  Future<void> restoreSession() async {
    _status = AuthStatus.checkingSession;
    _banner = null;
    _safeNotify();

    try {
      final result = await _service.restoreSession();
      if (result.isAuthenticated) {
        _session = result.session;
        _status = AuthStatus.authenticated;
        _banner = null;
      } else {
        _session = null;
        _status = AuthStatus.unauthenticated;
        if (result.noticeMessage != null && result.noticeMessage!.isNotEmpty) {
          _banner = AuthBannerMessage(
            kind: result.wasExpiredOrInvalid
                ? AuthBannerKind.warning
                : AuthBannerKind.error,
            text: result.noticeMessage!,
          );
        }
      }
    } catch (_) {
      _session = null;
      _status = AuthStatus.unauthenticated;
      _banner = const AuthBannerMessage(
        kind: AuthBannerKind.error,
        text: 'Gagal memverifikasi sesi tersimpan. Silakan masuk kembali.',
      );
    } finally {
      _safeNotify();
    }
  }

  /// Registers a new user and immediately authenticates them into Multi Drive.
  Future<bool> register({
    required String nama,
    required String email,
    required String password,
    required String konfirmasiPassword,
  }) async {
    if (_isSubmitting) {
      return false;
    }

    _isSubmitting = true;
    _banner = null;
    _safeNotify();

    try {
      final createdSession = await _service.register(
        nama: nama,
        email: email,
        password: password,
        konfirmasiPassword: konfirmasiPassword,
      );
      _session = createdSession;
      _status = AuthStatus.authenticated;
      _banner = AuthBannerMessage(
        kind: AuthBannerKind.success,
        text: 'Pendaftaran berhasil. Selamat datang, ${createdSession.user.nama}!',
      );
      return true;
    } on MultiDriveException catch (e) {
      _banner = AuthBannerMessage(
        kind: AuthBannerKind.error,
        text: e.userMessage,
      );
      return false;
    } catch (_) {
      _banner = const AuthBannerMessage(
        kind: AuthBannerKind.error,
        text: 'Terjadi kesalahan saat mendaftarkan akun. Silakan coba lagi.',
      );
      return false;
    } finally {
      _isSubmitting = false;
      _safeNotify();
    }
  }

  /// Authenticates an existing registered user with email and password.
  Future<bool> login({
    required String email,
    required String password,
  }) async {
    if (_isSubmitting) {
      return false;
    }

    _isSubmitting = true;
    _banner = null;
    _safeNotify();

    try {
      final newSession = await _service.login(
        email: email,
        password: password,
      );
      _session = newSession;
      _status = AuthStatus.authenticated;
      _banner = AuthBannerMessage(
        kind: AuthBannerKind.success,
        text: 'Berhasil masuk sebagai ${newSession.user.nama}.',
      );
      return true;
    } on MultiDriveException catch (e) {
      _banner = AuthBannerMessage(
        kind: AuthBannerKind.error,
        text: e.userMessage,
      );
      return false;
    } catch (_) {
      _banner = const AuthBannerMessage(
        kind: AuthBannerKind.error,
        text: 'Terjadi kesalahan saat masuk ke akun. Silakan coba lagi.',
      );
      return false;
    } finally {
      _isSubmitting = false;
      _safeNotify();
    }
  }

  /// Logs out of Multi Drive, invalidating the server session and clearing
  /// local session credentials without touching connected Google Drive accounts.
  Future<void> logout() async {
    if (_isSubmitting) {
      return;
    }

    _isSubmitting = true;
    _safeNotify();

    final tokenToRevoke = _session?.accessToken;
    try {
      await _service.logout(activeAccessToken: tokenToRevoke);
    } finally {
      _session = null;
      _status = AuthStatus.unauthenticated;
      _isSubmitting = false;
      _banner = const AuthBannerMessage(
        kind: AuthBannerKind.info,
        text: 'Anda telah keluar dari akun Multi Drive. Akun Google Drive yang terhubung tetap aman.',
      );
      _safeNotify();
    }
  }

  /// Links non-secret metadata of a connected Google Drive account to the
  /// authenticated Multi Drive user (`drive_accounts.user_id`) on the backend.
  Future<void> syncConnectedDriveMetadata({
    required String provider,
    required String remoteAccountId,
    String? accountEmail,
    int? kapasitasTotal,
    int? kapasitasTerpakai,
  }) async {
    final token = _session?.accessToken;
    if (token == null || token.isEmpty) {
      return;
    }
    await _service.syncConnectedDriveMetadataBestEffort(
      accessToken: token,
      provider: provider,
      remoteAccountId: remoteAccountId,
      accountEmail: accountEmail,
      kapasitasTotal: kapasitasTotal,
      kapasitasTerpakai: kapasitasTerpakai,
    );
  }

  void clearBanner() {
    if (_banner != null) {
      _banner = null;
      _safeNotify();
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
    super.dispose();
  }
}
