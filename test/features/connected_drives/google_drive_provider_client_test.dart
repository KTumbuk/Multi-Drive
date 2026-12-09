import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:multidrive/core/errors/app_exceptions.dart';
import 'package:multidrive/core/utils/security_token_generator.dart';
import 'package:multidrive/features/connected_drives/data/google/google_drive_provider_client.dart';
import 'package:multidrive/features/connected_drives/data/google/google_oauth_config.dart';
import 'package:multidrive/features/connected_drives/domain/oauth_credentials.dart';
import 'package:multidrive/platform/oauth_callback/browser_launcher.dart';

class _SimulatedBrowserLauncher implements BrowserLauncher {
  _SimulatedBrowserLauncher(this.onLaunch);

  final Future<void> Function(Uri authUrl) onLaunch;
  Uri? lastLaunchedUrl;

  @override
  Future<void> launchExternalUrl(Uri url) async {
    lastLaunchedUrl = url;
    await onLaunch(url);
  }
}

void main() {
  final testConfig = GoogleOAuthConfigLoadResult.loaded(
    GoogleOAuthConfig(
      clientId: 'desktop-client-id.apps.googleusercontent.com',
      clientSecret: 'desktop-client-secret',
      sourceDescription: 'test',
    ),
  );

  group('GoogleDriveProviderClient', () {
    test(
      'executes PKCE S256 + state + loopback OAuth and retrieves verified identity',
      () async {
        String? capturedChallenge;
        String? capturedVerifier;
        late Uri launchedAuthUri;

        final browserLauncher = _SimulatedBrowserLauncher((authUrl) async {
          launchedAuthUri = authUrl;
          capturedChallenge = authUrl.queryParameters['code_challenge'];
          final redirectUri = Uri.parse(authUrl.queryParameters['redirect_uri']!);
          final state = authUrl.queryParameters['state']!;

          // Simulate Google redirecting the system browser back to loopback server.
          final callback = redirectUri.replace(
            queryParameters: <String, String>{
              'code': 'google-auth-code-001',
              'state': state,
            },
          );
          final resp = await http.get(callback);
          expect(resp.statusCode, equals(HttpStatus.ok));
        });

        final mockHttp = MockClient((request) async {
          if (request.url == GoogleOAuthConfig.defaultTokenEndpoint) {
            final form = Uri.splitQueryString(request.body);
            expect(form['grant_type'], equals('authorization_code'));
            expect(form['code'], equals('google-auth-code-001'));
            expect(
              form['client_id'],
              equals('desktop-client-id.apps.googleusercontent.com'),
            );
            expect(form['client_secret'], equals('desktop-client-secret'));
            capturedVerifier = form['code_verifier'];
            return http.Response(
              jsonEncode(<String, Object?>{
                'access_token': 'ya29.test-access-token',
                'refresh_token': '1//0g-test-refresh-token',
                'expires_in': 3600,
                'token_type': 'Bearer',
                'scope': GoogleDriveProviderClient.requiredScopes.join(' '),
              }),
              HttpStatus.ok,
            );
          }
          if (request.url == GoogleOAuthConfig.defaultUserInfoEndpoint) {
            expect(
              request.headers[HttpHeaders.authorizationHeader],
              equals('Bearer ya29.test-access-token'),
            );
            return http.Response(
              jsonEncode(<String, Object?>{
                'sub': '109876543210987654321',
                'email': 'johannes.personal@gmail.com',
                'name': 'Johannes Personal',
              }),
              HttpStatus.ok,
            );
          }
          if (request.url.path == '/drive/v3/about') {
            expect(
              request.headers[HttpHeaders.authorizationHeader],
              equals('Bearer ya29.test-access-token'),
            );
            return http.Response(
              jsonEncode(<String, Object?>{
                'user': <String, Object?>{
                  'displayName': 'Johannes Personal',
                  'emailAddress': 'johannes.personal@gmail.com',
                  'permissionId': 'perm-001',
                },
              }),
              HttpStatus.ok,
            );
          }
          return http.Response('unexpected', HttpStatus.notFound);
        });

        final fixedNow = DateTime.utc(2026, 11, 23, 12, 0, 0);
        final client = GoogleDriveProviderClient(
          configResult: testConfig,
          browserLauncher: browserLauncher,
          httpClient: mockHttp,
          clock: () => fixedNow,
        );

        final result = await client.authorize();

        // Check OAuth authorization URL security and multi-account params.
        expect(launchedAuthUri.queryParameters['response_type'], equals('code'));
        expect(
          launchedAuthUri.queryParameters['code_challenge_method'],
          equals('S256'),
        );
        expect(launchedAuthUri.queryParameters['access_type'], equals('offline'));
        expect(
          launchedAuthUri.queryParameters['prompt'],
          equals('select_account consent'),
        );
        expect(
          launchedAuthUri.queryParameters['scope'],
          equals(GoogleDriveProviderClient.requiredScopes.join(' ')),
        );

        // Verify PKCE S256 verifier matches challenge sent to Google.
        expect(capturedVerifier, isNotNull);
        expect(
          SecurityTokenGenerator.derivePkceS256Challenge(capturedVerifier!),
          equals(capturedChallenge),
        );

        expect(result.identity.providerAccountId, equals('109876543210987654321'));
        expect(result.identity.email, equals('johannes.personal@gmail.com'));
        expect(result.identity.displayName, equals('Johannes Personal'));
        expect(result.credentials.accessToken, equals('ya29.test-access-token'));
        expect(
          result.credentials.refreshToken,
          equals('1//0g-test-refresh-token'),
        );
        expect(
          result.credentials.expiresAt,
          equals(fixedNow.add(const Duration(hours: 1))),
        );
        expect(
          result.credentials.toString(),
          isNot(contains('ya29.test-access-token')),
        );
        expect(
          result.credentials.toString(),
          isNot(contains('1//0g-test-refresh-token')),
        );
      },
    );

    test('maps revoked refresh token (invalid_grant) to OAuthAuthorizationRevokedException', () async {
      final mockHttp = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, Object?>{
            'error': 'invalid_grant',
            'error_description': 'Token has been expired or revoked.',
          }),
          HttpStatus.badRequest,
        );
      });

      final client = GoogleDriveProviderClient(
        configResult: testConfig,
        browserLauncher: _SimulatedBrowserLauncher((_) async {}),
        httpClient: mockHttp,
      );

      await expectLater(
        client.refreshCredentials(refreshToken: '1//revoked-token'),
        throwsA(isA<OAuthAuthorizationRevokedException>()),
      );
    });

    test('surfaces clear error when Google Drive API is not enabled in Cloud Console', () async {
      final mockHttp = MockClient((request) async {
        if (request.url == GoogleOAuthConfig.defaultUserInfoEndpoint) {
          return http.Response(
            jsonEncode(<String, Object?>{
              'sub': 'sub-1',
              'email': 'dev@gmail.com',
            }),
            HttpStatus.ok,
          );
        }
        return http.Response(
          jsonEncode(<String, Object?>{
            'error': <String, Object?>{
              'code': 403,
              'errors': <Object?>[
                <String, Object?>{'reason': 'accessNotConfigured'},
              ],
            },
          }),
          HttpStatus.forbidden,
        );
      });

      final client = GoogleDriveProviderClient(
        configResult: testConfig,
        browserLauncher: _SimulatedBrowserLauncher((_) async {}),
        httpClient: mockHttp,
      );

      await expectLater(
        client.verifyAccessToken('ya29.valid'),
        throwsA(
          isA<ProviderApiException>().having(
            (e) => e.code,
            'code',
            'drive_api_not_enabled',
          ),
        ),
      );
    });

    test('preserves previous refresh token and scopes when Google omits them on refresh', () async {
      final mockHttp = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, Object?>{
            'access_token': 'ya29.refreshed',
            'expires_in': 1800,
            'token_type': 'Bearer',
          }),
          HttpStatus.ok,
        );
      });

      final client = GoogleDriveProviderClient(
        configResult: testConfig,
        browserLauncher: _SimulatedBrowserLauncher((_) async {}),
        httpClient: mockHttp,
      );

      final refreshed = await client.refreshCredentials(
        refreshToken: '1//keep-this-refresh',
        previousScopes: GoogleDriveProviderClient.requiredScopes,
      );

      expect(refreshed.accessToken, equals('ya29.refreshed'));
      expect(refreshed.refreshToken, equals('1//keep-this-refresh'));
      expect(refreshed.scopes, equals(GoogleDriveProviderClient.requiredScopes));
      expect(OAuthCredentials.fromJsonString(refreshed.toJsonString()).accessToken,
          equals('ya29.refreshed'));
    });

    test('rejects authorization when Google consent omits full drive scope', () async {
      final browserLauncher = _SimulatedBrowserLauncher((authUrl) async {
        expect(
          authUrl.queryParameters['scope'],
          contains(GoogleDriveProviderClient.fullDriveScope),
        );
        final redirectUri = Uri.parse(authUrl.queryParameters['redirect_uri']!);
        final state = authUrl.queryParameters['state']!;
        await http.get(
          redirectUri.replace(
            queryParameters: <String, String>{
              'code': 'partial-scope-code',
              'state': state,
            },
          ),
        );
      });

      final mockHttp = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, Object?>{
            'access_token': 'ya29.metadata-only',
            'refresh_token': '1//metadata-only',
            'expires_in': 3600,
            'token_type': 'Bearer',
            'scope':
                'openid email profile https://www.googleapis.com/auth/drive.metadata.readonly',
          }),
          HttpStatus.ok,
        );
      });

      final client = GoogleDriveProviderClient(
        configResult: testConfig,
        browserLauncher: browserLauncher,
        httpClient: mockHttp,
      );

      await expectLater(
        client.authorize(),
        throwsA(
          isA<OAuthAuthorizationRevokedException>().having(
            (e) => e.code,
            'code',
            'insufficient_oauth_scope',
          ),
        ),
      );
    });
  });
}
