import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../../core/errors/app_exceptions.dart';
import '../domain/backend_file_api_client.dart';
import '../domain/drive_file_item.dart';
import '../domain/drive_file_query.dart';
import '../domain/file_transfer_state.dart';

/// HTTP & streaming client communicating with the Multi Drive Ubuntu backend
/// File Explorer, Search, Upload, and Download endpoints.
class HttpBackendFileApiClient implements BackendFileApiClient {
  HttpBackendFileApiClient({
    required this.baseUri,
    http.Client? httpClient,
    Duration requestTimeout = const Duration(seconds: 45),
  })  : _httpClient = httpClient ?? http.Client(),
        _timeout = requestTimeout;

  final Uri baseUri;
  final http.Client _httpClient;
  final Duration _timeout;

  Uri _endpoint(String path, [Map<String, String>? queryParameters]) {
    final resolved = baseUri.resolve(path);
    if (queryParameters == null || queryParameters.isEmpty) {
      return resolved;
    }
    return resolved.replace(queryParameters: queryParameters);
  }

  Map<String, String> _jsonHeaders(String accessToken) => <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
        'Accept': 'application/json',
        'Authorization': 'Bearer $accessToken',
        'ngrok-skip-browser-warning': 'true',
      };

  @override
  Future<AggregatedFileListResult> listItems({
    required String accessToken,
    String? driveId,
    String? parentItemId,
    String? parentProviderId,
    bool sharedWithMe = false,
    bool foldersOnly = false,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  }) async {
    final query = <String, String>{
      'page_size': '$pageSize',
      'refresh': 'true',
      if (parentItemId != null && parentItemId.isNotEmpty)
        'parent_item_id': parentItemId,
      if (parentProviderId != null && parentProviderId.isNotEmpty)
        'parent_provider_id': parentProviderId,
      if (sharedWithMe) 'shared_with_me': 'true',
      if (foldersOnly) 'folders_only': 'true',
      if (pageTokensByDriveId.isNotEmpty)
        'page_tokens_json': jsonEncode(pageTokensByDriveId),
    };

    final path = (driveId != null && driveId.isNotEmpty)
        ? '/api/v1/drives/$driveId/items'
        : '/api/v1/items';
    if (driveId != null &&
        driveId.isNotEmpty &&
        pageTokensByDriveId[driveId] != null) {
      query.remove('page_tokens_json');
      query['page_token'] = pageTokensByDriveId[driveId]!;
    }

    final response = await _send(
      () => _httpClient.get(
        _endpoint(path, query),
        headers: _jsonHeaders(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return _parseFileListResponse(response);
    }
    throw _mapHttpError(response);
  }

  @override
  Future<AggregatedFileListResult> searchItems({
    required String accessToken,
    required String query,
    String? driveId,
    Map<String, String> pageTokensByDriveId = const <String, String>{},
    int pageSize = 50,
  }) async {
    final params = <String, String>{
      'q': query.trim(),
      'page_size': '$pageSize',
      if (driveId != null && driveId.isNotEmpty) 'drive_id': driveId,
      if (pageTokensByDriveId.isNotEmpty)
        'page_tokens_json': jsonEncode(pageTokensByDriveId),
    };
    final response = await _send(
      () => _httpClient.get(
        _endpoint('/api/v1/search', params),
        headers: _jsonHeaders(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return _parseFileListResponse(response);
    }
    throw _mapHttpError(response);
  }

  @override
  Future<List<FolderBreadcrumb>> getBreadcrumbs({
    required String accessToken,
    required String itemId,
  }) async {
    final response = await _send(
      () => _httpClient.get(
        _endpoint('/api/v1/items/$itemId/breadcrumbs'),
        headers: _jsonHeaders(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      final decoded = _decodeJson(response);
      if (decoded is! List) {
        return const <FolderBreadcrumb>[];
      }
      return decoded.whereType<Map<String, dynamic>>().map((entry) {
        return FolderBreadcrumb(
          itemId: entry['item_id']?.toString(),
          driveId: entry['drive_id']?.toString() ?? '',
          accountEmail: entry['account_email']?.toString() ?? '',
          folderId: entry['provider_item_id']?.toString() ?? '',
          name: entry['nama_item']?.toString() ?? '',
        );
      }).toList(growable: false);
    }
    throw _mapHttpError(response);
  }

  @override
  Future<DriveFileItem> createFolder({
    required String accessToken,
    String? driveId,
    required String name,
    String? parentItemId,
    String? parentProviderId,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/items/folders'),
        headers: _jsonHeaders(accessToken),
        body: jsonEncode(<String, dynamic>{
          if (driveId != null && driveId.isNotEmpty) 'drive_id': driveId,
          'name': name,
          if (parentItemId != null && parentItemId.isNotEmpty)
            'parent_item_id': parentItemId,
          if (parentProviderId != null && parentProviderId.isNotEmpty)
            'parent_provider_id': parentProviderId,
        }),
      ),
    );
    if (response.statusCode == 201 || response.statusCode == 200) {
      return DriveFileItem.fromBackendJson(_decodeJsonMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<DriveFileItem> uploadFile({
    required String accessToken,
    String? driveId,
    required File localFile,
    required String fileName,
    required String mimeType,
    String? parentItemId,
    String? parentProviderId,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) async {
    if (!await localFile.exists()) {
      throw const InvalidOperationException(
        'File lokal yang dipilih tidak lagi ditemukan.',
        code: 'local_file_missing',
      );
    }
    final fileLength = await localFile.length();
    final boundary =
        '----MultiDriveBoundary${DateTime.now().microsecondsSinceEpoch}';

    final prefixBuf = StringBuffer();
    void addField(String name, String value) {
      prefixBuf
        ..write('--$boundary\r\n')
        ..write('Content-Disposition: form-data; name="$name"\r\n\r\n')
        ..write('$value\r\n');
    }

    if (driveId != null && driveId.isNotEmpty) {
      addField('drive_id', driveId);
    }
    addField('filename', fileName);
    if (parentItemId != null && parentItemId.isNotEmpty) {
      addField('parent_item_id', parentItemId);
    }
    if (parentProviderId != null && parentProviderId.isNotEmpty) {
      addField('parent_provider_id', parentProviderId);
    }

    final safeDispositionName = fileName.replaceAll('"', '_');
    prefixBuf
      ..write('--$boundary\r\n')
      ..write(
        'Content-Disposition: form-data; name="file"; filename="$safeDispositionName"\r\n',
      )
      ..write('Content-Type: $mimeType\r\n\r\n');

    final prefixBytes = utf8.encode(prefixBuf.toString());
    final suffixBytes = utf8.encode('\r\n--$boundary--\r\n');
    final totalContentLength =
        prefixBytes.length + fileLength + suffixBytes.length;

    final ioClient = HttpClient();
    ioClient.connectionTimeout = const Duration(seconds: 15);
    HttpClientRequest? request;
    try {
      request = await ioClient.postUrl(_endpoint('/api/v1/items/upload'));
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer $accessToken',
      );
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers.set('ngrok-skip-browser-warning', 'true');
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'multipart/form-data; boundary=$boundary',
      );
      request.contentLength = totalContentLength;

      cancelToken?.addListener(() {
        try {
          request?.abort();
        } catch (_) {}
      });

      request.add(prefixBytes);
      var sentBytes = 0;
      onProgress?.call(0, fileLength);

      await for (final chunk in localFile.openRead()) {
        if (cancelToken?.isCancelled == true) {
          request.abort();
          throw const FileTransferCancelledException(
            'Proses unggah file dibatalkan oleh pengguna.',
            code: 'upload_cancelled',
          );
        }
        request.add(chunk);
        sentBytes += chunk.length;
        onProgress?.call(sentBytes, fileLength);
      }

      request.add(suffixBytes);
      final response = await request.close();
      final bodyBytes = await response.fold<List<int>>(
        <int>[],
        (acc, chunk) => acc..addAll(chunk),
      );
      final httpResp = http.Response.bytes(
        bodyBytes,
        response.statusCode,
        headers: _flattenHeaders(response.headers),
      );

      if (httpResp.statusCode == 201 || httpResp.statusCode == 200) {
        onProgress?.call(fileLength, fileLength);
        return DriveFileItem.fromBackendJson(_decodeJsonMap(httpResp));
      }
      throw _mapHttpError(httpResp);
    } on FileTransferCancelledException {
      rethrow;
    } on MultiDriveException {
      rethrow;
    } on SocketException {
      if (cancelToken?.isCancelled == true) {
        throw const FileTransferCancelledException(
          'Proses unggah file dibatalkan oleh pengguna.',
          code: 'upload_cancelled',
        );
      }
      throw const BackendUnavailableException(
        'Koneksi ke server Multi Drive terputus saat mengunggah file.',
        code: 'upload_network_error',
      );
    } on HttpException {
      if (cancelToken?.isCancelled == true) {
        throw const FileTransferCancelledException(
          'Proses unggah file dibatalkan oleh pengguna.',
          code: 'upload_cancelled',
        );
      }
      throw const BackendUnavailableException(
        'Gagal mengunggah file ke server Multi Drive.',
        code: 'upload_http_error',
      );
    } finally {
      ioClient.close(force: cancelToken?.isCancelled == true);
    }
  }

  @override
  Future<void> downloadItem({
    required String accessToken,
    required String itemId,
    required File destinationFile,
    String? exportMimeType,
    int? expectedSizeBytes,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) async {
    final query = <String, String>{
      if (exportMimeType != null && exportMimeType.isNotEmpty)
        'export_mime_type': exportMimeType,
    };
    final uri = _endpoint('/api/v1/items/$itemId/download', query);
    final tempFile = File('${destinationFile.path}.multidrive.part');

    final ioClient = HttpClient();
    ioClient.connectionTimeout = const Duration(seconds: 15);
    HttpClientRequest? request;
    IOSink? sink;
    try {
      request = await ioClient.getUrl(uri);
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer $accessToken',
      );
      request.headers.set('ngrok-skip-browser-warning', 'true');

      cancelToken?.addListener(() {
        try {
          request?.abort();
        } catch (_) {}
      });

      final response = await request.close();
      if (response.statusCode != 200) {
        final errBytes = await response.fold<List<int>>(
          <int>[],
          (acc, chunk) => acc..addAll(chunk),
        );
        throw _mapHttpError(
          http.Response.bytes(
            errBytes,
            response.statusCode,
            headers: _flattenHeaders(response.headers),
          ),
        );
      }

      final totalBytes =
          response.contentLength > 0 ? response.contentLength : expectedSizeBytes;
      await destinationFile.parent.create(recursive: true);
      sink = tempFile.openWrite();
      var received = 0;
      onProgress?.call(0, totalBytes);

      await for (final chunk in response) {
        if (cancelToken?.isCancelled == true) {
          throw const FileTransferCancelledException(
            'Proses unduhan dibatalkan oleh pengguna.',
            code: 'download_cancelled',
          );
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, totalBytes);
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (await destinationFile.exists()) {
        await destinationFile.delete();
      }
      await tempFile.rename(destinationFile.path);
    } on FileTransferCancelledException {
      await _cleanupTemp(sink, tempFile);
      rethrow;
    } on MultiDriveException {
      await _cleanupTemp(sink, tempFile);
      rethrow;
    } on SocketException {
      await _cleanupTemp(sink, tempFile);
      if (cancelToken?.isCancelled == true) {
        throw const FileTransferCancelledException(
          'Proses unduhan dibatalkan oleh pengguna.',
          code: 'download_cancelled',
        );
      }
      throw const BackendUnavailableException(
        'Koneksi ke server Multi Drive terputus saat mengunduh file.',
        code: 'download_network_error',
      );
    } on HttpException {
      await _cleanupTemp(sink, tempFile);
      throw const BackendUnavailableException(
        'Gagal mengunduh file dari server Multi Drive.',
        code: 'download_http_error',
      );
    } finally {
      ioClient.close(force: cancelToken?.isCancelled == true);
    }
  }

  @override
  Future<DriveFileItem> renameItem({
    required String accessToken,
    required String itemId,
    required String newName,
  }) async {
    final response = await _send(
      () => _httpClient.patch(
        _endpoint('/api/v1/items/$itemId'),
        headers: _jsonHeaders(accessToken),
        body: jsonEncode(<String, dynamic>{'name': newName}),
      ),
    );
    if (response.statusCode == 200) {
      return DriveFileItem.fromBackendJson(_decodeJsonMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<DriveFileItem> moveItem({
    required String accessToken,
    required String itemId,
    String? destinationParentItemId,
    String? destinationParentProviderId,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/items/$itemId/move'),
        headers: _jsonHeaders(accessToken),
        body: jsonEncode(<String, dynamic>{
          if (destinationParentItemId != null &&
              destinationParentItemId.isNotEmpty)
            'destination_parent_item_id': destinationParentItemId,
          if (destinationParentProviderId != null &&
              destinationParentProviderId.isNotEmpty)
            'destination_parent_provider_id': destinationParentProviderId,
        }),
      ),
    );
    if (response.statusCode == 200) {
      return DriveFileItem.fromBackendJson(_decodeJsonMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<String> trashItem({
    required String accessToken,
    required String itemId,
  }) async {
    final response = await _send(
      () => _httpClient.delete(
        _endpoint('/api/v1/items/$itemId'),
        headers: _jsonHeaders(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      final body = _decodeJsonMap(response);
      return body['message']?.toString() ??
          'Item berhasil dipindahkan ke Sampah Google Drive.';
    }
    throw _mapHttpError(response);
  }

  AggregatedFileListResult _parseFileListResponse(http.Response response) {
    final body = _decodeJsonMap(response);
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
                  'Gagal memuat file untuk akun ini.',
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

  Future<void> _cleanupTemp(IOSink? sink, File tempFile) async {
    try {
      await sink?.close();
    } catch (_) {}
    try {
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
    } catch (_) {}
  }

  Map<String, String> _flattenHeaders(HttpHeaders headers) {
    final map = <String, String>{};
    headers.forEach((name, values) {
      if (values.isNotEmpty) {
        map[name.toLowerCase()] = values.join(', ');
      }
    });
    return map;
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
    } catch (_) {}
    return null;
  }

  MultiDriveException _mapHttpError(http.Response response) {
    final detail = _extractDetail(response);
    switch (response.statusCode) {
      case 400:
      case 422:
        return InvalidOperationException(
          detail ?? 'Permintaan tidak valid.',
          code: 'http_${response.statusCode}',
        );
      case 401:
        final wwwAuth = response.headers['www-authenticate'] ?? '';
        if (wwwAuth.toLowerCase().contains('bearer')) {
          return AuthSessionExpiredException(
            detail ?? 'Sesi Anda telah berakhir. Silakan masuk kembali.',
            code: 'session_expired',
          );
        }
        return OAuthAuthorizationRevokedException(
          detail ??
              'Otorisasi Google Drive telah kedaluwarsa atau dicabut. Silakan lakukan Otorisasi Ulang.',
          code: 'google_oauth_revoked',
        );
      case 403:
        return DrivePermissionException(
          detail ?? 'Anda tidak memiliki izin untuk melakukan operasi ini.',
          code: 'permission_denied',
        );
      case 404:
        return ProviderApiException(
          detail ?? 'File atau folder tidak ditemukan.',
          code: 'not_found',
        );
      case 429:
        return ProviderApiException(
          detail ??
              'Terlalu banyak permintaan ke Google Drive. Silakan tunggu sebentar.',
          code: 'rate_limited',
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
          detail ?? 'Operasi gagal diproses (HTTP ${response.statusCode}).',
          code: 'http_${response.statusCode}',
        );
    }
  }
}
