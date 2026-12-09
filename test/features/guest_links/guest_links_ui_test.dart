import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_item.dart';
import 'package:multidrive/features/file_explorer/presentation/widgets/file_list_row.dart';
import 'package:multidrive/features/guest_links/application/guest_links_controller.dart';
import 'package:multidrive/features/guest_links/domain/guest_link_api_client.dart';
import 'package:multidrive/features/guest_links/domain/guest_link_models.dart';
import 'package:multidrive/features/guest_links/presentation/guest_links_screen.dart';
import 'package:multidrive/features/guest_links/presentation/widgets/create_guest_link_dialog.dart';

class _FakeGuestLinkApiClient implements GuestLinkApiClient {
  final List<GuestLinkSummary> storedLinks = <GuestLinkSummary>[];
  final Map<String, List<GuestClaimLogItem>> logsByLink =
      <String, List<GuestClaimLogItem>>{};
  int? lastCreatedMaxClaims;
  String? lastRevokedLinkId;

  @override
  Future<CreatedGuestLink> createGuestLink({
    required String accessToken,
    required String itemId,
    required int maxClaims,
  }) async {
    lastCreatedMaxClaims = maxClaims;
    final created = CreatedGuestLink(
      linkId: 'link-created-1',
      itemId: itemId,
      namaItem: 'Laporan_M7.pdf',
      tipeItem: 'file',
      accountEmail: 'owner@gmail.com',
      batasUnduhan: maxClaims,
      jumlahUnduhan: 0,
      remainingClaims: maxClaims,
      isActive: true,
      status: GuestLinkStatus.active,
      createdAt: DateTime(2026, 11, 30, 12, 0),
      totalDownloadEvents: 0,
      publicUrl:
          'https://pristine-manila-expire.ngrok-free.dev/guest/tok-abc123',
    );
    storedLinks.insert(0, created);
    return created;
  }

  @override
  Future<List<GuestLinkSummary>> listGuestLinks({
    required String accessToken,
    String? itemId,
  }) async {
    return List<GuestLinkSummary>.from(storedLinks);
  }

  @override
  Future<GuestClaimLogPage> listLinkLogs({
    required String accessToken,
    required String linkId,
    int limit = 25,
    int offset = 0,
  }) async {
    final link = storedLinks.firstWhere((l) => l.linkId == linkId);
    final items = logsByLink[linkId] ?? const <GuestClaimLogItem>[];
    return GuestClaimLogPage(
      link: link,
      items: items,
      total: items.length,
      limit: limit,
      offset: offset,
      hasMore: false,
    );
  }

  @override
  Future<GuestLinkSummary> revokeGuestLink({
    required String accessToken,
    required String linkId,
  }) async {
    lastRevokedLinkId = linkId;
    final idx = storedLinks.indexWhere((l) => l.linkId == linkId);
    final old = storedLinks[idx];
    final updated = GuestLinkSummary(
      linkId: old.linkId,
      itemId: old.itemId,
      namaItem: old.namaItem,
      tipeItem: old.tipeItem,
      accountEmail: old.accountEmail,
      batasUnduhan: old.batasUnduhan,
      jumlahUnduhan: old.jumlahUnduhan,
      remainingClaims: old.remainingClaims,
      isActive: false,
      status: GuestLinkStatus.revoked,
      createdAt: old.createdAt,
      revokedAt: DateTime(2026, 11, 30, 14, 0),
      totalDownloadEvents: old.totalDownloadEvents,
    );
    storedLinks[idx] = updated;
    return updated;
  }
}

DriveFileItem _sampleFile({
  required String name,
  bool isFolder = false,
  bool ownedByMe = true,
}) {
  return DriveFileItem(
    itemId: 'item-1',
    driveId: 'drive-1',
    accountEmail: 'owner@gmail.com',
    fileId: 'g-1',
    name: name,
    mimeType:
        isFolder ? 'application/vnd.google-apps.folder' : 'application/pdf',
    ownedByMe: ownedByMe,
    capabilities: const DriveFileCapabilities(
      canEdit: true,
      canRename: true,
      canDelete: true,
      canTrash: true,
      canMoveItemWithinDrive: true,
      canAddChildren: true,
      canDownload: true,
    ),
  );
}

