import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../../../core/errors/app_exceptions.dart';
import '../../../../core/utils/security_token_generator.dart';
import '../../../../platform/oauth_callback/browser_launcher.dart';
import '../../../../platform/oauth_callback/loopback_oauth_server.dart';
import '../../domain/drive_account.dart';
import '../../domain/drive_provider_client.dart';
import '../../domain/oauth_credentials.dart';
import 'google_oauth_config.dart';

/// Factory signature for starting loopback callback listeners (injectable for tests).
typedef LoopbackSessionStarter = Future<LoopbackOAuthSession> Function({
  required String expectedState,
  String callbackPath,
  Duration timeout,
});

final class _LoopbackCancelHandle implements AuthCancellationHandle {
  const _LoopbackCancelHandle(this._session);

  final LoopbackOAuthSession _session;

  @override
  Future<void> cancel() => _session.cancel();
}

/// Real Google OAuth 2.0 (RFC 8252 loopback + PKCE S256) and Google Drive API client.
class GoogleDriveProviderClient implements DriveProviderClient {
  GoogleDriveProviderClient({
    required this._configResult,
    required this._browserLauncher,
    http.Client? httpClient,
    LoopbackSessionStarter? loopbackStarter,
    DateTime Function()? clock,
    this._requestTimeout = const Duration(seconds: 20),
    this._authCallbackTimeout = const Duration(minutes: 5),
  })  : _httpClient = httpClient ?? http.Client(),
        _ownsHttpClient = httpClient == null,
        _loopbackStarter = loopbackStarter ?? LoopbackOAuthSession.start,
        _clock = clock ?? (() => DateTime.now().toUtc());

  /// Full Google Drive scope required for browsing, downloading/exporting,
  /// uploading, renaming, moving, and trashing existing user files.
  ///
  /// Narrower scopes are insufficient for this milestone:
  /// - `drive.metadata.readonly` cannot download content or modify files.
  /// - `drive.file` only accesses files created or explicitly opened by this app,
  ///   so existing Drive files cannot be downloaded, renamed, moved, or trashed.
  static const String fullDriveScope = 'https://www.googleapis.com/auth/drive';

  static const List<String> requiredScopes = <String>[
    'openid',
    'email',
    'profile',
    fullDriveScope,
  ];

  final GoogleOAuthConfigLoadResult _configResult;
  final BrowserLauncher _browserLauncher;
  final http.Client _httpClient;
  final bool _ownsHttpClient;
  final LoopbackSessionStarter _loopbackStarter;
  final DateTime Function() _clock;
  final Duration _requestTimeout;
  final Duration _authCallbackTimeout;

  @override
  DriveProvider get provider => DriveProvider.googleDrive;

  @override
  bool get isConfigured => _configResult.isConfigured;

  @override
  String? get configurationIssueMessage => _configResult.issueMessage;

  @override
  bool hasRequiredScopes(List<String> grantedScopes) {
    return grantedScopes.contains(fullDriveScope);
  }

  void dispose() {
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }

  /// Builds the official Google OAuth 2.0 authorization URL.
  Uri buildAuthorizationUri({
    required GoogleOAuthConfig config,
    required Uri redirectUri,
    required String state,
    required String codeChallenge,
    String? loginHint,
  }) {
    final queryParameters = <String, String>{
      'client_id': config.clientId,
      'redirect_uri': redirectUri.toString(),
      'response_type': 'code',
      'scope': requiredScopes.join(' '),
      'state': state,
      'code_challenge': codeChallenge,
      'code_challenge_method': 'S256',
      'access_type': 'offline',
      // Force account picker for multi-account linking and consent for refresh token.
      'prompt': 'select_account consent',
      if (loginHint != null && loginHint.trim().isNotEmpty)
        'login_hint': loginHint.trim(),
    };
    return config.authorizationEndpoint.replace(
      queryParameters: queryParameters,
    );
  }

