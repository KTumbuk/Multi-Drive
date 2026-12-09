import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../../core/errors/app_exceptions.dart';
import '../domain/sharing_api_client.dart';
import '../domain/sharing_models.dart';

/// HTTP client communicating with the Multi Drive backend Sharing & Collaboration APIs.
class HttpSharingApiClient implements SharingApiClient {
  HttpSharingApiClient({
    required this.baseUri,
    http.Client? httpClient,
    Duration requestTimeout = const Duration(seconds: 25),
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

  Map<String, String> _headers(String accessToken) => <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
        'Accept': 'application/json',
        'Authorization': 'Bearer $accessToken',
        'ngrok-skip-browser-warning': 'true',
      };

  @override
  Future<ItemShareStatus> getItemShareStatus({
    required String accessToken,
    required String itemId,
  }) async {
    final response = await _send(
      () => _httpClient.get(
        _endpoint('/api/v1/items/$itemId/share'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return ItemShareStatus.fromJson(_decodeMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<ItemShareStatus> updateItemSharingStatus({
    required String accessToken,
    required String itemId,
    required bool isPrivate,
  }) async {
    final response = await _send(
      () => _httpClient.patch(
        _endpoint('/api/v1/items/$itemId/sharing-status'),
        headers: _headers(accessToken),
        body: jsonEncode(<String, dynamic>{'is_private': isPrivate}),
      ),
    );
    if (response.statusCode == 200) {
      return ItemShareStatus.fromJson(_decodeMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<ItemShareSummary> createShare({
    required String accessToken,
    required String itemId,
    String? recipientEmail,
    List<SharePermission> permissions = const <SharePermission>[
      SharePermission.view,
    ],
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/shares'),
        headers: _headers(accessToken),
        body: jsonEncode(<String, dynamic>{
          'item_id': itemId,
          if (recipientEmail != null && recipientEmail.trim().isNotEmpty)
            'recipient_email': recipientEmail.trim().toLowerCase(),
          'permissions': permissions.map((p) => p.wireValue).toList(),
        }),
      ),
    );
    if (response.statusCode == 201 || response.statusCode == 200) {
      return ItemShareSummary.fromJson(_decodeMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<String> revokeShare({
    required String accessToken,
    required String shareId,
  }) async {
    final response = await _send(
      () => _httpClient.delete(
        _endpoint('/api/v1/shares/$shareId'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return _decodeMap(response)['message']?.toString() ??
          'Akses berbagi berhasil dicabut.';
    }
    throw _mapHttpError(response);
  }

  @override
  Future<ShareMemberInfo> inviteMember({
    required String accessToken,
    required String shareId,
    required String email,
    List<SharePermission> permissions = const <SharePermission>[
      SharePermission.view,
    ],
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/shares/$shareId/members'),
        headers: _headers(accessToken),
        body: jsonEncode(<String, dynamic>{
          'email': email.trim().toLowerCase(),
          'permissions': permissions.map((p) => p.wireValue).toList(),
        }),
      ),
    );
    if (response.statusCode == 201 || response.statusCode == 200) {
      return ShareMemberInfo.fromJson(_decodeMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<ShareMemberInfo> updateMemberPermissions({
    required String accessToken,
    required String shareId,
    required String memberId,
    required List<SharePermission> permissions,
  }) async {
    final response = await _send(
      () => _httpClient.patch(
        _endpoint('/api/v1/shares/$shareId/members/$memberId'),
        headers: _headers(accessToken),
        body: jsonEncode(<String, dynamic>{
          'permissions': permissions.map((p) => p.wireValue).toList(),
        }),
      ),
    );
    if (response.statusCode == 200) {
      return ShareMemberInfo.fromJson(_decodeMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<String> removeMember({
    required String accessToken,
    required String shareId,
    required String memberId,
  }) async {
    final response = await _send(
      () => _httpClient.delete(
        _endpoint('/api/v1/shares/$shareId/members/$memberId'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return _decodeMap(response)['message']?.toString() ??
          'Akses kolaborator berhasil dihapus.';
    }
    throw _mapHttpError(response);
  }

  @override
  Future<List<ReceivedInvitation>> listInvitations({
    required String accessToken,
    InvitationStatus? status,
  }) async {
    final response = await _send(
      () => _httpClient.get(
        _endpoint(
          '/api/v1/invitations',
          status != null ? <String, String>{'status': status.wireValue} : null,
        ),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return _decodeList(response)
          .map(ReceivedInvitation.fromJson)
          .toList(growable: false);
    }
    throw _mapHttpError(response);
  }

  @override
  Future<ReceivedInvitation> acceptInvitation({
    required String accessToken,
    required String memberId,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/invitations/$memberId/accept'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return ReceivedInvitation.fromJson(_decodeMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<ReceivedInvitation> rejectInvitation({
    required String accessToken,
    required String memberId,
  }) async {
    final response = await _send(
      () => _httpClient.post(
        _endpoint('/api/v1/invitations/$memberId/reject'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return ReceivedInvitation.fromJson(_decodeMap(response));
    }
    throw _mapHttpError(response);
  }

  @override
  Future<List<SharedWithMeItem>> listSharedWithMe({
    required String accessToken,
  }) async {
    final response = await _send(
      () => _httpClient.get(
        _endpoint('/api/v1/shared-with-me'),
        headers: _headers(accessToken),
      ),
    );
    if (response.statusCode == 200) {
      return _decodeList(response)
          .map(SharedWithMeItem.fromJson)
          .toList(growable: false);
    }
    throw _mapHttpError(response);
  }

  Future<http.Response> _send(Future<http.Response> Function() requestFn) async {
    try {
      return await requestFn().timeout(_timeout);
    } on TimeoutException {
      throw const BackendUnavailableException(
        'Server Multi Drive tidak merespons tepat waktu. Periksa koneksi Anda lalu coba lagi.',
        code: 'sharing_timeout',
      );
    } on SocketException {
      throw const BackendUnavailableException(
        'Tidak dapat terhubung ke server Multi Drive. Periksa koneksi internet Anda.',
        code: 'sharing_unreachable',
      );
    } on HttpException {
      throw const BackendUnavailableException(
        'Terjadi gangguan komunikasi HTTP dengan server Multi Drive.',
        code: 'sharing_http_error',
      );
    }
  }

  Map<String, dynamic> _decodeMap(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
    } catch (_) {}
    throw const BackendUnavailableException(
      'Respons server Multi Drive tidak sesuai format.',
      code: 'invalid_sharing_response',
    );
  }

  List<Map<String, dynamic>> _decodeList(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is List) {
        return decoded.whereType<Map<String, dynamic>>().toList(growable: false);
      }
    } catch (_) {}
    throw const BackendUnavailableException(
      'Respons daftar berbagi server tidak sesuai format.',
      code: 'invalid_sharing_list_response',
    );
  }

  MultiDriveException _mapHttpError(http.Response response) {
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
        detail ?? 'Anda tidak memiliki akses atau item tidak ditemukan.',
        code: response.statusCode == 404 ? 'sharing_not_found' : 'sharing_forbidden',
      );
    }
    if (response.statusCode == 400 ||
        response.statusCode == 409 ||
        response.statusCode == 422) {
      return InvalidOperationException(
        detail ?? 'Permintaan berbagi tidak valid.',
        code: 'sharing_validation_error',
      );
    }
    return BackendUnavailableException(
      detail ?? 'Server Multi Drive mengalami kendala sementara.',
      code: 'sharing_server_error',
    );
  }
}
