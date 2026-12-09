import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../core/errors/app_exceptions.dart';
import '../../core/utils/security_token_generator.dart';

/// Result captured from a verified local loopback OAuth callback.
final class OAuthCallbackResult {
  const OAuthCallbackResult({
    required this.authorizationCode,
    required this.state,
  });

  final String authorizationCode;
  final String state;
}

/// Active loopback callback listener that can be awaited or cancelled by UI.
class LoopbackOAuthSession {
  LoopbackOAuthSession._({
    required this._server,
    required this.redirectUri,
    required this._expectedState,
    required Duration timeout,
  }) {
    _timeoutTimer = Timer(timeout, () {
      _completeError(
        const OAuthCancelledException(
          'Waktu autentikasi Google habis sebelum proses selesai di browser. '
          'Silakan coba hubungkan kembali.',
          code: 'oauth_timeout',
        ),
      );
    });
    _subscription = _server.listen(
      _handleRequest,
      onError: (Object _) {
        _completeError(
          const OAuthInvalidCallbackException(
            'Koneksi callback lokal terganggu saat menunggu respons Google.',
            code: 'loopback_stream_error',
          ),
        );
      },
      cancelOnError: true,
    );
  }

  /// Starts an ephemeral loopback HTTP listener on `127.0.0.1:0`.
  static Future<LoopbackOAuthSession> start({
    required String expectedState,
    String callbackPath = '/oauth2callback',
    Duration timeout = const Duration(minutes: 5),
  }) {
    return _startInternal(
      expectedState: expectedState,
      callbackPath: callbackPath,
      timeout: timeout,
    );
  }

  /// Starts an ephemeral loopback HTTP listener before the server-generated
  /// OAuth `state` is known; call [bindExpectedState] before launching browser.
  static Future<LoopbackOAuthSession> startPending({
    String callbackPath = '/oauth2callback',
    Duration timeout = const Duration(minutes: 5),
  }) {
    return _startInternal(
      expectedState: null,
      callbackPath: callbackPath,
      timeout: timeout,
    );
  }

