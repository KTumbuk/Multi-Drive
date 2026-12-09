import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../../core/errors/app_exceptions.dart';
import '../domain/drive_file_item.dart';
import '../domain/drive_file_query.dart';
import '../domain/drive_files_gateway.dart';
import '../domain/file_transfer_state.dart';

/// Real Google Drive API v3 client for browsing and managing files and folders.
class GoogleDriveFilesApiClient implements DriveFilesGateway {
  GoogleDriveFilesApiClient({
    http.Client? httpClient,
    Uri? apiBaseUri,
    Uri? uploadBaseUri,
    this._requestTimeout = const Duration(seconds: 30),
  })  : _httpClient = httpClient ?? http.Client(),
        _ownsHttpClient = httpClient == null,
        _apiBaseUri = apiBaseUri ?? Uri.parse('https://www.googleapis.com'),
        _uploadBaseUri =
            uploadBaseUri ?? Uri.parse('https://www.googleapis.com');

  static const String fileFields =
      'id,name,mimeType,size,modifiedTime,parents,iconLink,thumbnailLink,'
      'shared,ownedByMe,trashed,webViewLink,'
      'capabilities(canEdit,canRename,canDelete,canTrash,'
      'canMoveItemWithinDrive,canAddChildren,canDownload)';

  static const String listFields = 'nextPageToken,files($fileFields)';

  final http.Client _httpClient;
  final bool _ownsHttpClient;
  final Uri _apiBaseUri;
  final Uri _uploadBaseUri;
  final Duration _requestTimeout;

  void dispose() {
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }

  /// Escapes a value for single-quoted Google Drive API v3 query literals.
  static String escapeDriveQueryLiteral(String value) {
    return value.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
  }

  @override
  Future<DriveFileListPage> listFiles({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    String? folderId,
    bool sharedWithMe = false,
    String? searchQuery,
    bool foldersOnly = false,
    String? pageToken,
    int pageSize = 50,
  }) async {
    final clauses = <String>['trashed = false'];
    if (foldersOnly) {
      clauses.add("mimeType = '${DriveFileItem.folderMimeType}'");
    }

    final trimmedSearch = searchQuery?.trim();
    if (trimmedSearch != null && trimmedSearch.isNotEmpty) {
      final escaped = escapeDriveQueryLiteral(trimmedSearch);
      clauses.add("name contains '$escaped'");
    } else if (sharedWithMe) {
      clauses.add('sharedWithMe = true');
    } else {
      final parentId = (folderId == null || folderId.isEmpty) ? 'root' : folderId;
      final escapedParent = escapeDriveQueryLiteral(parentId);
      clauses.add("'$escapedParent' in parents");
    }

    final queryParams = <String, String>{
      'q': clauses.join(' and '),
      'fields': listFields,
      'pageSize': pageSize.toString(),
      'orderBy': 'folder,name_natural',
      'spaces': 'drive',
      if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
    };

    final uri = _apiBaseUri.replace(
      path: '/drive/v3/files',
      queryParameters: queryParams,
    );

    final response = await _sendUnary(
      () => _httpClient
          .get(uri, headers: _authHeaders(accessToken))
          .timeout(_requestTimeout),
    );
    final payload = _decodeJsonMap(response.body);
    if (response.statusCode != HttpStatus.ok) {
      _throwDriveError(response.statusCode, payload, operation: 'memuat daftar file');
    }

    final rawFiles = payload['files'];
    final items = rawFiles is List
        ? rawFiles
            .whereType<Map<String, Object?>>()
            .map(
              (json) => DriveFileItem.fromGoogleJson(
                json,
                driveId: driveId,
                accountEmail: accountEmail,
              ),
            )
            .where((item) => item.fileId.isNotEmpty)
            .toList(growable: false)
        : const <DriveFileItem>[];

    final nextPage = payload['nextPageToken'] as String?;
    return DriveFileListPage(
      items: items,
      nextPageToken:
          nextPage != null && nextPage.isNotEmpty ? nextPage : null,
    );
  }

  @override
  Future<DriveFileItem> getFile({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String fileId,
  }) async {
    final uri = _apiBaseUri.replace(
      path: '/drive/v3/files/${Uri.encodeComponent(fileId)}',
      queryParameters: const <String, String>{'fields': fileFields},
    );

    final response = await _sendUnary(
      () => _httpClient
          .get(uri, headers: _authHeaders(accessToken))
          .timeout(_requestTimeout),
    );
    final payload = _decodeJsonMap(response.body);
    if (response.statusCode != HttpStatus.ok) {
      _throwDriveError(response.statusCode, payload, operation: 'memuat detail item');
    }

    return DriveFileItem.fromGoogleJson(
      payload,
      driveId: driveId,
      accountEmail: accountEmail,
    );
  }