void main() {
  testWidgets('CreateGuestLinkDialog validates max claims and copies link', (
    tester,
  ) async {
    final api = _FakeGuestLinkApiClient();
    final controller = GuestLinksController(
      apiClient: api,
      accessTokenProvider: () => 'token-owner',
    );

    String? clipboardText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        final args = call.arguments as Map<dynamic, dynamic>;
        clipboardText = args['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => CreateGuestLinkDialog(
                  item: _sampleFile(name: 'Laporan_M7.pdf'),
                  controller: controller,
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('guest_link_max_claims_field')),
      '0',
    );
    await tester.tap(find.byKey(const Key('guest_link_create_submit_button')));
    await tester.pumpAndSettle();
    expect(
      find.text('Masukkan angka batas klaim antara 1 hingga 10.000.'),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const Key('guest_link_max_claims_field')),
      '5',
    );
    await tester.tap(find.byKey(const Key('guest_link_create_submit_button')));
    await tester.pumpAndSettle();

    expect(api.lastCreatedMaxClaims, 5);
    expect(
      find.text(
        'https://pristine-manila-expire.ngrok-free.dev/guest/tok-abc123',
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('guest_link_copy_button')));
    await tester.pumpAndSettle();
    expect(
      clipboardText,
      'https://pristine-manila-expire.ngrok-free.dev/guest/tok-abc123',
    );
    expect(find.byKey(const Key('guest_link_copied_feedback')), findsOneWidget);
  });

  testWidgets(
      'GuestLinksScreen displays statuses, claim history, and revokes active link',
      (tester) async {
    final api = _FakeGuestLinkApiClient();
    api.storedLinks.addAll([
      GuestLinkSummary(
        linkId: 'link-1',
        itemId: 'item-1',
        namaItem: 'Dokumen_Aktif.pdf',
        tipeItem: 'file',
        accountEmail: 'owner@gmail.com',
        batasUnduhan: 3,
        jumlahUnduhan: 1,
        remainingClaims: 2,
        isActive: true,
        status: GuestLinkStatus.active,
        createdAt: DateTime(2026, 11, 30, 10, 0),
        totalDownloadEvents: 2,
      ),
      GuestLinkSummary(
        linkId: 'link-2',
        itemId: 'item-2',
        namaItem: 'Arsip_Habis.zip',
        tipeItem: 'file',
        accountEmail: 'owner@gmail.com',
        batasUnduhan: 2,
        jumlahUnduhan: 2,
        remainingClaims: 0,
        isActive: true,
        status: GuestLinkStatus.exhausted,
        createdAt: DateTime(2026, 11, 30, 9, 0),
        totalDownloadEvents: 2,
      ),
    ]);
    api.logsByLink['link-1'] = [
      GuestClaimLogItem(
        logId: 'log-1',
        linkId: 'link-1',
        namaGuest: 'Siti Aminah',
        claimedAt: DateTime(2026, 11, 30, 10, 5),
        status: 'claimed',
        downloadCount: 2,
        lastDownloadedAt: DateTime(2026, 11, 30, 10, 7),
      ),
    ];

    final controller = GuestLinksController(
      apiClient: api,
      accessTokenProvider: () => 'token-owner',
    );
    await controller.loadLinks();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GuestLinksScreen(controller: controller),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Dokumen_Aktif.pdf'), findsOneWidget);
    expect(find.text('Arsip_Habis.zip'), findsOneWidget);
    expect(find.text('Aktif'), findsOneWidget);
    expect(find.text('Habis'), findsOneWidget);

    await tester.tap(find.byKey(const Key('view_logs_link-1')));
    await tester.pumpAndSettle();
    expect(find.text('Siti Aminah'), findsOneWidget);
    expect(find.text('2x unduh'), findsOneWidget);

    await tester.tap(find.text('Tutup'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('revoke_link_link-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('revoke_guest_link_confirm')));
    await tester.pumpAndSettle();

    expect(api.lastRevokedLinkId, 'link-1');
    expect(find.text('Dicabut'), findsOneWidget);
  });

  testWidgets('FileListRow shows Buat Tautan Guest only for owned files', (
    tester,
  ) async {
    Future<void> pumpRow(DriveFileItem item) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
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
              onCreateGuestLink: () {},
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();
    }

    await pumpRow(_sampleFile(name: 'Owned.pdf', isFolder: false, ownedByMe: true));
    expect(find.text('Buat Tautan Guest'), findsOneWidget);

    await pumpRow(_sampleFile(name: 'Folderku', isFolder: true, ownedByMe: true));
    expect(find.text('Buat Tautan Guest'), findsNothing);

    await pumpRow(_sampleFile(name: 'Shared.pdf', isFolder: false, ownedByMe: false));
    expect(find.text('Buat Tautan Guest'), findsNothing);
  });
}