  @override
  Future<ProviderAuthorizationResult> authorize({
    String? loginHint,
    void Function(AuthCancellationHandle handle)? onCancelHandleReady,
  }) async {
    final config = _requireConfig();
    final state = SecurityTokenGenerator.generateUrlSafeToken(byteLength: 32);
    final codeVerifier =
        SecurityTokenGenerator.generateUrlSafeToken(byteLength: 32);
    final codeChallenge =
        SecurityTokenGenerator.derivePkceS256Challenge(codeVerifier);

    final session = await _loopbackStarter(
      expectedState: state,
      callbackPath: '/oauth2callback',
      timeout: _authCallbackTimeout,
    );

    try {
      onCancelHandleReady?.call(_LoopbackCancelHandle(session));

      final authUri = buildAuthorizationUri(
        config: config,
        redirectUri: session.redirectUri,
        state: state,
        codeChallenge: codeChallenge,
        loginHint: loginHint,
      );

      await _browserLauncher.launchExternalUrl(authUri);
      final callback = await session.result;

      final credentials = await _exchangeAuthorizationCode(
        config: config,
        authorizationCode: callback.authorizationCode,
        redirectUri: session.redirectUri,
        codeVerifier: codeVerifier,
      );

      if (!hasRequiredScopes(credentials.scopes)) {
        throw const OAuthAuthorizationRevokedException(
          'Izin akses penuh Google Drive tidak diberikan saat otorisasi. '
          'Centang akses Google Drive pada halaman persetujuan Google agar '
          'Multi Drive dapat mengelola file Anda.',
          code: 'insufficient_oauth_scope',
        );
      }

      final identity = await verifyAccessToken(credentials.accessToken);
      return ProviderAuthorizationResult(
        identity: identity,
        credentials: credentials,
      );
    } finally {
      await session.close();
    }
  }

  @override
  Future<OAuthCredentials> refreshCredentials({
    required String refreshToken,
    List<String> previousScopes = const <String>[],
  }) async {
    final config = _requireConfig();
    if (refreshToken.trim().isEmpty) {
      throw const OAuthAuthorizationRevokedException(
        'Refresh token tidak tersedia. Silakan lakukan otorisasi ulang akun ini.',
        code: 'missing_refresh_token',
      );
    }

    final response = await _postForm(
      config.tokenEndpoint,
      <String, String>{
        'grant_type': 'refresh_token',
        'refresh_token': refreshToken,
        'client_id': config.clientId,
        'client_secret': config.clientSecret,
      },
    );

    final payload = _decodeJsonMap(response.body);
    if (response.statusCode != HttpStatus.ok) {
      _throwTokenEndpointError(response.statusCode, payload);
    }

    return _parseTokenPayload(
      payload,
      fallbackRefreshToken: refreshToken,
      fallbackScopes: previousScopes,
    );
  }

  @override
  Future<ProviderAccountIdentity> verifyAccessToken(String accessToken) async {
    final config = _requireConfig();
    final headers = <String, String>{
      HttpHeaders.authorizationHeader: 'Bearer $accessToken',
      HttpHeaders.acceptHeader: 'application/json',
    };

    // 1. Fetch canonical Google identity (sub, email, name).
    final userInfoResponse = await _get(config.userInfoEndpoint, headers);
    final userInfoPayload = _decodeJsonMap(userInfoResponse.body);
    if (userInfoResponse.statusCode == HttpStatus.unauthorized) {
      throw const OAuthAuthorizationRevokedException(
        'Token akses Google tidak lagi berlaku atau telah dicabut. '
        'Silakan lakukan otorisasi ulang.',
        code: 'userinfo_unauthorized',
      );
    }
    if (userInfoResponse.statusCode != HttpStatus.ok) {
      throw ProviderApiException(
        'Gagal mengambil identitas akun Google (HTTP ${userInfoResponse.statusCode}). '
        'Silakan coba lagi.',
        code: 'userinfo_http_${userInfoResponse.statusCode}',
      );
    }

    // 2. Verify Google Drive API is enabled & authorized on this account.
    final driveAboutUri = config.driveAboutEndpoint.replace(
      queryParameters: const <String, String>{
        'fields': 'user(displayName,emailAddress,permissionId)',
      },
    );
    final driveAboutResponse = await _get(driveAboutUri, headers);
    final driveAboutPayload = _decodeJsonMap(driveAboutResponse.body);
    if (driveAboutResponse.statusCode == HttpStatus.unauthorized) {
      throw const OAuthAuthorizationRevokedException(
        'Izin Google Drive tidak lagi berlaku atau telah dicabut. '
        'Silakan lakukan otorisasi ulang.',
        code: 'drive_unauthorized',
      );
    }
    if (driveAboutResponse.statusCode == HttpStatus.forbidden) {
      final reason = _extractGoogleApiErrorReason(driveAboutPayload);
      if (reason == 'accessNotConfigured') {
        throw const ProviderApiException(
          'Google Drive API belum diaktifkan pada proyek Google Cloud yang digunakan. '
          'Aktifkan "Google Drive API" di Google Cloud Console lalu coba lagi.',
          code: 'drive_api_not_enabled',
        );
      }
      throw const OAuthAuthorizationRevokedException(
        'Izin akses ke Google Drive ditolak atau tidak mencukupi. '
        'Silakan lakukan otorisasi ulang dan setujui izin Google Drive.',
        code: 'drive_forbidden',
      );
    }
    if (driveAboutResponse.statusCode != HttpStatus.ok) {
      throw ProviderApiException(
        'Verifikasi Google Drive API gagal (HTTP ${driveAboutResponse.statusCode}). '
        'Silakan coba beberapa saat lagi.',
        code: 'drive_about_http_${driveAboutResponse.statusCode}',
      );
    }

    final driveUser = driveAboutPayload['user'] is Map<String, Object?>
        ? driveAboutPayload['user']! as Map<String, Object?>
        : const <String, Object?>{};

    final providerAccountId = _firstNonEmpty(<Object?>[
      userInfoPayload['sub'],
      driveUser['permissionId'],
    ]);
    final email = _firstNonEmpty(<Object?>[
      userInfoPayload['email'],
      driveUser['emailAddress'],
    ]);
    final displayName = _firstNonEmpty(<Object?>[
      userInfoPayload['name'],
      driveUser['displayName'],
    ]);

    if (providerAccountId == null || email == null) {
      throw const ProviderApiException(
        'Google tidak mengembalikan identitas akun (ID dan email) yang lengkap.',
        code: 'incomplete_google_identity',
      );
    }

    return ProviderAccountIdentity(
      providerAccountId: providerAccountId,
      email: email,
      displayName: displayName,
    );
  }

