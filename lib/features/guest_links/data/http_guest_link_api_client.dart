import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../../core/errors/app_exceptions.dart';
import '../domain/guest_link_api_client.dart';
import '../domain/guest_link_models.dart';

class HttpGuestLinkApiClient implements GuestLinkApiClient {
  HttpGuestLinkApiClient({
    required this.baseUri,
    http.Client? httpClient,
    Duration requestTimeout = const Duration(seconds: 25),
  })  : _httpClient = httpClient ?? http.Client(),
        _timeout = requestTimeout;

  final Uri baseUri;
  final http.Client _httpClient;
  final Duration _timeout;

  Uri _endpoint(String path, [Map<String, String> query = const {}]) {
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
  Future<CreatedGuestLink> createGuestLink({
    required String accessToken,
    required String itemId,
    required int maxClaims,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/guest-links'),
        headers: _headers(accessToken),
        body: jsonEncode(<String, dynamic>{
          'item_id': itemId,
          'batas_unduhan': maxClaims,
        }),
      ),
    );
    if (response.statusCode == 201 || response.statusCode == 200) {
      return CreatedGuestLink.fromJson(_decodeMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<List<GuestLinkSummary>> listGuestLinks({
    required String accessToken,
    String? itemId,
  }) async {
    final query = <String, String>{
      if (itemId != null && itemId.isNotEmpty) 'item_id': itemId,
    };
    final response = await _send(
      () => _httpClient.get(
        _endpoint('/api/v1/guest-links', query),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      final decoded = _decodeMap(response);
      final rawItems = decoded['items'] as List<dynamic>? ?? const [];
      return rawItems
          .whereType<Map<String, dynamic>>()
          .map(GuestLinkSummary.fromJson)
          .toList(growable: false);
    }
    throw _mapHttpError(response);
  }

  @override
  Future<GuestClaimLogPage> listLinkLogs({
    required String accessToken,
    required String linkId,
    int limit = 25,
    int offset = 0,
  }) async {
    final response = await _send(
      () => _httpClient.get(
        _endpoint(
          '/api/v1/guest-links/$linkId/logs',
          <String, String>{'limit': '$limit', 'offset': '$offset'},
        ),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return GuestClaimLogPage.fromJson(_decodeMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<GuestLinkSummary> revokeGuestLink({
    required String accessToken,
    required String linkId,
  }) async {
    final response = await _send(
      () => _httpClient.delete(
        _endpoint('/api/v1/guest-links/$linkId'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return GuestLinkSummary.fromJson(_decodeMap(response));
    }
    throw _mapHttpError(response);
  }

  Future<http.Response> _send(Future<http.Response> Function() requestFn) async {
    try {
      return await requestFn().timeout(_timeout);
    } on TimeoutException {
      throw const BackendUnavailableException(
        'Permintaan ke server melebihi batas waktu. Periksa koneksi Anda lalu coba lagi.',
      );
    } on SocketException {
      throw const BackendUnavailableException(
        'Server Multi Drive tidak dapat dijangkau.',
      );
    } on http.ClientException {
      throw const BackendUnavailableException(
        'Gagal berkomunikasi dengan server Multi Drive.',
      );
    }
  }

  Map<String, dynamic> _decodeMap(http.Response response) {
    final body = utf8.decode(response.bodyBytes);
    final decoded = jsonDecode(body);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
    throw const InvalidOperationException('Format respons server tidak valid.');
  }

  Exception _mapHttpError(http.Response response) {
    String detail = 'Terjadi kesalahan pada server (${response.statusCode}).';
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic> && decoded['detail'] is String) {
        detail = decoded['detail'] as String;
      }
    } catch (_) {}

    if (response.statusCode == 401) {
      return AuthSessionExpiredException(detail);
    }
    if (response.statusCode == 403) {
      return DrivePermissionException(detail);
    }
    return InvalidOperationException(detail);
  }
}
