import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multidrive/app/app.dart';
import 'package:multidrive/core/errors/app_exceptions.dart';
import 'package:multidrive/features/connected_drives/application/drive_account_service.dart';
import 'package:multidrive/features/connected_drives/application/drive_accounts_controller.dart';
import 'package:multidrive/features/connected_drives/domain/drive_provider_client.dart';
import 'package:multidrive/features/connected_drives/domain/oauth_credentials.dart';

import '../../helpers/test_fakes.dart';

void main() {
  group('DriveAccountsScreen widget flow', () {
    late InMemoryDriveAccountRepository repository;
    late InMemoryCredentialStore credentialStore;
    late FakeGoogleDriveProviderClient fakeGoogle;
    late DriveAccountService service;
    late DriveAccountsController controller;

    setUp(() {
      repository = InMemoryDriveAccountRepository();
      credentialStore = InMemoryCredentialStore();
      fakeGoogle = FakeGoogleDriveProviderClient();
      service = DriveAccountService(
        repository: repository,
        credentialStore: credentialStore,
        googleProviderClient: fakeGoogle,
      );
      controller = DriveAccountsController(service);
    });

    tearDown(() {
      controller.dispose();
    });

    Future<void> pumpDesktopApp(WidgetTester tester) async {
      // Test at the SRS minimum desktop window size (1024 x 640).
      tester.view.physicalSize = const Size(1024, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await controller.initialize();
      await tester.pumpWidget(MultiDriveApp(controller: controller));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'shows empty state, connects two accounts, handles non-blocking cancel and isolated disconnect',
      (tester) async {
        await pumpDesktopApp(tester);

        expect(find.text('Akun Drive'), findsAtLeastNWidgets(1));
        expect(find.text('Belum Ada Akun Google Drive Terhubung'), findsOneWidget);

        // Connect first account.
        fakeGoogle.onAuthorize = ({loginHint, onCancelHandleReady}) async {
          return ProviderAuthorizationResult(
            identity: const ProviderAccountIdentity(
              providerAccountId: 'sub-1',
              email: 'johannes.personal@gmail.com',
              displayName: 'Johannes Personal',
            ),
            credentials: OAuthCredentials(
              accessToken: 'at-1',
              refreshToken: 'rt-1',
              expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
            ),
          );
        };

        await tester.tap(find.text('Hubungkan Google Drive Pertama'));
        await tester.pumpAndSettle();

        expect(find.text('johannes.personal@gmail.com'), findsOneWidget);
        expect(find.text('Terhubung'), findsOneWidget);

        // Connect second account without replacing the first.
        fakeGoogle.onAuthorize = ({loginHint, onCancelHandleReady}) async {
          return ProviderAuthorizationResult(
            identity: const ProviderAccountIdentity(
              providerAccountId: 'sub-2',
              email: 'johannes.study@gmail.com',
              displayName: 'Johannes Study',
            ),
            credentials: OAuthCredentials(
              accessToken: 'at-2',
              refreshToken: 'rt-2',
              expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
            ),
          );
        };

        await tester.tap(find.text('Hubungkan Google Drive'));
        await tester.pumpAndSettle();

        expect(find.text('johannes.personal@gmail.com'), findsOneWidget);
        expect(find.text('johannes.study@gmail.com'), findsOneWidget);
        expect(find.text('Terhubung'), findsNWidgets(2));

        // Start a third OAuth flow and cancel via non-blocking banner.
        final pendingAuth = Completer<ProviderAuthorizationResult>();
        fakeGoogle.onAuthorize = ({loginHint, onCancelHandleReady}) {
          onCancelHandleReady?.call(
            TestCancelHandle(() async {
              if (!pendingAuth.isCompleted) {
                pendingAuth.completeError(
                  const OAuthCancelledException(
                    'Proses otorisasi Google dibatalkan.',
                  ),
                );
              }
            }),
          );
          return pendingAuth.future;
        };

        await tester.tap(find.text('Hubungkan Google Drive'));
        await tester.pump();

        // Existing accounts stay visible while OAuth is pending.
        expect(find.text('Otorisasi Google Sedang Berlangsung'), findsOneWidget);
        expect(find.text('johannes.personal@gmail.com'), findsOneWidget);
        expect(find.text('johannes.study@gmail.com'), findsOneWidget);

        await tester.tap(find.text('Batalkan'));
        await tester.pumpAndSettle();

        expect(find.text('Proses otorisasi Google dibatalkan.'), findsOneWidget);

        // Disconnect the first account via confirmation dialog.
        await tester.tap(find.text('Lepas Akun').first);
        await tester.pumpAndSettle();

        expect(find.text('Lepas Akun Google Drive?'), findsOneWidget);
        expect(
          find.textContaining('File di Google Drive Anda tidak akan dihapus'),
          findsOneWidget,
        );

        await tester.tap(find.widgetWithText(FilledButton, 'Lepas Akun'));
        await tester.pumpAndSettle();

        expect(find.text('johannes.personal@gmail.com'), findsNothing);
        expect(find.text('johannes.study@gmail.com'), findsOneWidget);
      },
    );

    testWidgets(
      'marks only revoked account as Perlu Otorisasi Ulang while healthy account stays Terhubung',
      (tester) async {
        // Seed two connected accounts before opening the screen.
        fakeGoogle.onAuthorize = ({loginHint, onCancelHandleReady}) async {
          return ProviderAuthorizationResult(
            identity: const ProviderAccountIdentity(
              providerAccountId: 'sub-ok',
              email: 'ok@gmail.com',
            ),
            credentials: OAuthCredentials(
              accessToken: 'at-ok',
              refreshToken: 'rt-ok',
              expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
            ),
          );
        };
        await service.connectGoogleAccount();

        fakeGoogle.onAuthorize = ({loginHint, onCancelHandleReady}) async {
          return ProviderAuthorizationResult(
            identity: const ProviderAccountIdentity(
              providerAccountId: 'sub-revoked',
              email: 'revoked@gmail.com',
            ),
            credentials: OAuthCredentials(
              accessToken: 'at-revoked',
              refreshToken: 'rt-revoked',
              expiresAt: DateTime.now().toUtc().subtract(const Duration(minutes: 5)),
            ),
          );
        };
        await service.connectGoogleAccount();

        fakeGoogle.onVerify = (accessToken) async {
          if (accessToken == 'at-ok') {
            return const ProviderAccountIdentity(
              providerAccountId: 'sub-ok',
              email: 'ok@gmail.com',
            );
          }
          throw const OAuthAuthorizationRevokedException('Token dicabut.');
        };
        fakeGoogle.onRefresh = ({
          required refreshToken,
          previousScopes = const <String>[],
        }) async {
          throw const OAuthAuthorizationRevokedException(
            'Akses dicabut oleh pengguna. Silakan otorisasi ulang.',
          );
        };

        await pumpDesktopApp(tester);

        expect(find.text('ok@gmail.com'), findsOneWidget);
        expect(find.text('revoked@gmail.com'), findsOneWidget);
        expect(find.text('Terhubung'), findsOneWidget);
        expect(find.text('Perlu Otorisasi Ulang'), findsOneWidget);
        expect(find.text('Otorisasi Ulang'), findsOneWidget);
      },
    );

    testWidgets('shows setup banner when Google OAuth config is missing', (tester) async {
      fakeGoogle.configured = false;
      fakeGoogle.issueMessage = 'Konfigurasi OAuth belum diatur.';

      await pumpDesktopApp(tester);

      expect(find.text('Konfigurasi Google OAuth Diperlukan'), findsOneWidget);
      expect(find.text('Konfigurasi OAuth belum diatur.'), findsOneWidget);
    });
  });
}
