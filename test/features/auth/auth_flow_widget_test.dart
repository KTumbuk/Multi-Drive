import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multidrive/app/app.dart';
import 'package:multidrive/core/errors/app_exceptions.dart';
import 'package:multidrive/features/auth/application/auth_controller.dart';
import 'package:multidrive/features/auth/application/auth_service.dart';
import 'package:multidrive/features/auth/data/secure_session_store.dart';
import 'package:multidrive/features/auth/domain/auth_repository.dart';
import 'package:multidrive/features/auth/domain/auth_user.dart';
import 'package:multidrive/features/connected_drives/application/drive_account_service.dart';
import 'package:multidrive/features/connected_drives/application/drive_accounts_controller.dart';
import 'package:multidrive/features/connected_drives/domain/drive_account.dart';

import '../../helpers/test_fakes.dart';

class _FakeAuthApiClient implements AuthApiClient {
  final Map<String, ({AuthUser user, String password})> _usersByEmail = {};
  final Map<String, AuthSession> _activeSessions = {};
  int _counter = 0;

  @override
  Future<AuthSession> register({
    required String nama,
    required String email,
    required String password,
    required String konfirmasiPassword,
    String? clientInfo,
  }) async {
    final normalized = email.trim().toLowerCase();
    if (_usersByEmail.containsKey(normalized)) {
      throw const AuthDuplicateEmailException(
        'Email ini sudah terdaftar. Silakan gunakan email lain atau masuk ke akun Anda.',
      );
    }
    _counter++;
    final user = AuthUser(
      userId: '00000000-0000-0000-0000-00000000000$_counter',
      nama: nama.trim(),
      email: normalized,
      createdAt: DateTime.now().toUtc(),
    );
    _usersByEmail[normalized] = (user: user, password: password);
    final session = AuthSession(
      accessToken: 'tok_$_counter',
      expiresAt: DateTime.now().toUtc().add(const Duration(days: 7)),
      user: user,
    );
    _activeSessions[session.accessToken] = session;
    return session;
  }

  @override
  Future<AuthSession> login({
    required String email,
    required String password,
    String? clientInfo,
  }) async {
    final normalized = email.trim().toLowerCase();
    final record = _usersByEmail[normalized];
    if (record == null || record.password != password) {
      throw const AuthCredentialsException('Email atau kata sandi salah.');
    }
    _counter++;
    final session = AuthSession(
      accessToken: 'tok_$_counter',
      expiresAt: DateTime.now().toUtc().add(const Duration(days: 7)),
      user: record.user,
    );
    _activeSessions[session.accessToken] = session;
    return session;
  }

  @override
  Future<AuthSession> validateSession({required String accessToken}) async {
    final session = _activeSessions[accessToken];
    if (session == null || session.isExpired()) {
      throw const AuthSessionExpiredException(
        'Sesi Anda telah berakhir. Silakan masuk kembali.',
      );
    }
    return session;
  }

  @override
  Future<void> logout({required String accessToken}) async {
    _activeSessions.remove(accessToken);
  }

  @override
  Future<void> syncDriveMetadata({
    required String accessToken,
    required String provider,
    required String remoteAccountId,
    String? accountEmail,
    int? kapasitasTotal,
    int? kapasitasTerpakai,
  }) async {}
}

