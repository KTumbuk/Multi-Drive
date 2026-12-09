import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../../core/errors/app_exceptions.dart';
import '../domain/activity_api_client.dart';
import '../domain/activity_models.dart';

class HttpActivityApiClient implements ActivityApiClient {
  HttpActivityApiClient({
    required this.baseUri,
    http.Client? httpClient,
    Duration requestTimeout = const Duration(seconds: 25),
  })  : _httpClient = httpClient ?? http.Client(),
        _timeout = requestTimeout;

  final Uri baseUri;
  final http.Client _httpClient;
  final Duration _timeout;

  Uri _endpoint(String path, Map<String, String> query) {
    final resolved = baseUri.resolve(path);
    return query.isEmpty ? resolved : resolved.replace(queryParameters: query);
  }

  Map<String, String> _headers(String accessToken) => <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
        'Accept': 'application/json',
        'Authorization': 'Bearer $accessToken',
        'ngrok-skip-browser-warning': 'true',
      };

  @override
  Future<ActivityPageResult> listActivities({
    required String accessToken,
    int limit = 25,
    int offset = 0,
    String? activityType,
    String? category,
    DateTime? dateFrom,
    DateTime? dateTo,
  }) async {
    final query = <String, String>{
      'limit': '$limit',
      'offset': '$offset',
      if (activityType != null && activityType.isNotEmpty)
        'activity_type': activityType,
      if (category != null && category.isNotEmpty) 'category': category,
      if (dateFrom != null) 'date_from': dateFrom.toUtc().toIso8601String(),
      if (dateTo != null) 'date_to': dateTo.toUtc().toIso8601String(),
    };
    final response = await _send(
      () => _httpClient.get(
        _endpoint('/api/v1/activities', query),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        return ActivityPageResult.fromJson(decoded);
      }
      throw const BackendUnavailableException(
        'Format respons riwayat aktivitas tidak valid.',
        code: 'invalid_activity_response',
      );
    }
    throw _mapError(response);
  }

  Future<http.Response> _send(Future<http.Response> Function() fn) async {
    try {
      return await fn().timeout(_timeout);
    } on TimeoutException {
      throw const BackendUnavailableException(
        'Server Multi Drive tidak merespons saat memuat riwayat aktivitas.',
        code: 'activity_timeout',
      );
    } on SocketException {
      throw const BackendUnavailableException(
        'Tidak dapat terhubung ke server Multi Drive. Periksa koneksi internet Anda.',
        code: 'activity_unreachable',
      );
    } on HttpException {
      throw const BackendUnavailableException(
        'Terjadi gangguan komunikasi HTTP saat mengambil riwayat aktivitas.',
        code: 'activity_http_error',
      );
    }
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
    return BackendUnavailableException(
      detail ?? 'Gagal memuat riwayat aktivitas dari server Multi Drive.',
      code: 'activity_server_error',
    );
  }
}