  @override
  Future<void> revokeTokenBestEffort(String token) async {
    final config = _configResult.config;
    if (config == null || token.trim().isEmpty) {
      return;
    }
    try {
      await _httpClient
          .post(
            config.revocationEndpoint,
            headers: const <String, String>{
              HttpHeaders.contentTypeHeader: 'application/x-www-form-urlencoded',
            },
            body: <String, String>{'token': token},
          )
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // Best-effort revocation must never block local disconnect or leak tokens.
    }
  }

  GoogleOAuthConfig _requireConfig() {
    final config = _configResult.config;
    if (config == null) {
      throw OAuthConfigurationException(
        _configResult.issueMessage ??
            'Konfigurasi Google OAuth belum tersedia.',
        code: 'oauth_not_configured',
      );
    }
    return config;
  }

  Future<OAuthCredentials> _exchangeAuthorizationCode({
    required GoogleOAuthConfig config,
    required String authorizationCode,
    required Uri redirectUri,
    required String codeVerifier,
  }) async {
    final response = await _postForm(
      config.tokenEndpoint,
      <String, String>{
        'grant_type': 'authorization_code',
        'code': authorizationCode,
        'client_id': config.clientId,
        'client_secret': config.clientSecret,
        'redirect_uri': redirectUri.toString(),
        'code_verifier': codeVerifier,
      },
    );

    final payload = _decodeJsonMap(response.body);
    if (response.statusCode != HttpStatus.ok) {
      _throwTokenEndpointError(response.statusCode, payload);
    }

    return _parseTokenPayload(
      payload,
      fallbackScopes: requiredScopes,
    );
  }

  OAuthCredentials _parseTokenPayload(
    Map<String, Object?> payload, {
    String? fallbackRefreshToken,
    List<String> fallbackScopes = const <String>[],
  }) {
    final accessToken = payload['access_token'];
    if (accessToken is! String || accessToken.isEmpty) {
      throw const ProviderApiException(
        'Respons token dari Google tidak menyertakan access token yang valid.',
        code: 'missing_access_token',
      );
    }

    final refreshTokenRaw = payload['refresh_token'];
    final refreshToken =
        refreshTokenRaw is String && refreshTokenRaw.isNotEmpty
            ? refreshTokenRaw
            : fallbackRefreshToken;

    final expiresInRaw = payload['expires_in'];
    final expiresInSeconds = expiresInRaw is int
        ? expiresInRaw
        : (expiresInRaw is num ? expiresInRaw.toInt() : 3600);
    final expiresAt = _clock().add(Duration(seconds: expiresInSeconds));

    final tokenTypeRaw = payload['token_type'];
    final tokenType = tokenTypeRaw is String && tokenTypeRaw.isNotEmpty
        ? tokenTypeRaw
        : 'Bearer';

    final scopeRaw = payload['scope'];
    final scopes = scopeRaw is String && scopeRaw.trim().isNotEmpty
        ? scopeRaw.trim().split(RegExp(r'\s+'))
        : fallbackScopes;

    return OAuthCredentials(
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAt: expiresAt,
      tokenType: tokenType,
      scopes: scopes,
    );
  }

