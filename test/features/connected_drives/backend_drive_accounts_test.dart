import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multidrive/app/app.dart';
import 'package:multidrive/core/errors/app_exceptions.dart';
import 'package:multidrive/features/connected_drives/application/backend_drive_account_service.dart';
import 'package:multidrive/features/connected_drives/application/drive_accounts_controller.dart';
import 'package:multidrive/features/connected_drives/domain/backend_drive_api_client.dart';
import 'package:multidrive/features/connected_drives/domain/drive_account.dart';
import 'package:multidrive/platform/oauth_callback/browser_launcher.dart';

class _FakeBackendDriveApiClient implements BackendDriveApiClient {
  final Map<String, List<DriveAccount>> _drivesByToken =
      <String, List<DriveAccount>>{};
  final Map<String, ({String token, String mode, String? driveId})> _states =
      <String, ({String token, String mode, String? driveId})>{};
  int _seq = 0;

  bool configured = true;
  bool throwUnavailableOnList = false;
  ({String sub, String email, String? displayName}) nextGoogleIdentity = (
    sub: 'sub-google-1',
    email: 'usera.personal@gmail.com',
    displayName: 'User A Personal',
  );
  String? lastLoginHint;

  void seedDrive(String token, DriveAccount drive) {
    _drivesByToken.putIfAbsent(token, () => <DriveAccount>[]).add(drive);
  }

  @override
  Future<BackendGoogleOAuthStatus> getGoogleOAuthStatus({
    required String accessToken,
  }) async {
    return BackendGoogleOAuthStatus(
      configured: configured,
      message: configured ? null : 'Google OAuth belum dikonfigurasi di server.',
    );
  }

  @override
  Future<List<DriveAccount>> listDrives({required String accessToken}) async {
    if (throwUnavailableOnList) {
      throw const BackendUnavailableException(
        'Tidak dapat terhubung ke server Multi Drive.',
      );
    }
    return List<DriveAccount>.of(
      _drivesByToken[accessToken] ?? const <DriveAccount>[],
    );
  }

  @override
  Future<DriveAccount> getDrive({
    required String accessToken,
    required String driveId,
  }) async {
    final list = _drivesByToken[accessToken] ?? const <DriveAccount>[];
    for (final item in list) {
      if (item.driveId == driveId) return item;
    }
    throw const ProviderApiException('Akun drive tidak ditemukan.');
  }

