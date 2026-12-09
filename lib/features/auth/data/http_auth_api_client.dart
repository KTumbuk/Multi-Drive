import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../../core/errors/app_exceptions.dart';
import '../domain/auth_repository.dart';
import '../domain/auth_user.dart';

/// HTTP client communicating with the Multi Drive FastAPI backend on Ubuntu Server.
///
/// Flutter never connects directly to PostgreSQL; all authentication, password
/// hashing, and session validation occur on the backend.
class HttpAuthApiClient implements AuthApiClient {
  HttpAuthApiClient({
    required this.baseUri,
    http.Client? httpClient,
    this._timeout = const Duration(seconds: 15),
  }) : _httpClient = httpClient ?? http.Client();

  final Uri baseUri;
  final http.Client _httpClient;
  final Duration _timeout;

  Uri _endpoint(String path) => baseUri.resolve(path);

  Map<String, String> _jsonHeaders({String? accessToken}) {
    final headers = <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
      'ngrok-skip-browser-warning': 'true',
    };
    if (accessToken != null && accessToken.isNotEmpty) {
      headers['Authorization'] = 'Bearer $accessToken';
    }
    return headers;
  }

  @override
  Future<AuthSession> register({
    required String nama,
    required String email,
    required String password,
    required String konfirmasiPassword,
    String? clientInfo,
  }) async {
    final response = await _send(() {
      return _httpClient.post(
        _endpoint('/api/v1/auth/register'),
        headers: _jsonHeaders(),
        body: jsonEncode(<String, dynamic>{
          'nama': nama.trim(),
          'email': email.trim().toLowerCase(),
          'password': password,
          'konfirmasi_password': konfirmasiPassword,
          'client_info': ?clientInfo,
        }),
      );
    });

    if (response.statusCode == 201 || response.statusCode == 200) {
      return _parseAuthSessionResponse(response);
    }
    throw _mapHttpError(response, isLogin: false);
  }

  @override
  Future<AuthSession> login({
    required String email,
    required String password,
    String? clientInfo,
  }) async {
    final response = await _send(() {
      return _httpClient.post(
        _endpoint('/api/v1/auth/login'),
        headers: _jsonHeaders(),
        body: jsonEncode(<String, dynamic>{
          'email': email.trim().toLowerCase(),
          'password': password,
          'client_info': ?clientInfo,
        }),
      );
    });

    if (response.statusCode == 200) {
      return _parseAuthSessionResponse(response);
    }
    throw _mapHttpError(response, isLogin: true);
  }

  @override
  Future<AuthSession> validateSession({
    required String accessToken,
  }) async {
    final response = await _send(() {
      return _httpClient.get(
        _endpoint('/api/v1/auth/me'),
        headers: _jsonHeaders(accessToken: accessToken),
      );
    });

    if (response.statusCode == 200) {
      final body = _decodeJsonMap(response);
      final userJson = body['user'];
      final sessionJson = body['session'];
      if (userJson is! Map<String, dynamic> ||
          sessionJson is! Map<String, dynamic>) {
        throw const BackendUnavailableException(
          'Format respons verifikasi sesi dari server tidak valid.',
          code: 'invalid_me_response',
        );
      }
      final expiresRaw = sessionJson['expires_at']?.toString() ?? '';
      final expiresAt = DateTime.tryParse(expiresRaw)?.toUtc();
      if (expiresAt == null) {
        throw const BackendUnavailableException(
          'Informasi masa berlaku sesi dari server tidak valid.',
          code: 'invalid_session_expiry',
        );
      }
      return AuthSession(
        accessToken: accessToken,
        expiresAt: expiresAt,
        user: AuthUser.fromJson(userJson),
      );
    }

    if (response.statusCode == 401 || response.statusCode == 403) {
      throw AuthSessionExpiredException(
        _extractDetail(response) ??
            'Sesi Anda telah berakhir. Silakan masuk kembali.',
        code: 'session_expired',
      );
    }

    throw _mapHttpError(response, isLogin: false);
  }

  @override
  Future<void> logout({
    required String accessToken,
  }) async {
    final response = await _send(() {
      return _httpClient.post(
        _endpoint('/api/v1/auth/logout'),
        headers: _jsonHeaders(accessToken: accessToken),
      );
    });

    // 200 means revoked; 401 means already expired/revoked on server.
    if (response.statusCode == 200 || response.statusCode == 401) {
      return;
    }

    throw _mapHttpError(response, isLogin: false);
  }

  @override
  Future<void> syncDriveMetadata({
    required String accessToken,
    required String provider,
    required String remoteAccountId,
    String? accountEmail,
    int? kapasitasTotal,
    int? kapasitasTerpakai,
  }) async {
    final response = await _send(() {
      return _httpClient.post(
        _endpoint('/api/v1/drives/metadata'),
        headers: _jsonHeaders(accessToken: accessToken),
        body: jsonEncode(<String, dynamic>{
          'provider': provider,
          'remote_account_id': remoteAccountId,
          'account_email': ?accountEmail,
          'kapasitas_total': ?kapasitasTotal,
          'kapasitas_terpakai': ?kapasitasTerpakai,
        }),
      );
    });

    if (response.statusCode == 200 || response.statusCode == 201) {
      return;
    }
    if (response.statusCode == 401) {
      throw const AuthSessionExpiredException(
        'Sesi Anda telah berakhir. Silakan masuk kembali.',
        code: 'session_expired',
      );
    }
    throw _mapHttpError(response, isLogin: false);
  }

  Future<http.Response> _send(Future<http.Response> Function() request) async {
    try {
      return await request().timeout(_timeout);
    } on TimeoutException {
      throw const BackendUnavailableException(
        'Waktu koneksi ke server Multi Drive habis. Periksa koneksi jaringan Anda lalu coba lagi.',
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

  AuthSession _parseAuthSessionResponse(http.Response response) {
    final body = _decodeJsonMap(response);
    final accessToken = body['access_token']?.toString().trim() ?? '';
    final expiresRaw = body['expires_at']?.toString() ?? '';
    final expiresAt = DateTime.tryParse(expiresRaw)?.toUtc();
    final userJson = body['user'];

    if (accessToken.isEmpty ||
        expiresAt == null ||
        userJson is! Map<String, dynamic>) {
      throw const BackendUnavailableException(
        'Respons autentikasi dari server tidak valid.',
        code: 'invalid_auth_response',
      );
    }

    return AuthSession(
      accessToken: accessToken,
      expiresAt: expiresAt,
      user: AuthUser.fromJson(userJson),
    );
  }

  Map<String, dynamic> _decodeJsonMap(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
    } catch (_) {
      // Handled below.
    }
    throw const BackendUnavailableException(
      'Server mengembalikan format respons yang tidak dikenali.',
      code: 'invalid_json',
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

  MultiDriveException _mapHttpError(
    http.Response response, {
    required bool isLogin,
  }) {
    final detail = _extractDetail(response);
    switch (response.statusCode) {
      case 400:
      case 422:
        return AuthValidationException(
          detail ?? 'Data yang dimasukkan tidak valid. Periksa kembali isian Anda.',
          code: 'validation_error',
        );
      case 401:
        if (isLogin) {
          return AuthCredentialsException(
            detail ?? 'Email atau kata sandi salah.',
            code: 'invalid_credentials',
          );
        }
        return AuthSessionExpiredException(
          detail ?? 'Sesi Anda telah berakhir. Silakan masuk kembali.',
          code: 'session_expired',
        );
      case 409:
        return AuthDuplicateEmailException(
          detail ??
              'Email ini sudah terdaftar. Silakan gunakan email lain atau masuk ke akun Anda.',
          code: 'duplicate_email',
        );
      case 429:
        return AuthRateLimitException(
          detail ?? 'Terlalu banyak percobaan. Silakan tunggu sebentar lalu coba lagi.',
          code: 'rate_limited',
        );
      default:
        if (response.statusCode >= 500) {
          return BackendUnavailableException(
            detail ??
                'Server Multi Drive sedang mengalami gangguan. Silakan coba lagi nanti.',
            code: 'server_error_${response.statusCode}',
          );
        }
        return BackendUnavailableException(
          detail ?? 'Permintaan tidak dapat diproses (kode ${response.statusCode}).',
          code: 'http_${response.statusCode}',
        );
    }
  }
}
