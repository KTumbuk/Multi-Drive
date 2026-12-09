import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../../core/errors/app_exceptions.dart';
import '../domain/backend_drive_api_client.dart';
import '../domain/drive_account.dart';

/// HTTP client for Multi Drive backend connected-drive ownership endpoints.
///
/// Always authenticates with the Multi Drive user's Bearer session token and
/// never receives or stores provider OAuth tokens.
class HttpBackendDriveApiClient implements MultiProviderDriveApiClient {
  HttpBackendDriveApiClient({
    required this.baseUri,
    http.Client? httpClient,
    this._timeout = const Duration(seconds: 25),
  }) : _httpClient = httpClient ?? http.Client();

  final Uri baseUri;
  final http.Client _httpClient;
  final Duration _timeout;

  Uri _endpoint(String path) => baseUri.resolve(path);

  Map<String, String> _headers(String accessToken) => <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
        'Accept': 'application/json',
        'Authorization': 'Bearer $accessToken',
        'ngrok-skip-browser-warning': 'true',
      };

  @override
  Future<List<BackendProviderStatus>> listProviders({
    required String accessToken,
  }) async {
    final response = await _send(
      () => _httpClient.get(
        _endpoint('/api/v1/drives/providers'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      final body = _decodeJsonMap(response);
      final raw = body['providers'];
      if (raw is! List) {
        return const <BackendProviderStatus>[];
      }
      return raw
          .whereType<Map<String, dynamic>>()
          .map(BackendProviderStatus.fromJson)
          .toList(growable: false);
    }
    throw _mapHttpError(response);
  }

  @override
  Future<BackendOAuthStartResult> startProviderConnect({
    required String accessToken,
    required DriveProvider provider,
    required String redirectUri,
    String? loginHint,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/drives/${provider.storageKey}/connect'),
        headers: _headers(accessToken),
        body: jsonEncode(<String, dynamic>{
          'redirect_uri': redirectUri,
          if (loginHint != null && loginHint.trim().isNotEmpty)
            'login_hint': loginHint.trim(),
        }),
      ),
    );
    if (response.statusCode == 200) {
      return _parseStartResult(response);
    }
    throw _mapHttpError(response);
  }

  @override
  Future<BackendConnectResult> completeProviderCallback({
    required String accessToken,
    required DriveProvider provider,
    required String state,
    String? code,
    String? error,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/drives/${provider.storageKey}/callback'),
        headers: _headers(accessToken),
        body: jsonEncode(<String, dynamic>{
          'state': state,
          if (code != null && code.isNotEmpty) 'code': code,
          if (error != null && error.isNotEmpty) 'error': error,
        }),
      ),
    );
    if (response.statusCode == 200) {
      final body = _decodeJsonMap(response);
      final accountRaw = body['account'];
      if (accountRaw is! Map<String, dynamic>) {
        throw const BackendUnavailableException(
          'Respons penyelesaian OAuth dari server tidak valid.',
          code: 'invalid_oauth_complete_response',
        );
      }
      return BackendConnectResult(
        account: DriveAccount.fromBackendJson(accountRaw),
        wasAlreadyConnected: body['was_already_connected'] == true,
        mode: body['mode']?.toString() ?? 'connect',
        message: body['message']?.toString() ??
            'Akun ${provider.displayName} berhasil dihubungkan.',
      );
    }
    throw _mapHttpError(response);
  }

  @override
  Future<BackendGoogleOAuthStatus> getGoogleOAuthStatus({
    required String accessToken,
  }) async {
    final response = await _send(
      () => _httpClient.get(
        _endpoint('/api/v1/drives/google/status'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      final body = _decodeJsonMap(response);
      return BackendGoogleOAuthStatus(
        configured: body['configured'] == true,
        message: body['message']?.toString(),
      );
    }
    throw _mapHttpError(response);
  }

  @override
  Future<List<DriveAccount>> listDrives({
    required String accessToken,
  }) async {
    final response = await _send(
      () => _httpClient.get(
        _endpoint('/api/v1/drives'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      final decoded = _decodeJson(response);
      if (decoded is! List) {
        throw const BackendUnavailableException(
          'Format daftar akun drive dari server tidak valid.',
          code: 'invalid_drives_list',
        );
      }
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(DriveAccount.fromBackendJson)
          .toList(growable: false);
    }
    throw _mapHttpError(response);
  }

  @override
  Future<DriveAccount> getDrive({
    required String accessToken,
    required String driveId,
  }) async {
    final response = await _send(
      () => _httpClient.get(
        _endpoint('/api/v1/drives/$driveId'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return DriveAccount.fromBackendJson(_decodeJsonMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<BackendOAuthStartResult> startGoogleConnect({
    required String accessToken,
    required String redirectUri,
    String? loginHint,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/drives/google/connect'),
        headers: _headers(accessToken),
        body: jsonEncode(<String, dynamic>{
          'redirect_uri': redirectUri,
          if (loginHint != null && loginHint.trim().isNotEmpty)
            'login_hint': loginHint.trim(),
        }),
      ),
    );
    if (response.statusCode == 200) {
      return _parseStartResult(response);
    }
    throw _mapHttpError(response);
  }

  @override
  Future<BackendOAuthStartResult> startGoogleReauthorize({
    required String accessToken,
    required String driveId,
    required String redirectUri,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/drives/$driveId/reauthorize'),
        headers: _headers(accessToken),
        body: jsonEncode(<String, dynamic>{
          'redirect_uri': redirectUri,
        }),
      ),
    );
    if (response.statusCode == 200) {
      return _parseStartResult(response);
    }
    throw _mapHttpError(response);
  }

  @override
  Future<BackendConnectResult> completeGoogleCallback({
    required String accessToken,
    required String state,
    String? code,
    String? error,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/drives/google/callback'),
        headers: _headers(accessToken),
        body: jsonEncode(<String, dynamic>{
          'state': state,
          if (code != null && code.isNotEmpty) 'code': code,
          if (error != null && error.isNotEmpty) 'error': error,
        }),
      ),
    );
    if (response.statusCode == 200) {
      final body = _decodeJsonMap(response);
      final accountRaw = body['account'];
      if (accountRaw is! Map<String, dynamic>) {
        throw const BackendUnavailableException(
          'Respons penyelesaian OAuth dari server tidak valid.',
          code: 'invalid_oauth_complete_response',
        );
      }
      return BackendConnectResult(
        account: DriveAccount.fromBackendJson(accountRaw),
        wasAlreadyConnected: body['was_already_connected'] == true,
        mode: body['mode']?.toString() ?? 'connect',
        message: body['message']?.toString() ??
            'Akun Google Drive berhasil dihubungkan.',
      );
    }
    throw _mapHttpError(response);
  }

  @override
  Future<DriveAccount> verifyDrive({
    required String accessToken,
    required String driveId,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/drives/$driveId/verify'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return DriveAccount.fromBackendJson(_decodeJsonMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<String> disconnectDrive({
    required String accessToken,
    required String driveId,
  }) async {
    final response = await _send(
      () => _httpClient.delete(
        _endpoint('/api/v1/drives/$driveId'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      final body = _decodeJsonMap(response);
      return body['message']?.toString() ??
          'Koneksi akun Google Drive berhasil diputuskan.';
    }
    throw _mapHttpError(response);
  }

  BackendOAuthStartResult _parseStartResult(http.Response response) {
    final body = _decodeJsonMap(response);
    final urlRaw = body['authorization_url']?.toString().trim() ?? '';
    final state = body['state']?.toString().trim() ?? '';
    final expiresRaw = body['expires_at']?.toString() ?? '';
    final mode = body['mode']?.toString() ?? 'connect';
    final authUri = Uri.tryParse(urlRaw);
    final expiresAt = DateTime.tryParse(expiresRaw)?.toUtc();
    if (authUri == null || state.isEmpty || expiresAt == null) {
      throw const BackendUnavailableException(
        'Server tidak mengembalikan parameter otorisasi Google yang valid.',
        code: 'invalid_oauth_start_response',
      );
    }
    return BackendOAuthStartResult(
      authorizationUrl: authUri,
      state: state,
      expiresAt: expiresAt,
      mode: mode,
    );
  }

  Future<http.Response> _send(Future<http.Response> Function() request) async {
    try {
      return await request().timeout(_timeout);
    } on TimeoutException {
      throw const BackendUnavailableException(
        'Waktu koneksi ke server Multi Drive habis. Periksa jaringan lalu coba lagi.',
        code: 'backend_timeout',
      );
    } on SocketException {
      throw const BackendUnavailableException(
        'Tidak dapat terhubung ke server Multi Drive. Pastikan server Ubuntu aktif dan jaringan terhubung.',
        code: 'backend_unreachable',
      );
    } on http.ClientException {
      throw const BackendUnavailableException(
        'Gagal berkomunikasi dengan server Multi Drive. Periksa koneksi jaringan Anda.',
        code: 'backend_client_error',
      );
    }
  }

  Object? _decodeJson(http.Response response) {
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } catch (_) {
      throw const BackendUnavailableException(
        'Server mengembalikan format respons yang tidak dikenali.',
        code: 'invalid_json',
      );
    }
  }

  Map<String, dynamic> _decodeJsonMap(http.Response response) {
    final decoded = _decodeJson(response);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
    throw const BackendUnavailableException(
      'Server mengembalikan format respons yang tidak dikenali.',
      code: 'invalid_json_object',
    );
  }

  String? _extractDetail(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        final detail = decoded['detail'];
        if (detail is String && detail.trim().isNotEmpty) {
          return detail.trim();
        }
      }
    } catch (_) {
      // Ignore malformed error body.
    }
    return null;
  }

  MultiDriveException _mapHttpError(http.Response response) {
    final detail = _extractDetail(response);
    switch (response.statusCode) {
      case 400:
      case 422:
        return ProviderApiException(
          detail ?? 'Permintaan tidak valid. Silakan coba lagi.',
          code: 'http_${response.statusCode}',
        );
      case 401:
        // Distinguish Multi Drive session expiry (WWW-Authenticate: Bearer) from Google grant errors.
        final wwwAuth = response.headers['www-authenticate'] ?? '';
        if (wwwAuth.toLowerCase().contains('bearer')) {
          return AuthSessionExpiredException(
            detail ?? 'Sesi Anda telah berakhir. Silakan masuk kembali.',
            code: 'session_expired',
          );
        }
        return OAuthAuthorizationRevokedException(
          detail ??
              'Otorisasi Google tidak valid atau telah dicabut. Silakan coba lagi.',
          code: 'google_oauth_revoked',
        );
      case 404:
        return ProviderApiException(
          detail ?? 'Akun drive tidak ditemukan atau tidak dimiliki oleh akun Anda.',
          code: 'drive_not_found',
        );
      case 409:
        return AccountIdentityMismatchException(
          detail ?? 'Akun Google yang dipilih tidak cocok dengan target otorisasi ulang.',
          code: 'reauth_account_mismatch',
        );
      case 503:
        if (detail != null &&
            detail.toLowerCase().contains('konfigurasi') &&
            detail.toLowerCase().contains('oauth')) {
          return OAuthConfigurationException(
            detail,
            code: 'backend_oauth_not_configured',
          );
        }
        return BackendUnavailableException(
          detail ?? 'Layanan Multi Drive atau Google sementara tidak tersedia.',
          code: 'service_unavailable',
        );
      default:
        if (response.statusCode >= 500) {
          return BackendUnavailableException(
            detail ??
                'Server Multi Drive mengalami gangguan sementara. Silakan coba lagi.',
            code: 'server_error_${response.statusCode}',
          );
        }
        return ProviderApiException(
          detail ?? 'Permintaan gagal diproses (HTTP ${response.statusCode}).',
          code: 'http_${response.statusCode}',
        );
    }
  }
}