  @override
  Future<BackendOAuthStartResult> startGoogleConnect({
    required String accessToken,
    required String redirectUri,
    String? loginHint,
  }) async {
    lastLoginHint = loginHint;
    _seq++;
    final state = 'state_connect_${_seq}_abcdefghijklmnop';
    _states[state] = (token: accessToken, mode: 'connect', driveId: null);
    final authUrl = Uri.parse(redirectUri).replace(
      queryParameters: <String, String>{
        'code': 'auth_code_$_seq',
        'state': state,
      },
    );
    return BackendOAuthStartResult(
      authorizationUrl: authUrl,
      state: state,
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 10)),
      mode: 'connect',
    );
  }

  @override
  Future<BackendOAuthStartResult> startGoogleReauthorize({
    required String accessToken,
    required String driveId,
    required String redirectUri,
  }) async {
    _seq++;
    final state = 'state_reauth_${_seq}_abcdefghijklmnop';
    _states[state] = (token: accessToken, mode: 'reauthorize', driveId: driveId);
    final authUrl = Uri.parse(redirectUri).replace(
      queryParameters: <String, String>{
        'code': 'reauth_code_$_seq',
        'state': state,
      },
    );
    return BackendOAuthStartResult(
      authorizationUrl: authUrl,
      state: state,
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 10)),
      mode: 'reauthorize',
    );
  }

  @override
  Future<BackendConnectResult> completeGoogleCallback({
    required String accessToken,
    required String state,
    String? code,
    String? error,
  }) async {
    final entry = _states.remove(state);
    if (entry == null || entry.token != accessToken) {
      throw const ProviderApiException('State otorisasi tidak valid.');
    }
    if (error != null && error.isNotEmpty) {
      throw const OAuthCancelledException('Izin ditolak.');
    }

    final list = _drivesByToken.putIfAbsent(accessToken, () => <DriveAccount>[]);
    final now = DateTime.now().toUtc();

    if (entry.mode == 'reauthorize') {
      final idx = list.indexWhere((d) => d.driveId == entry.driveId);
      if (idx == -1) {
        throw const ProviderApiException('Akun drive tidak ditemukan.');
      }
      final updated = list[idx].copyWith(
        connectionStatus: DriveConnectionStatus.connected,
        lastVerifiedAt: now,
        clearLastErrorMessage: true,
      );
      list[idx] = updated;
      return BackendConnectResult(
        account: updated,
        wasAlreadyConnected: true,
        mode: 'reauthorize',
        message: 'Otorisasi ulang untuk ${updated.accountEmail} berhasil.',
      );
    }

    final existingIdx = list.indexWhere(
      (d) => d.providerAccountId == nextGoogleIdentity.sub,
    );
    if (existingIdx != -1) {
      final existing = list[existingIdx].copyWith(
        accountEmail: nextGoogleIdentity.email,
        lastVerifiedAt: now,
        connectionStatus: DriveConnectionStatus.connected,
      );
      list[existingIdx] = existing;
      return BackendConnectResult(
        account: existing,
        wasAlreadyConnected: true,
        mode: 'connect',
        message:
            'Akun ${existing.accountEmail} sudah terhubung pada akun Multi Drive Anda.',
      );
    }

    final created = DriveAccount(
      driveId: 'backend-drive-$_seq',
      ownerUserId: 'owner-$accessToken',
      provider: DriveProvider.googleDrive,
      providerAccountId: nextGoogleIdentity.sub,
      accountEmail: nextGoogleIdentity.email,
      displayName: nextGoogleIdentity.displayName,
      credentialRef: '',
      connectionStatus: DriveConnectionStatus.connected,
      connectedAt: now,
      lastVerifiedAt: now,
      createdAt: now,
      updatedAt: now,
      kapasitasTotal: 16106127360,
      kapasitasTerpakai: 1073741824,
      isBackendManaged: true,
    );
    list.add(created);
    return BackendConnectResult(
      account: created,
      wasAlreadyConnected: false,
      mode: 'connect',
      message:
          'Akun Google Drive ${created.accountEmail} berhasil dihubungkan ke akun Multi Drive Anda.',
    );
  }

  @override
  Future<DriveAccount> verifyDrive({
    required String accessToken,
    required String driveId,
  }) async {
    return getDrive(accessToken: accessToken, driveId: driveId);
  }

  @override
  Future<String> disconnectDrive({
    required String accessToken,
    required String driveId,
  }) async {
    final list = _drivesByToken[accessToken];
    if (list == null) {
      throw const ProviderApiException('Akun drive tidak ditemukan.');
    }
    final idx = list.indexWhere((d) => d.driveId == driveId);
    if (idx == -1) {
      throw const ProviderApiException('Akun drive tidak ditemukan.');
    }
    final removed = list.removeAt(idx);
    return 'Koneksi akun ${removed.accountEmail} berhasil diputuskan dari Multi Drive.';
  }
}

/// Simulates the system browser immediately calling the local loopback callback URI.
class _LoopbackSimulatingBrowserLauncher implements BrowserLauncher {
  @override
  Future<void> launchExternalUrl(Uri uri) async {
    unawaited(
      Future<void>(() async {
        final socket = await Socket.connect(uri.host, uri.port);
        try {
          final pathAndQuery =
              uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
          socket.write(
            'GET $pathAndQuery HTTP/1.1\r\n'
            'Host: ${uri.host}:${uri.port}\r\n'
            'Connection: close\r\n\r\n',
          );
          await socket.flush();
          await socket.drain<void>();
        } finally {
          await socket.close();
        }
      }),
    );
  }
}

