import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../../core/errors/app_exceptions.dart';
import '../domain/capacity_api_client.dart';
import '../domain/capacity_models.dart';

class HttpCapacityApiClient implements CapacityApiClient {
  HttpCapacityApiClient({
    required this.baseUri,
    http.Client? httpClient,
    Duration requestTimeout = const Duration(seconds: 30),
  })  : _httpClient = httpClient ?? http.Client(),
        _timeout = requestTimeout;

  final Uri baseUri;
  final http.Client _httpClient;
  final Duration _timeout;

  Uri _endpoint(String path, [Map<String, String>? query]) {
    final resolved = baseUri.resolve(path);
    return (query == null || query.isEmpty)
        ? resolved
        : resolved.replace(queryParameters: query);
  }

  Map<String, String> _headers(String accessToken) => <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
        'Accept': 'application/json',
        'Authorization': 'Bearer $accessToken',
        'ngrok-skip-browser-warning': 'true',
      };

  @override
  Future<CapacityDashboardData> getCapacityDashboard({
    required String accessToken,
    bool refresh = false,
  }) async {
    final response = await _send(
      () => _httpClient.get(
        _endpoint(
          '/api/v1/drives/capacity',
          refresh ? const <String, String>{'refresh': 'true'} : null,
        ),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return CapacityDashboardData.fromJson(_decodeMap(response));
    }
    throw _mapError(response);
  }

  @override
  Future<DriveCapacityItem> refreshDriveCapacity({
    required String accessToken,
    required String driveId,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/drives/$driveId/capacity/refresh'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return DriveCapacityItem.fromJson(_decodeMap(response));
    }
    throw _mapError(response);
  }

  Future<http.Response> _send(Future<http.Response> Function() fn) async {
    try {
      return await fn().timeout(_timeout);
    } on TimeoutException {
      throw const BackendUnavailableException(
        'Server Multi Drive tidak merespons saat memuat kapasitas.',
        code: 'capacity_timeout',
      );
    } on SocketException {
      throw const BackendUnavailableException(
        'Tidak dapat terhubung ke server Multi Drive. Periksa koneksi internet Anda.',
        code: 'capacity_unreachable',
      );
    } on HttpException {
      throw const BackendUnavailableException(
        'Terjadi gangguan komunikasi HTTP saat mengambil kapasitas.',
        code: 'capacity_http_error',
      );
    }
  }

  Map<String, dynamic> _decodeMap(http.Response response) {
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is Map<String, dynamic>) return decoded;
    throw const BackendUnavailableException(
      'Format respons kapasitas server tidak valid.',
      code: 'invalid_capacity_response',
    );
  }

  MultiDriveException _mapError(http.Response response) {
    String? detail;
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        detail = decoded['detail']?.toString();
      }
    } catch (_) {}
    if (response.statusCode == 401) {
      return AuthSessionExpiredException(
        detail ?? 'Sesi masuk Anda telah berakhir. Silakan masuk kembali.',
        code: 'session_expired',
      );
    }
    if (response.statusCode == 403 || response.statusCode == 404) {
      return DrivePermissionException(
        detail ?? 'Akun drive tidak ditemukan atau tidak diizinkan.',
        code: 'capacity_forbidden_or_missing',
      );
    }
    return BackendUnavailableException(
      detail ?? 'Gagal memuat data kapasitas dari server Multi Drive.',
      code: 'capacity_server_error',
    );
  }
}
