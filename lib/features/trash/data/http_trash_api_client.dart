import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../../core/errors/app_exceptions.dart';
import '../../file_explorer/domain/drive_file_item.dart';
import '../../file_explorer/domain/drive_file_query.dart';
import '../domain/trash_api_client.dart';

class HttpTrashApiClient implements TrashApiClient {
  HttpTrashApiClient({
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
  Future<AggregatedFileListResult> listTrashedItems({
    required String accessToken,
    String? driveId,
    String? searchQuery,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  }) async {
    final query = <String, String>{
      'page_size': '$pageSize',
      if (driveId != null && driveId.isNotEmpty) 'drive_id': driveId,
      if (searchQuery != null && searchQuery.trim().isNotEmpty)
        'q': searchQuery.trim(),
      if (pageTokensByDriveId.isNotEmpty)
        'page_tokens_json': jsonEncode(pageTokensByDriveId),
    };

    final response = await _send(
      () => _httpClient.get(
        _endpoint('/api/v1/trash', query),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return _parseFileListResponse(response);
    }
    throw _mapError(response, fallback: 'Gagal memuat daftar Sampah dari server.');
  }

  @override
  Future<DriveFileItem> restoreItem({
    required String accessToken,
    required String itemId,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/trash/$itemId/restore'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return DriveFileItem.fromBackendJson(_decodeMap(response));
    }
    throw _mapError(response, fallback: 'Gagal memulihkan item dari Sampah.');
  }

  @override
  Future<String> deleteItemPermanently({
    required String accessToken,
    required String itemId,
  }) async {
    final response = await _send(
      () => _httpClient.delete(
        _endpoint('/api/v1/trash/$itemId'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      final body = _decodeMap(response);
      return body['message']?.toString() ??
          'Item berhasil dihapus secara permanen.';
    }
    throw _mapError(response, fallback: 'Gagal menghapus item secara permanen.');
  }

  @override
  Future<String> emptyTrash({
    required String accessToken,
    String? driveId,
  }) async {
    final query = <String, String>{
      if (driveId != null && driveId.isNotEmpty) 'drive_id': driveId,
    };
    final response = await _send(
      () => _httpClient.delete(
        _endpoint('/api/v1/trash', query),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      final body = _decodeMap(response);
      return body['message']?.toString() ?? 'Sampah berhasil dikosongkan.';
    }
    throw _mapError(response, fallback: 'Gagal mengosongkan Sampah.');
  }

  AggregatedFileListResult _parseFileListResponse(http.Response response) {
    final body = _decodeMap(response);
    final rawItems = body['items'];
    final items = rawItems is List
        ? rawItems
            .whereType<Map<String, dynamic>>()
            .map(DriveFileItem.fromBackendJson)
            .toList(growable: false)
        : const <DriveFileItem>[];

    final rawTokens = body['next_page_tokens'];
    final nextTokens = <String, String>{};
    if (rawTokens is Map) {
      rawTokens.forEach((key, value) {
        if (key is String && value is String && value.isNotEmpty) {
          nextTokens[key] = value;
        }
      });
    }

    final rawFailures = body['account_failures'];
    final failures = rawFailures is List
        ? rawFailures.whereType<Map<String, dynamic>>().map((f) {
            return AccountListingFailure(
              driveId: f['drive_id']?.toString() ?? '',
              accountEmail: f['account_email']?.toString() ?? '',
              message: f['message']?.toString() ??
                  'Gagal memuat daftar sampah akun.',
              requiresReauth: f['requires_reauth'] == true,
            );
          }).toList(growable: false)
        : const <AccountListingFailure>[];

    return AggregatedFileListResult(
      items: items,
      nextPageTokensByDriveId: nextTokens,
      accountFailures: failures,
    );
  }

  Map<String, dynamic> _decodeMap(http.Response response) {
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
    throw const BackendUnavailableException(
      'Format respons server Multi Drive tidak valid.',
      code: 'invalid_trash_response',
    );
  }

  Future<http.Response> _send(Future<http.Response> Function() fn) async {
    try {
      return await fn().timeout(_timeout);
    } on TimeoutException {
      throw const BackendUnavailableException(
        'Server Multi Drive tidak merespons saat memproses Sampah.',
        code: 'trash_timeout',
      );
    } on SocketException {
      throw const BackendUnavailableException(
        'Tidak dapat terhubung ke server Multi Drive. Periksa koneksi internet Anda.',
        code: 'trash_unreachable',
      );
    } on HttpException {
      throw const BackendUnavailableException(
        'Terjadi gangguan komunikasi HTTP saat memproses Sampah.',
        code: 'trash_http_error',
      );
    }
  }

  MultiDriveException _mapError(
    http.Response response, {
    required String fallback,
  }) {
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
      detail ?? fallback,
      code: 'trash_server_error',
    );
  }
}