void main() {
  group('Backend-managed Drive Accounts (PostgreSQL)', () {
    late _FakeBackendDriveApiClient fakeBackendApi;
    late BackendDriveAccountService backendService;
    late DriveAccountsController controller;
    late String activeToken;

    setUp(() {
      activeToken = 'token-user-a';
      fakeBackendApi = _FakeBackendDriveApiClient();
      backendService = BackendDriveAccountService(
        apiClient: fakeBackendApi,
        browserLauncher: _LoopbackSimulatingBrowserLauncher(),
      );
      controller = DriveAccountsController(
        null,
        backendService: backendService,
        accessTokenProvider: () => activeToken,
      );
    });

    tearDown(() {
      controller.dispose();
    });

    test(
      'connects multiple backend accounts, handles duplicates, and isolates users',
      () async {
        final now = DateTime.now().toUtc();

        await controller.initialize();
        expect(controller.accounts, isEmpty);

        // User A connects first Google account.
        fakeBackendApi.nextGoogleIdentity = (
          sub: 'sub-google-1',
          email: 'usera.personal@gmail.com',
          displayName: 'User A Personal',
        );
        await controller.connectGoogleAccount();
        expect(controller.accounts.length, 1);
        expect(controller.accounts.first.isBackendManaged, isTrue);

        // User A connects a second independent Google account.
        fakeBackendApi.nextGoogleIdentity = (
          sub: 'sub-google-2',
          email: 'usera.campus@univ.ac.id',
          displayName: 'User A Campus',
        );
        await controller.connectGoogleAccount();
        expect(controller.accounts.length, 2);

        // Duplicate connection refreshes without creating a 3rd account.
        await controller.connectGoogleAccount();
        expect(controller.accounts.length, 2);
        expect(controller.feedbackBanner?.kind, FeedbackBannerKind.info);

        // User A logs out -> controller resets immediately, then User B logs in.
        controller.resetForLoggedOutUser();
        expect(controller.accounts, isEmpty);

        activeToken = 'token-user-b';
        fakeBackendApi.seedDrive(
          'token-user-b',
          DriveAccount(
            driveId: 'backend-drive-user-b',
            ownerUserId: 'owner-user-b',
            provider: DriveProvider.googleDrive,
            providerAccountId: 'sub-work-b',
            accountEmail: 'work.b@company.com',
            credentialRef: '',
            connectionStatus: DriveConnectionStatus.connected,
            connectedAt: now,
            createdAt: now,
            updatedAt: now,
            isBackendManaged: true,
          ),
        );

        await controller.initialize();
        // User B sees ONLY User B's Work drive, NEVER User A's accounts!
        expect(controller.accounts.length, 1);
        expect(controller.accounts.first.accountEmail, 'work.b@company.com');
      },
    );

    testWidgets(
      'renders Indonesian backend labels and disconnect confirmation',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final now = DateTime.now().toUtc();
        fakeBackendApi.seedDrive(
          activeToken,
          DriveAccount(
            driveId: 'backend-1',
            ownerUserId: 'user-a',
            provider: DriveProvider.googleDrive,
            providerAccountId: 'sub-a-1',
            accountEmail: 'personal.a@gmail.com',
            displayName: 'Personal A',
            credentialRef: '',
            connectionStatus: DriveConnectionStatus.connected,
            connectedAt: now,
            lastVerifiedAt: now,
            createdAt: now,
            updatedAt: now,
            kapasitasTotal: 16106127360,
            kapasitasTerpakai: 1073741824,
            isBackendManaged: true,
          ),
        );

        await controller.initialize();
        await tester.pumpWidget(MultiDriveApp(controller: controller));
        await tester.pumpAndSettle();

        expect(find.text('Akun Drive'), findsAtLeastNWidgets(1));
        expect(find.text('Hubungkan Akun Lain'), findsOneWidget);
        expect(find.text('personal.a@gmail.com'), findsOneWidget);
        expect(find.text('Terhubung'), findsOneWidget);
        expect(find.text('Otorisasi Ulang'), findsOneWidget);
        expect(find.text('Putuskan Koneksi'), findsOneWidget);
        expect(find.textContaining('1.0 GB / 15.0 GB'), findsOneWidget);

        // Disconnect via confirmation dialog.
        await tester.tap(find.text('Putuskan Koneksi'));
        await tester.pumpAndSettle();
        expect(find.text('Putuskan Koneksi Google Drive?'), findsOneWidget);

        await tester.tap(
          find.widgetWithText(FilledButton, 'Putuskan Koneksi'),
        );
        await tester.pumpAndSettle();

        expect(find.text('personal.a@gmail.com'), findsNothing);
        expect(find.text('Belum Ada Akun Google Drive Terhubung'), findsOneWidget);
      },
    );
  });
}
