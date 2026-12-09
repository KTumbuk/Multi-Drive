import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:multidrive/core/errors/app_exceptions.dart';
import 'package:multidrive/features/auth/application/auth_service.dart';
import 'package:multidrive/features/auth/data/http_auth_api_client.dart';
import 'package:multidrive/features/auth/data/secure_session_store.dart';
import 'package:multidrive/features/auth/domain/auth_user.dart';
import 'package:multidrive/features/auth/domain/auth_validators.dart';

import '../../helpers/test_fakes.dart';

void main() {
  group('AuthValidators', () {
    test('validates nama, email, registration password, and confirmation', () {
      expect(AuthValidators.validateNama(''), isNotNull);
      expect(AuthValidators.validateNama('A'), isNotNull);
      expect(AuthValidators.validateNama('Budi Santoso'), isNull);

      expect(AuthValidators.validateEmail(''), isNotNull);
      expect(AuthValidators.validateEmail('invalid-email'), isNotNull);
      expect(AuthValidators.validateEmail('budi@example.com'), isNull);

      expect(AuthValidators.validateRegistrationPassword('short1'), isNotNull);
      expect(AuthValidators.validateRegistrationPassword('OnlyLetters'), isNotNull);
      expect(AuthValidators.validateRegistrationPassword('12345678'), isNotNull);
      expect(AuthValidators.validateRegistrationPassword('Rahasia123'), isNull);

      expect(
        AuthValidators.validateKonfirmasiPassword(
          'Berbeda123',
          password: 'Rahasia123',
        ),
        isNotNull,
      );
      expect(
        AuthValidators.validateKonfirmasiPassword(
          'Rahasia123',
          password: 'Rahasia123',
        ),
        isNull,
      );
    });
  });

  group('HttpAuthApiClient & AuthService', () {
    late InMemoryCredentialStore credentialStore;
    late SecureSessionStore sessionStore;

    setUp(() {
      credentialStore = InMemoryCredentialStore();
      sessionStore = SecureSessionStore(credentialStore);
    });

    test('register persists session token in CredentialStore without storing password', () async {
      final expiresAt = DateTime.now().toUtc().add(const Duration(days: 7));
      final mockHttp = MockClient((request) async {
        expect(request.url.path, '/api/v1/auth/register');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['email'], 'budi@example.com');
        return http.Response(
          jsonEncode({
            'access_token': 'tok_register_secret_12345',
            'token_type': 'bearer',
            'expires_at': expiresAt.toIso8601String(),
            'user': {
              'user_id': '11111111-1111-1111-1111-111111111111',
              'nama': 'Budi Santoso',
              'email': 'budi@example.com',
              'created_at': DateTime.now().toUtc().toIso8601String(),
            },
          }),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      final apiClient = HttpAuthApiClient(
        baseUri: Uri.parse('http://192.168.100.169:8000'),
        httpClient: mockHttp,
      );
      final service = AuthService(
        apiClient: apiClient,
        sessionStore: sessionStore,
      );

      final session = await service.register(
        nama: 'Budi Santoso',
        email: '  BUDI@Example.com ',
        password: 'Password123',
        konfirmasiPassword: 'Password123',
      );

      expect(session.user.nama, 'Budi Santoso');
      expect(session.accessToken, 'tok_register_secret_12345');

      final rawStored = await credentialStore.read(
        SecureSessionStore.sessionCredentialKey,
      );
      expect(rawStored, isNotNull);
      expect(rawStored, contains('tok_register_secret_12345'));
      expect(rawStored, isNot(contains('Password123')));
    });

    test('maps duplicate email (409), wrong credentials (401), rate limit (429), and unreachable server', () async {
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/api/v1/auth/register') {
          return http.Response(
            jsonEncode({'detail': 'Email ini sudah terdaftar.'}),
            409,
          );
        }
        if (request.url.path == '/api/v1/auth/login') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body['email'] == 'limit@example.com') {
            return http.Response(
              jsonEncode({'detail': 'Terlalu banyak percobaan.'}),
              429,
            );
          }
          return http.Response(
            jsonEncode({'detail': 'Email atau kata sandi salah.'}),
            401,
          );
        }
        throw const SocketException('Connection refused');
      });

      final apiClient = HttpAuthApiClient(
        baseUri: Uri.parse('http://192.168.100.169:8000'),
        httpClient: mockHttp,
      );

      await expectLater(
        apiClient.register(
          nama: 'Dup',
          email: 'dup@example.com',
          password: 'Password123',
          konfirmasiPassword: 'Password123',
        ),
        throwsA(isA<AuthDuplicateEmailException>()),
      );

      await expectLater(
        apiClient.login(
          email: 'user@example.com',
          password: 'WrongPassword1',
        ),
        throwsA(isA<AuthCredentialsException>()),
      );

      await expectLater(
        apiClient.login(
          email: 'limit@example.com',
          password: 'Password123',
        ),
        throwsA(isA<AuthRateLimitException>()),
      );

      await expectLater(
        apiClient.validateSession(accessToken: 'tok_any'),
        throwsA(isA<BackendUnavailableException>()),
      );
    });

    test('restoreSession validates persisted token and clears expired/revoked sessions', () async {
      final futureExpiry = DateTime.now().toUtc().add(const Duration(days: 2));
      await sessionStore.save(
        StoredSessionCredential(
          accessToken: 'tok_valid',
          expiresAt: futureExpiry,
        ),
      );

      var serverRevoked = false;
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/api/v1/auth/me') {
          if (serverRevoked) {
            return http.Response(
              jsonEncode({'detail': 'Sesi telah kedaluwarsa.'}),
              401,
            );
          }
          expect(request.headers['Authorization'], 'Bearer tok_valid');
          return http.Response(
            jsonEncode({
              'user': {
                'user_id': '22222222-2222-2222-2222-222222222222',
                'nama': 'Siti Rahma',
                'email': 'siti@example.com',
                'created_at': DateTime.now().toUtc().toIso8601String(),
              },
              'session': {
                'session_id': '33333333-3333-3333-3333-333333333333',
                'created_at': DateTime.now().toUtc().toIso8601String(),
                'expires_at': futureExpiry.toIso8601String(),
              },
            }),
            200,
          );
        }
        if (request.url.path == '/api/v1/auth/logout') {
          serverRevoked = true;
          return http.Response(jsonEncode({'message': 'OK'}), 200);
        }
        return http.Response('', 404);
      });

      final service = AuthService(
        apiClient: HttpAuthApiClient(
          baseUri: Uri.parse('http://192.168.100.169:8000'),
          httpClient: mockHttp,
        ),
        sessionStore: sessionStore,
      );

      // Valid session restored
      final restored = await service.restoreSession();
      expect(restored.isAuthenticated, isTrue);
      expect(restored.session!.user.nama, 'Siti Rahma');

      // Logout revokes server session and clears local CredentialStore
      await service.logout(activeAccessToken: restored.session!.accessToken);
      expect(await sessionStore.read(), isNull);

      // Re-saving revoked token fails validation and clears store
      await sessionStore.save(
        StoredSessionCredential(
          accessToken: 'tok_valid',
          expiresAt: futureExpiry,
        ),
      );
      final expiredResult = await service.restoreSession();
      expect(expiredResult.isAuthenticated, isFalse);
      expect(expiredResult.wasExpiredOrInvalid, isTrue);
      expect(await sessionStore.read(), isNull);
    });
  });
}
