import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multidrive/features/connected_drives/application/backend_drive_account_service.dart';
import 'package:multidrive/features/connected_drives/application/drive_accounts_controller.dart';
import 'package:multidrive/features/connected_drives/domain/backend_drive_api_client.dart';
import 'package:multidrive/features/connected_drives/domain/drive_account.dart';
import 'package:multidrive/features/connected_drives/presentation/drive_accounts_screen.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_item.dart';
import 'package:multidrive/features/file_explorer/presentation/widgets/file_list_row.dart';
import 'package:multidrive/platform/oauth_callback/browser_launcher.dart';

class _FakeMultiProviderApiClient implements MultiProviderDriveApiClient {
  final List<DriveAccount> drives = <DriveAccount>[];
  final Map<String, ({DriveProvider provider, String state})> states =
      <String, ({DriveProvider provider, String state})>{};
  int _seq = 0;

  @override
  Future<List<BackendProviderStatus>> listProviders({
    required String accessToken,
  }) async {
    return const <BackendProviderStatus>[
      BackendProviderStatus(
        provider: DriveProvider.googleDrive,
        displayName: 'Google Drive',
        configured: true,
      ),
      BackendProviderStatus(
        provider: DriveProvider.oneDrive,
        displayName: 'Microsoft OneDrive',
        configured: true,
      ),
      BackendProviderStatus(
        provider: DriveProvider.dropbox,
        displayName: 'Dropbox',
        configured: true,
      ),
    ];
  }

  @override
  Future<BackendGoogleOAuthStatus> getGoogleOAuthStatus({
    required String accessToken,
  }) async =>
      const BackendGoogleOAuthStatus(configured: true);

  @override
  Future<List<DriveAccount>> listDrives({required String accessToken}) async =>
      List<DriveAccount>.from(drives);

  @override
  Future<DriveAccount> getDrive({
    required String accessToken,
    required String driveId,
  }) async =>
      drives.firstWhere((d) => d.driveId == driveId);

  @override
  Future<BackendOAuthStartResult> startProviderConnect({
    required String accessToken,
    required DriveProvider provider,
    required String redirectUri,
    String? loginHint,
  }) async {
    _seq++;
    final state = 'state_${provider.storageKey}_${_seq}_abcdefghijklm';
    states[state] = (provider: provider, state: state);
    return BackendOAuthStartResult(
      authorizationUrl: Uri.parse(redirectUri).replace(
        queryParameters: <String, String>{
          'code': 'code_$_seq',
          'state': state,
        },
      ),
      state: state,
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 10)),
      mode: 'connect',
    );
  }

  @override
  Future<BackendConnectResult> completeProviderCallback({
    required String accessToken,
    required DriveProvider provider,
    required String state,
    String? code,
    String? error,
  }) async {
    final now = DateTime.now().toUtc();
    final created = DriveAccount(
      driveId: 'drive-${provider.storageKey}-$_seq',
      provider: provider,
      providerAccountId: '${provider.storageKey}-sub-$_seq',
      accountEmail: '${provider.storageKey}.$_seq@example.com',
      displayName: provider.displayName,
      credentialRef: '',
      connectionStatus: DriveConnectionStatus.connected,
      connectedAt: now,
      lastVerifiedAt: now,
      createdAt: now,
      updatedAt: now,
      isBackendManaged: true,
    );
    drives.add(created);
    return BackendConnectResult(
      account: created,
      wasAlreadyConnected: false,
      mode: 'connect',
      message: 'Akun ${provider.displayName} ${created.accountEmail} terhubung.',
    );
  }

  @override
  Future<BackendOAuthStartResult> startGoogleConnect({
    required String accessToken,
    required String redirectUri,
    String? loginHint,
  }) =>
      startProviderConnect(
        accessToken: accessToken,
        provider: DriveProvider.googleDrive,
        redirectUri: redirectUri,
        loginHint: loginHint,
      );

  @override
  Future<BackendConnectResult> completeGoogleCallback({
    required String accessToken,
    required String state,
    String? code,
    String? error,
  }) =>
      completeProviderCallback(
        accessToken: accessToken,
        provider: DriveProvider.googleDrive,
        state: state,
        code: code,
        error: error,
      );

  @override
  Future<BackendOAuthStartResult> startGoogleReauthorize({
    required String accessToken,
    required String driveId,
    required String redirectUri,
  }) =>
      throw UnimplementedError();

  @override
  Future<DriveAccount> verifyDrive({
    required String accessToken,
    required String driveId,
  }) async =>
      drives.firstWhere((d) => d.driveId == driveId);

  @override
  Future<String> disconnectDrive({
    required String accessToken,
    required String driveId,
  }) async {
    drives.removeWhere((d) => d.driveId == driveId);
    return 'Terputus.';
  }
}