  @override
  Future<DriveFileItem> createFolder({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String name,
    String? parentFolderId,
  }) async {
    final uri = _apiBaseUri.replace(
      path: '/drive/v3/files',
      queryParameters: const <String, String>{'fields': fileFields},
    );

    final metadata = <String, Object?>{
      'name': name,
      'mimeType': DriveFileItem.folderMimeType,
      if (parentFolderId != null &&
          parentFolderId.isNotEmpty &&
          parentFolderId != 'root')
        'parents': <String>[parentFolderId],
    };

    final response = await _sendUnary(
      () => _httpClient
          .post(
            uri,
            headers: <String, String>{
              ..._authHeaders(accessToken),
              HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
            },
            body: jsonEncode(metadata),
          )
          .timeout(_requestTimeout),
    );
    final payload = _decodeJsonMap(response.body);
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.created) {
      _throwDriveError(response.statusCode, payload, operation: 'membuat folder');
    }

    return DriveFileItem.fromGoogleJson(
      payload,
      driveId: driveId,
      accountEmail: accountEmail,
    );
  }

  @override
  Future<DriveFileItem> uploadFile({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required File localFile,
    required String fileName,
    required String mimeType,
    String? parentFolderId,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) async {
    if (!await localFile.exists()) {
      throw const InvalidOperationException(
        'File lokal yang dipilih tidak ditemukan.',
        code: 'local_file_missing',
      );
    }
    if (cancelToken?.isCancelled == true) {
      throw const FileTransferCancelledException('Unggahan file dibatalkan.');
    }

    final totalBytes = await localFile.length();
    onProgress?.call(0, totalBytes);

    // Step 1: Initiate Google Drive Resumable Upload session.
    final initUri = _uploadBaseUri.replace(
      path: '/upload/drive/v3/files',
      queryParameters: const <String, String>{
        'uploadType': 'resumable',
        'fields': fileFields,
      },
    );

    final metadata = <String, Object?>{
      'name': fileName,
      if (parentFolderId != null &&
          parentFolderId.isNotEmpty &&
          parentFolderId != 'root')
        'parents': <String>[parentFolderId],
    };

    final initResponse = await _sendUnary(
      () => _httpClient
          .post(
            initUri,
            headers: <String, String>{
              ..._authHeaders(accessToken),
              HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
              'X-Upload-Content-Type': mimeType,
              'X-Upload-Content-Length': totalBytes.toString(),
            },
            body: jsonEncode(metadata),
          )
          .timeout(_requestTimeout),
    );

    if (initResponse.statusCode != HttpStatus.ok) {
      final errPayload = _decodeJsonMap(initResponse.body);
      _throwDriveError(
        initResponse.statusCode,
        errPayload,
        operation: 'memulai unggahan file',
      );
    }

    final uploadLocation = initResponse.headers['location'];
    if (uploadLocation == null || uploadLocation.trim().isEmpty) {
      throw const ProviderApiException(
        'Google Drive tidak mengembalikan URL sesi unggahan (Location).',
        code: 'missing_upload_location',
      );
    }
    final uploadUri = Uri.parse(uploadLocation);

    if (cancelToken?.isCancelled == true) {
      throw const FileTransferCancelledException('Unggahan file dibatalkan.');
    }

    // Step 2: Upload content (0-byte files use unary PUT; non-empty stream chunks).
    if (totalBytes == 0) {
      final zeroResp = await _sendUnary(
        () => _httpClient
            .put(
              uploadUri,
              headers: <String, String>{
                HttpHeaders.contentTypeHeader: mimeType,
                HttpHeaders.contentLengthHeader: '0',
                HttpHeaders.acceptHeader: 'application/json',
              },
            )
            .timeout(_requestTimeout),
      );
      final payload = _decodeJsonMap(zeroResp.body);
      if (zeroResp.statusCode != HttpStatus.ok &&
          zeroResp.statusCode != HttpStatus.created) {
        _throwDriveError(
          zeroResp.statusCode,
          payload,
          operation: 'mengunggah file',
        );
      }
      onProgress?.call(0, 0);
      return DriveFileItem.fromGoogleJson(
        payload,
        driveId: driveId,
        accountEmail: accountEmail,
      );
    }

    final streamedRequest = http.StreamedRequest('PUT', uploadUri)
      ..contentLength = totalBytes
      ..headers[HttpHeaders.contentTypeHeader] = mimeType
      ..headers[HttpHeaders.acceptHeader] = 'application/json';

    final responseFuture = _httpClient.send(streamedRequest);
    var bytesSent = 0;

    try {
      await for (final chunk in localFile.openRead()) {
        if (cancelToken?.isCancelled == true) {
          streamedRequest.sink.addError(
            const FileTransferCancelledException('Unggahan file dibatalkan.'),
          );
          await streamedRequest.sink.close();
          // Swallow the aborted response future so it does not leak unhandled errors.
          unawaited(responseFuture.then((_) {}, onError: (_) {}));
          throw const FileTransferCancelledException('Unggahan file dibatalkan.');
        }
        streamedRequest.sink.add(chunk);
        bytesSent += chunk.length;
        onProgress?.call(bytesSent, totalBytes);
      }
      await streamedRequest.sink.close();
    } on FileTransferCancelledException {
      rethrow;
    } on SocketException {
      throw const ProviderNetworkException(
        'Koneksi terputus saat mengunggah file ke Google Drive.',
        code: 'upload_network_error',
      );
    } on http.ClientException {
      if (cancelToken?.isCancelled == true) {
        throw const FileTransferCancelledException('Unggahan file dibatalkan.');
      }
      throw const ProviderNetworkException(
        'Terjadi gangguan jaringan saat mengunggah file ke Google Drive.',
        code: 'upload_client_error',
      );
    }

    final streamedResponse = await _sendStreamed(() => responseFuture);
    final responseBody = await streamedResponse.stream.bytesToString();
    final payload = _decodeJsonMap(responseBody);

    if (streamedResponse.statusCode != HttpStatus.ok &&
        streamedResponse.statusCode != HttpStatus.created) {
      _throwDriveError(
        streamedResponse.statusCode,
        payload,
        operation: 'mengunggah file',
      );
    }

    onProgress?.call(totalBytes, totalBytes);
    return DriveFileItem.fromGoogleJson(
      payload,
      driveId: driveId,
      accountEmail: accountEmail,
    );
  }

  @override
  Future<void> downloadBinaryFile({
    required String accessToken,
    required String fileId,
    required File destinationFile,
    int? expectedSizeBytes,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) {
    final uri = _apiBaseUri.replace(
      path: '/drive/v3/files/${Uri.encodeComponent(fileId)}',
      queryParameters: const <String, String>{'alt': 'media'},
    );
    return _downloadToFile(
      uri: uri,
      accessToken: accessToken,
      destinationFile: destinationFile,
      expectedSizeBytes: expectedSizeBytes,
      operation: 'mengunduh file',
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<void> exportGoogleWorkspaceFile({
    required String accessToken,
    required String fileId,
    required String exportMimeType,
    required File destinationFile,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) {
    final uri = _apiBaseUri.replace(
      path: '/drive/v3/files/${Uri.encodeComponent(fileId)}/export',
      queryParameters: <String, String>{'mimeType': exportMimeType},
    );
    return _downloadToFile(
      uri: uri,
      accessToken: accessToken,
      destinationFile: destinationFile,
      expectedSizeBytes: null,
      operation: 'mengekspor dokumen Google Workspace',
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<DriveFileItem> renameItem({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String fileId,
    required String newName,
  }) async {
    final uri = _apiBaseUri.replace(
      path: '/drive/v3/files/${Uri.encodeComponent(fileId)}',
      queryParameters: const <String, String>{'fields': fileFields},
    );

    final response = await _sendUnary(
      () => _httpClient
          .patch(
            uri,
            headers: <String, String>{
              ..._authHeaders(accessToken),
              HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
            },
            body: jsonEncode(<String, Object?>{'name': newName}),
          )
          .timeout(_requestTimeout),
    );
    final payload = _decodeJsonMap(response.body);
    if (response.statusCode != HttpStatus.ok) {
      _throwDriveError(response.statusCode, payload, operation: 'mengubah nama item');
    }

    return DriveFileItem.fromGoogleJson(
      payload,
      driveId: driveId,
      accountEmail: accountEmail,
    );
  }

  @override
  Future<DriveFileItem> moveItem({
    required String accessToken,
    required String driveId,
    required String accountEmail,
    required String fileId,
    required String newParentFolderId,
    required List<String> previousParentIds,
  }) async {
    final removeParents = previousParentIds
        .where((id) => id.trim().isNotEmpty && id != newParentFolderId)
        .join(',');

    final uri = _apiBaseUri.replace(
      path: '/drive/v3/files/${Uri.encodeComponent(fileId)}',
      queryParameters: <String, String>{
        'addParents': newParentFolderId,
        if (removeParents.isNotEmpty) 'removeParents': removeParents,
        'fields': fileFields,
      },
    );

    final response = await _sendUnary(
      () => _httpClient
          .patch(
            uri,
            headers: <String, String>{
              ..._authHeaders(accessToken),
              HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
            },
            body: '{}',
          )
          .timeout(_requestTimeout),
    );
    final payload = _decodeJsonMap(response.body);
    if (response.statusCode != HttpStatus.ok) {
      _throwDriveError(response.statusCode, payload, operation: 'memindahkan item');
    }

    return DriveFileItem.fromGoogleJson(
      payload,
      driveId: driveId,
      accountEmail: accountEmail,
    );
  }

  @override
  Future<void> moveToTrash({
    required String accessToken,
    required String fileId,
  }) async {
    // Always use PATCH {trashed: true} — never permanent DELETE.
    final uri = _apiBaseUri.replace(
      path: '/drive/v3/files/${Uri.encodeComponent(fileId)}',
      queryParameters: const <String, String>{'fields': 'id,name,trashed'},
    );

    final response = await _sendUnary(
      () => _httpClient
          .patch(
            uri,
            headers: <String, String>{
              ..._authHeaders(accessToken),
              HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
            },
            body: jsonEncode(const <String, Object?>{'trashed': true}),
          )
          .timeout(_requestTimeout),
    );
    if (response.statusCode != HttpStatus.ok) {
      final payload = _decodeJsonMap(response.body);
      _throwDriveError(
        response.statusCode,
        payload,
        operation: 'memindahkan item ke sampah',
      );
    }
  }

  Future<void> _downloadToFile({
    required Uri uri,
    required String accessToken,
    required File destinationFile,
    required int? expectedSizeBytes,
    required String operation,
    TransferProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw const FileTransferCancelledException('Pengunduhan dibatalkan.');
    }

    final request = http.Request('GET', uri)
      ..headers[HttpHeaders.authorizationHeader] = 'Bearer $accessToken';

    final response = await _sendStreamed(() => _httpClient.send(request));

    if (response.statusCode != HttpStatus.ok) {
      final errBody = await response.stream.bytesToString();
      final payload = _decodeJsonMap(errBody);
      _throwDriveError(response.statusCode, payload, operation: operation);
    }

    final totalBytes = response.contentLength ?? expectedSizeBytes;
    onProgress?.call(0, totalBytes);

    final parentDir = destinationFile.parent;
    if (!await parentDir.exists()) {
      await parentDir.create(recursive: true);
    }

    // Write into a temporary sibling file first so an aborted transfer never
    // leaves a partial or corrupted file at the user's chosen destination.
    final tempFile = File('${destinationFile.path}.multidrive.part');
    IOSink? sink;
    var receivedBytes = 0;

    try {
      sink = tempFile.openWrite();
      await for (final chunk in response.stream) {
        if (cancelToken?.isCancelled == true) {
          throw const FileTransferCancelledException('Pengunduhan dibatalkan.');
        }
        sink.add(chunk);
        receivedBytes += chunk.length;
        onProgress?.call(receivedBytes, totalBytes);
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (await destinationFile.exists()) {
        await destinationFile.delete();
      }
      await tempFile.rename(destinationFile.path);
    } catch (e) {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      await _safeDeleteFile(tempFile);
      if (e is MultiDriveException) {
        rethrow;
      }
      if (e is SocketException || e is http.ClientException) {
        throw const ProviderNetworkException(
          'Koneksi terputus saat mengunduh file dari Google Drive.',
          code: 'download_network_error',
        );
      }
      throw LocalStorageException(
        'Gagal menyimpan file hasil unduhan ke lokasi tujuan ($e).',
        code: 'download_write_failed',
      );
    }
  }

  Future<http.Response> _sendUnary(
    Future<http.Response> Function() execute,
  ) async {
    try {
      return await execute();
    } on TimeoutException {
      throw const ProviderNetworkException(
        'Permintaan ke Google Drive API habis waktu. '
        'Periksa koneksi internet Anda lalu coba lagi.',
        code: 'network_timeout',
      );
    } on SocketException {
      throw const ProviderNetworkException(
        'Tidak dapat terhubung ke Google Drive. '
        'Periksa koneksi internet Anda lalu coba lagi.',
        code: 'network_unreachable',
      );
    } on http.ClientException {
      throw const ProviderNetworkException(
        'Terjadi gangguan jaringan saat menghubungi Google Drive.',
        code: 'http_client_error',
      );
    }
  }

  Future<http.StreamedResponse> _sendStreamed(
    Future<http.StreamedResponse> Function() execute,
  ) async {
    try {
      return await execute();
    } on TimeoutException {
      throw const ProviderNetworkException(
        'Koneksi transfer ke Google Drive habis waktu.',
        code: 'transfer_timeout',
      );
    } on SocketException {
      throw const ProviderNetworkException(
        'Tidak dapat terhubung ke Google Drive. Periksa koneksi internet Anda.',
        code: 'network_unreachable',
      );
    } on http.ClientException {
      throw const ProviderNetworkException(
        'Terjadi gangguan jaringan selama transfer Google Drive.',
        code: 'http_client_error',
      );
    }
  }

  Never _throwDriveError(
    int statusCode,
    Map<String, Object?> payload, {
    required String operation,
  }) {
    final reason = _extractErrorReason(payload);

    if (statusCode == HttpStatus.unauthorized) {
      throw const OAuthAuthorizationRevokedException(
        'Sesi otorisasi Google Drive tidak berlaku atau telah dicabut. '
        'Silakan lakukan otorisasi ulang akun ini.',
        code: 'drive_unauthorized',
      );
    }

    if (statusCode == HttpStatus.forbidden) {
      if (reason == 'insufficientPermissions') {
        throw const OAuthAuthorizationRevokedException(
          'Izin OAuth akun ini belum mencukupi untuk mengelola file Google Drive. '
          'Klik "Otorisasi Ulang" pada akun ini untuk memberikan izin penuh Google Drive.',
          code: 'insufficient_oauth_scope',
        );
      }
      if (reason == 'accessNotConfigured') {
        throw const ProviderApiException(
          'Google Drive API belum aktif pada proyek Google Cloud. '
          'Aktifkan "Google Drive API" di Google Cloud Console.',
          code: 'drive_api_not_enabled',
        );
      }
      if (reason == 'exportSizeLimitExceeded') {
        throw const ProviderApiException(
          'Ukuran ekspor dokumen melebihi batas maksimum Google Drive API (10 MB). '
          'Unduh dokumen ini langsung melalui browser Google Drive.',
          code: 'export_size_limit_exceeded',
        );
      }
      if (reason == 'storageQuotaExceeded') {
        throw const ProviderApiException(
          'Penyimpanan Google Drive akun ini penuh sehingga file tidak dapat diunggah.',
          code: 'storage_quota_exceeded',
        );
      }
      throw DrivePermissionException(
        'Google Drive menolak izin untuk $operation pada item ini. '
        'Pastikan akun Anda memiliki hak akses yang sesuai.',
        code: reason ?? 'drive_forbidden',
      );
    }

    if (statusCode == HttpStatus.notFound) {
      throw ProviderApiException(
        'Item tidak ditemukan di Google Drive saat $operation. '
        'Segarkan daftar file untuk melihat kondisi terbaru.',
        code: 'drive_not_found',
      );
    }

    if (statusCode == HttpStatus.tooManyRequests) {
      throw const ProviderApiException(
        'Terlalu banyak permintaan ke Google Drive (rate limit). '
        'Tunggu beberapa saat lalu coba lagi.',
        code: 'rate_limit',
      );
    }

    throw ProviderApiException(
      'Gagal $operation melalui Google Drive API (HTTP $statusCode). '
      'Silakan coba lagi.',
      code: reason ?? 'drive_http_$statusCode',
    );
  }

  Map<String, String> _authHeaders(String accessToken) => <String, String>{
        HttpHeaders.authorizationHeader: 'Bearer $accessToken',
        HttpHeaders.acceptHeader: 'application/json',
      };

  Map<String, Object?> _decodeJsonMap(String body) {
    if (body.trim().isEmpty) {
      return const <String, Object?>{};
    }
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, Object?>
          ? decoded
          : const <String, Object?>{};
    } catch (_) {
      return const <String, Object?>{};
    }
  }

  String? _extractErrorReason(Map<String, Object?> payload) {
    final error = payload['error'];
    if (error is Map<String, Object?>) {
      final errors = error['errors'];
      if (errors is List && errors.isNotEmpty && errors.first is Map) {
        final first = errors.first as Map;
        if (first['reason'] is String) {
          return first['reason'] as String;
        }
      }
    }
    return null;
  }

  Future<void> _safeDeleteFile(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }
}