void main() {
  group('Multi Drive desktop authentication UI flow', () {
    late InMemoryDriveAccountRepository driveRepo;
    late InMemoryCredentialStore credentialStore;
    late FakeGoogleDriveProviderClient fakeGoogle;
    late DriveAccountsController driveAccountsController;
    late _FakeAuthApiClient fakeAuthApi;
    late SecureSessionStore sessionStore;
    late AuthController authController;

    setUp(() {
      driveRepo = InMemoryDriveAccountRepository();
      credentialStore = InMemoryCredentialStore();
      fakeGoogle = FakeGoogleDriveProviderClient();
      driveAccountsController = DriveAccountsController(
        DriveAccountService(
          repository: driveRepo,
          credentialStore: credentialStore,
          googleProviderClient: fakeGoogle,
        ),
      );
      fakeAuthApi = _FakeAuthApiClient();
      sessionStore = SecureSessionStore(credentialStore);
      authController = AuthController(
        AuthService(
          apiClient: fakeAuthApi,
          sessionStore: sessionStore,
        ),
      );
    });

    tearDown(() {
      authController.dispose();
      driveAccountsController.dispose();
    });

    Future<void> pumpApp(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1024, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MultiDriveApp(
          controller: driveAccountsController,
          authController: authController,
          onAuthenticated: () => driveAccountsController.initialize(),
        ),
      );
      await authController.restoreSession();
      await tester.pumpAndSettle();
    }

    testWidgets(
      'gates unauthenticated users, registers into main app, and logs out without disconnecting Google Drive',
      (tester) async {
        // Pre-populate an existing local connected Google Drive account.
        final now = DateTime.now().toUtc();
        await driveRepo.insert(
          DriveAccount(
            driveId: 'drive-existing-1',
            provider: DriveProvider.googleDrive,
            providerAccountId: 'sub-existing',
            accountEmail: 'existing.drive@gmail.com',
            credentialRef: 'MultiDrive:oauth:google_drive:drive-existing-1',
            connectionStatus: DriveConnectionStatus.connected,
            connectedAt: now,
            createdAt: now,
            updatedAt: now,
          ),
        );

        await pumpApp(tester);

        // 1. First install shows Login screen, NOT main app.
        expect(find.text('Masuk ke Multi Drive'), findsOneWidget);
        expect(find.text('Akun Drive'), findsNothing);

        // 2. Navigate to Registration screen.
        await tester.tap(find.byKey(const Key('go_to_register_button')));
        await tester.pumpAndSettle();
        expect(find.text('Daftar Akun Multi Drive'), findsOneWidget);

        // 3. Fill registration form and submit.
        await tester.enterText(
          find.byKey(const Key('register_nama_field')),
          'Agung Pratama',
        );
        await tester.enterText(
          find.byKey(const Key('register_email_field')),
          'agung@example.com',
        );
        await tester.enterText(
          find.byKey(const Key('register_password_field')),
          'Password123',
        );
        await tester.enterText(
          find.byKey(const Key('register_confirm_password_field')),
          'Password123',
        );
        await tester.tap(find.byKey(const Key('register_submit_button')));
        await tester.pumpAndSettle();

        // 4. Main application opens showing authenticated user's name and existing Google Drive account.
        expect(find.text('Akun Drive'), findsAtLeastNWidgets(1));
        expect(find.text('Agung Pratama'), findsOneWidget);
        expect(find.text('agung@example.com'), findsOneWidget);
        expect(find.text('existing.drive@gmail.com'), findsOneWidget);

        // 5. Open account menu and log out with confirmation.
        await tester.tap(find.byKey(const Key('user_account_menu_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('menu_logout_item')));
        await tester.pumpAndSettle();

        expect(find.text('Keluar dari Multi Drive?'), findsOneWidget);
        await tester.tap(find.byKey(const Key('logout_confirm_button')));
        await tester.pumpAndSettle();

        // 6. Back on Login screen, stored session cleared, Google Drive account untouched.
        expect(find.text('Masuk ke Multi Drive'), findsOneWidget);
        expect(await sessionStore.read(), isNull);
        expect((await driveRepo.listAll()).length, 1);
      },
    );

    testWidgets('restores valid persisted session on app reopen', (tester) async {
      final session = await fakeAuthApi.register(
        nama: 'Rina Wijaya',
        email: 'rina@example.com',
        password: 'Password123',
        konfirmasiPassword: 'Password123',
      );
      await sessionStore.save(
        StoredSessionCredential(
          accessToken: session.accessToken,
          expiresAt: session.expiresAt,
        ),
      );

      await pumpApp(tester);

      expect(find.text('Rina Wijaya'), findsOneWidget);
      expect(find.text('Akun Drive'), findsAtLeastNWidgets(1));
      expect(find.text('Masuk ke Multi Drive'), findsNothing);
    });
  });
}