  Never _throwTokenEndpointError(
    int statusCode,
    Map<String, Object?> payload,
  ) {
    final errorCode = payload['error'] is String ? payload['error']! as String : '';

    if (errorCode == 'invalid_grant' ||
        errorCode == 'unauthorized_client' ||
        statusCode == HttpStatus.unauthorized) {
      throw const OAuthAuthorizationRevokedException(
        'Otorisasi Google telah kedaluwarsa atau dicabut. '
        'Silakan lakukan otorisasi ulang untuk akun ini.',
        code: 'invalid_grant',
      );
    }
    if (errorCode == 'invalid_client') {
      throw const OAuthConfigurationException(
        'Konfigurasi Google OAuth client_id atau client_secret ditolak oleh Google. '
        'Periksa kembali kredensial Desktop app di Google Cloud Console.',
        code: 'invalid_client',
      );
    }
    throw ProviderApiException(
      'Pertukaran token Google gagal (HTTP $statusCode${errorCode.isNotEmpty ? ', $errorCode' : ''}). '
      'Silakan coba lagi.',
      code: errorCode.isNotEmpty ? errorCode : 'token_http_$statusCode',
    );
  }

  Future<http.Response> _postForm(Uri url, Map<String, String> body) async {
    try {
      return await _httpClient
          .post(
            url,
            headers: const <String, String>{
              HttpHeaders.contentTypeHeader: 'application/x-www-form-urlencoded',
              HttpHeaders.acceptHeader: 'application/json',
            },
            body: body,
          )
          .timeout(_requestTimeout);
    } on TimeoutException {
      throw const ProviderNetworkException(
        'Koneksi ke server autentikasi Google habis waktu. '
        'Periksa koneksi internet Anda lalu coba lagi.',
        code: 'network_timeout',
      );
    } on SocketException {
      throw const ProviderNetworkException(
        'Tidak dapat terhubung ke Google. '
        'Periksa koneksi internet Anda lalu coba lagi.',
        code: 'network_unreachable',
      );
    } on http.ClientException {
      throw const ProviderNetworkException(
        'Terjadi gangguan jaringan saat menghubungi layanan Google. '
        'Silakan coba lagi.',
        code: 'http_client_error',
      );
    }
  }

  Future<http.Response> _get(Uri url, Map<String, String> headers) async {
    try {
      return await _httpClient
          .get(url, headers: headers)
          .timeout(_requestTimeout);
    } on TimeoutException {
      throw const ProviderNetworkException(
        'Permintaan ke Google API habis waktu. '
        'Periksa koneksi internet Anda lalu coba lagi.',
        code: 'network_timeout',
      );
    } on SocketException {
      throw const ProviderNetworkException(
        'Tidak dapat menghubungi Google API. '
        'Periksa koneksi internet Anda lalu coba lagi.',
        code: 'network_unreachable',
      );
    } on http.ClientException {
      throw const ProviderNetworkException(
        'Terjadi gangguan jaringan saat memverifikasi akun Google. '
        'Silakan coba lagi.',
        code: 'http_client_error',
      );
    }
  }

  Map<String, Object?> _decodeJsonMap(String body) {
    if (body.trim().isEmpty) {
      return const <String, Object?>{};
    }
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, Object?>) {
        return decoded;
      }
      return const <String, Object?>{};
    } catch (_) {
      return const <String, Object?>{};
    }
  }

  String? _extractGoogleApiErrorReason(Map<String, Object?> payload) {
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

  String? _firstNonEmpty(List<Object?> candidates) {
    for (final value in candidates) {
      if (value is String && value.trim().isNotEmpty) {
        return value.trim();
      }
    }
    return null;
  }
}