class _SimulatingBrowser implements BrowserLauncher {
  @override
  Future<void> launchExternalUrl(Uri uri) async {
    unawaited(
      Future<void>(() async {
        final socket = await Socket.connect(uri.host, uri.port);
        try {
          socket.write(
            'GET ${uri.path}?${uri.query} HTTP/1.1\r\n'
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
  test('DriveProvider parses google_drive, onedrive, and dropbox', () {
    expect(DriveProvider.fromStorageKey('google_drive'), DriveProvider.googleDrive);
    expect(DriveProvider.fromStorageKey('onedrive'), DriveProvider.oneDrive);
    expect(DriveProvider.fromStorageKey('dropbox'), DriveProvider.dropbox);
    expect(DriveProvider.oneDrive.displayName, 'Microsoft OneDrive');
    expect(() => DriveProvider.fromStorageKey('unknown_cloud'),
        throwsA(isA<FormatException>()));
  });

  test('controller connects Microsoft OneDrive and Dropbox via multi-provider endpoints', () async {
    final api = _FakeMultiProviderApiClient();
    final service = BackendDriveAccountService(
      apiClient: api,
      browserLauncher: _SimulatingBrowser(),
    );
    final controller = DriveAccountsController(
      null,
      backendService: service,
      accessTokenProvider: () => 'token-m8',
    );
    addTearDown(controller.dispose);

    await controller.initialize();
    expect(controller.providers.length, 3);
    expect(controller.isProviderConfigured(DriveProvider.oneDrive), isTrue);
    expect(controller.isProviderConfigured(DriveProvider.dropbox), isTrue);

    await controller.connectProviderAccount(DriveProvider.oneDrive);
    await controller.connectProviderAccount(DriveProvider.dropbox);
    expect(controller.accounts.length, 2);
    expect(controller.accounts[0].provider, DriveProvider.oneDrive);
    expect(controller.accounts[1].provider, DriveProvider.dropbox);
  });

  testWidgets('Tambah Akun Cloud dialog lists all 3 providers and FileListRow displays provider',
      (tester) async {
    tester.view.physicalSize = const Size(1024, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _FakeMultiProviderApiClient();
    final service = BackendDriveAccountService(
      apiClient: api,
      browserLauncher: _SimulatingBrowser(),
    );
    final controller = DriveAccountsController(
      null,
      backendService: service,
      accessTokenProvider: () => 'token-m8',
    );
    addTearDown(controller.dispose);

    await tester.runAsync(() async {
      await controller.initialize();
      await controller.connectProviderAccount(DriveProvider.oneDrive);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DriveAccountsWorkspace(controller: controller),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('onedrive.1@example.com'), findsOneWidget);
    expect(find.text('Microsoft OneDrive'), findsWidgets);

    await tester.tap(find.byKey(const Key('add_cloud_account_button')));
    await tester.pumpAndSettle();
    expect(find.text('Google Drive'), findsOneWidget);
    expect(find.text('Microsoft OneDrive'), findsWidgets);
    expect(find.text('Dropbox'), findsOneWidget);
    await tester.tap(find.text('Tutup'));
    await tester.pumpAndSettle();

    final item = DriveFileItem.fromBackendJson(<String, dynamic>{
      'item_id': 'item-dbx-1',
      'drive_id': 'drive-dbx-1',
      'provider': 'dropbox',
      'account_email': 'work@dropbox.com',
      'provider_item_id': 'id:dbx-1',
      'nama_item': 'Brief_Dropbox.pdf',
      'tipe_item': 'file',
      'mime_type': 'application/pdf',
      'ukuran_file': 2048,
      'is_private': true,
      'owned_by_me': true,
    });
    expect(item.provider, DriveProvider.dropbox);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FileListRow(
            item: item,
            isSearchResult: false,
            isBusy: false,
            onOpen: () {},
            onOpenContainingFolder: () {},
            onDownload: () {},
            onRename: () {},
            onMove: () {},
            onTrash: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Dropbox'), findsOneWidget);
    expect(find.text('work@dropbox.com'), findsOneWidget);
  });
}