  static Future<LoopbackOAuthSession> _startInternal({
    required String? expectedState,
    required String callbackPath,
    required Duration timeout,
  }) async {
    final normalizedPath =
        callbackPath.startsWith('/') ? callbackPath : '/$callbackPath';
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final redirectUri = Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: server.port,
        path: normalizedPath,
      );
      return LoopbackOAuthSession._(
        server: server,
        redirectUri: redirectUri,
        expectedState: expectedState,
        timeout: timeout,
      );
    } on SocketException {
      throw const ProviderNetworkException(
        'Gagal menyiapkan server callback lokal (127.0.0.1) untuk OAuth Google.',
        code: 'loopback_bind_failed',
      );
    }
  }

  final HttpServer _server;
  final Uri redirectUri;
  String? _expectedState;

  /// Binds the expected CSRF `state` returned by the backend before browser launch.
  void bindExpectedState(String expectedState) {
    _expectedState = expectedState;
  }
  final Completer<OAuthCallbackResult> _completer =
      Completer<OAuthCallbackResult>();
  late final StreamSubscription<HttpRequest> _subscription;
  late final Timer _timeoutTimer;
  bool _closed = false;

  /// Resolves when a valid callback arrives, or fails on denial/cancel/error.
  Future<OAuthCallbackResult> get result => _completer.future;

  bool get isClosed => _closed;

  /// Cancels waiting for the browser callback (e.g., user closed browser tab).
  Future<void> cancel({
    String message = 'Proses otorisasi Google dibatalkan.',
  }) async {
    _completeError(OAuthCancelledException(message, code: 'user_cancelled'));
    await close();
  }

  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _timeoutTimer.cancel();
    await _subscription.cancel();
    await _server.close(force: true);
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final path = request.uri.path;

    // Ignore browser auxiliary requests like /favicon.ico without terminating wait.
    if (request.method != 'GET' || path != redirectUri.path) {
      request.response.statusCode = HttpStatus.notFound;
      request.response.headers.contentType = ContentType.text;
      request.response.write('Not Found');
      await request.response.close();
      return;
    }

    final params = request.uri.queryParameters;
    final returnedState = params['state'];
    final error = params['error'];
    final code = params['code'];

    final expectedState = _expectedState;
    if (expectedState == null ||
        expectedState.isEmpty ||
        returnedState == null ||
        returnedState.isEmpty ||
        !SecurityTokenGenerator.constantTimeEquals(
          returnedState,
          expectedState,
        )) {
      await _writeHtmlResponse(
        request.response,
        statusCode: HttpStatus.badRequest,
        title: 'Verifikasi Keamanan Gagal',
        heading: 'Callback OAuth tidak valid',
        body:
            'Parameter keamanan (state) tidak cocok. Silakan tutup tab ini dan mulai ulang dari Multi Drive.',
        isSuccess: false,
      );
      _completeError(
        const OAuthInvalidCallbackException(
          'Callback OAuth ditolak karena parameter keamanan (state) tidak cocok. '
          'Silakan coba hubungkan ulang.',
          code: 'state_mismatch',
        ),
      );
      await close();
      return;
    }

    if (error != null && error.isNotEmpty) {
      final isDenied = error == 'access_denied';
      await _writeHtmlResponse(
        request.response,
        statusCode: HttpStatus.ok,
        title: isDenied ? 'Otorisasi Dibatalkan' : 'Otorisasi Gagal',
        heading: isDenied
            ? 'Akses Google Drive tidak diberikan'
            : 'Autentikasi Google gagal',
        body: isDenied
            ? 'Anda membatalkan atau menolak izin akses. Anda dapat menutup tab ini dan kembali ke Multi Drive.'
            : 'Terjadi kesalahan saat otorisasi Google. Silakan tutup tab ini dan periksa pesan di Multi Drive.',
        isSuccess: false,
      );
      if (isDenied) {
        _completeError(
          const OAuthCancelledException(
            'Izin akses Google Drive ditolak atau dibatalkan oleh pengguna.',
            code: 'access_denied',
          ),
        );
      } else {
        _completeError(
          ProviderApiException(
            'Google menolak permintaan otorisasi ($error). Silakan coba lagi.',
            code: 'oauth_$error',
          ),
        );
      }
      await close();
      return;
    }

    if (code == null || code.isEmpty) {
      await _writeHtmlResponse(
        request.response,
        statusCode: HttpStatus.badRequest,
        title: 'Callback Tidak Lengkap',
        heading: 'Kode otorisasi tidak ditemukan',
        body:
            'Respons dari Google tidak menyertakan kode otorisasi. Silakan tutup tab ini dan coba lagi dari Multi Drive.',
        isSuccess: false,
      );
      _completeError(
        const OAuthInvalidCallbackException(
          'Callback OAuth tidak menyertakan kode otorisasi yang valid.',
          code: 'missing_auth_code',
        ),
      );
      await close();
      return;
    }

    await _writeHtmlResponse(
      request.response,
      statusCode: HttpStatus.ok,
      title: 'Autentikasi Selesai — Multi Drive',
      heading: 'Autentikasi Google diterima',
      body:
          'Anda dapat menutup tab browser ini dan kembali ke aplikasi Multi Drive untuk menyelesaikan koneksi akun.',
      isSuccess: true,
    );
    _completeSuccess(
      OAuthCallbackResult(
        authorizationCode: code,
        state: returnedState,
      ),
    );
    await close();
  }

  void _completeSuccess(OAuthCallbackResult value) {
    if (!_completer.isCompleted) {
      _completer.complete(value);
    }
  }

  void _completeError(Object error) {
    if (!_completer.isCompleted) {
      _completer.completeError(error);
    }
  }

  Future<void> _writeHtmlResponse(
    HttpResponse response, {
    required int statusCode,
    required String title,
    required String heading,
    required String body,
    required bool isSuccess,
  }) async {
    final accent = isSuccess ? '#1B5E20' : '#B71C1C';
    final badgeBg = isSuccess ? '#E8F5E9' : '#FFEBEE';
    final badgeLabel = isSuccess ? 'Selesai' : 'Perhatian';
    final escapedTitle = const HtmlEscape().convert(title);
    final escapedHeading = const HtmlEscape().convert(heading);
    final escapedBody = const HtmlEscape().convert(body);

    response.statusCode = statusCode;
    response.headers.contentType = ContentType.html;
    response.headers.set('Cache-Control', 'no-store');
    response.write('''<!DOCTYPE html>
<html lang="id">
<head>
  <meta charset="utf-8">
  <title>$escapedTitle</title>
  <style>
    body {
      margin: 0;
      min-height: 100vh;
      display: flex;
      align-items: center;
      justify-content: center;
      background: #F4F6F9;
      font-family: "Segoe UI", system-ui, sans-serif;
      color: #1F2937;
    }
    .card {
      max-width: 460px;
      background: #FFFFFF;
      border-radius: 12px;
      padding: 28px 32px;
      box-shadow: 0 8px 24px rgba(15, 23, 42, 0.08);
      border: 1px solid #E5E7EB;
    }
    .badge {
      display: inline-block;
      padding: 4px 10px;
      border-radius: 999px;
      background: $badgeBg;
      color: $accent;
      font-size: 12px;
      font-weight: 600;
      margin-bottom: 12px;
    }
    h1 {
      font-size: 20px;
      margin: 0 0 10px 0;
      color: #111827;
    }
    p {
      font-size: 14px;
      line-height: 1.6;
      margin: 0;
      color: #4B5563;
    }
  </style>
</head>
<body>
  <main class="card">
    <div class="badge">$badgeLabel</div>
    <h1>$escapedHeading</h1>
    <p>$escapedBody</p>
  </main>
</body>
</html>''');
    await response.close();
  }
}
