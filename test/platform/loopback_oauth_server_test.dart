import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:multidrive/core/errors/app_exceptions.dart';
import 'package:multidrive/platform/oauth_callback/loopback_oauth_server.dart';

void main() {
  group('LoopbackOAuthSession', () {
    test('ignores /favicon.ico and accepts valid callback with matching state', () async {
      final session = await LoopbackOAuthSession.start(
        expectedState: 'expected-state-token-123456',
      );
      addTearDown(session.close);

      expect(session.redirectUri.host, equals('127.0.0.1'));
      expect(session.redirectUri.port, greaterThan(0));
      expect(session.redirectUri.path, equals('/oauth2callback'));

      final faviconUri = session.redirectUri.replace(path: '/favicon.ico');
      final faviconResp = await http.get(faviconUri);
      expect(faviconResp.statusCode, equals(HttpStatus.notFound));

      final callbackUri = session.redirectUri.replace(
        queryParameters: const <String, String>{
          'code': 'real-auth-code-xyz',
          'state': 'expected-state-token-123456',
        },
      );
      final resp = await http.get(callbackUri);
      expect(resp.statusCode, equals(HttpStatus.ok));
      expect(resp.body, contains('Autentikasi Google diterima'));

      final result = await session.result;
      expect(result.authorizationCode, equals('real-auth-code-xyz'));
      expect(result.state, equals('expected-state-token-123456'));
    });

    test('rejects callback when state parameter mismatches (CSRF defense)', () async {
      final session = await LoopbackOAuthSession.start(
        expectedState: 'expected-state-token-123456',
      );
      addTearDown(session.close);

      final future = expectLater(
        session.result,
        throwsA(isA<OAuthInvalidCallbackException>()),
      );

      final badUri = session.redirectUri.replace(
        queryParameters: const <String, String>{
          'code': 'auth-code',
          'state': 'tampered-state',
        },
      );
      final resp = await http.get(badUri);
      expect(resp.statusCode, equals(HttpStatus.badRequest));

      await future;
    });

    test('maps error=access_denied callback to OAuthCancelledException', () async {
      final session = await LoopbackOAuthSession.start(
        expectedState: 'state-ok',
      );
      addTearDown(session.close);

      final future = expectLater(
        session.result,
        throwsA(isA<OAuthCancelledException>()),
      );

      final deniedUri = session.redirectUri.replace(
        queryParameters: const <String, String>{
          'error': 'access_denied',
          'state': 'state-ok',
        },
      );
      final resp = await http.get(deniedUri);
      expect(resp.statusCode, equals(HttpStatus.ok));

      await future;
    });

    test('rejects callback missing authorization code', () async {
      final session = await LoopbackOAuthSession.start(
        expectedState: 'state-ok',
      );
      addTearDown(session.close);

      final future = expectLater(
        session.result,
        throwsA(isA<OAuthInvalidCallbackException>()),
      );

      final missingCodeUri = session.redirectUri.replace(
        queryParameters: const <String, String>{'state': 'state-ok'},
      );
      final resp = await http.get(missingCodeUri);
      expect(resp.statusCode, equals(HttpStatus.badRequest));

      await future;
    });

    test('cancel() fails result with OAuthCancelledException and closes server', () async {
      final session = await LoopbackOAuthSession.start(
        expectedState: 'state-cancel',
      );
      addTearDown(session.close);

      final future = expectLater(
        session.result,
        throwsA(isA<OAuthCancelledException>()),
      );
      await session.cancel();
      expect(session.isClosed, isTrue);

      await future;
    });
  });
}
