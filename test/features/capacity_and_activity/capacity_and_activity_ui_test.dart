import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multidrive/features/activity/application/activity_controller.dart';
import 'package:multidrive/features/activity/domain/activity_api_client.dart';
import 'package:multidrive/features/activity/domain/activity_models.dart';
import 'package:multidrive/features/activity/presentation/activity_history_screen.dart';
import 'package:multidrive/features/capacity/application/capacity_controller.dart';
import 'package:multidrive/features/capacity/domain/capacity_api_client.dart';
import 'package:multidrive/features/capacity/domain/capacity_models.dart';
import 'package:multidrive/features/capacity/presentation/capacity_dashboard_screen.dart';

class _FakeCapacityApiClient implements CapacityApiClient {
  bool refreshAllCalled = false;
  String? refreshedDriveId;

  @override
  Future<CapacityDashboardData> getCapacityDashboard({
    required String accessToken,
    bool refresh = false,
  }) async {
    if (refresh) refreshAllCalled = true;
    return CapacityDashboardData(
      staleAfterSeconds: 900,
      generatedAt: DateTime.utc(2026, 11, 30, 12, 0),
      summary: const CapacityInformationalSummary(
        totalDrives: 2,
        drivesWithKnownQuota: 1,
        sumKnownTotalBytes: 15000000000,
        sumKnownUsedBytes: 5000000000,
        sumKnownAvailableBytes: 10000000000,
        disclaimer:
            'Ringkasan ini hanya penjumlahan informasional dari kuota masing-masing akun yang diketahui.',
      ),
      drives: <DriveCapacityItem>[
        DriveCapacityItem(
          driveId: 'drive-1',
          provider: 'google_drive',
          providerLabel: 'Google Drive',
          accountEmail: 'personal@gmail.com',
          connectionStatus: 'connected',
          quotaStatus:
              refresh ? DriveQuotaStatus.fresh : DriveQuotaStatus.stale,
          isStale: !refresh,
          totalBytes: 15000000000,
          usedBytes: 5000000000,
          availableBytes: 10000000000,
          usagePercent: 33.3,
          quotaRefreshedAt: DateTime.utc(2026, 11, 30, 11, 0),
        ),
        const DriveCapacityItem(
          driveId: 'drive-2',
          provider: 'google_drive',
          providerLabel: 'Google Drive',
          accountEmail: 'unknown@univ.ac.id',
          connectionStatus: 'connected',
          quotaStatus: DriveQuotaStatus.unavailable,
          isStale: false,
        ),
      ],
    );
  }

  @override
  Future<DriveCapacityItem> refreshDriveCapacity({
    required String accessToken,
    required String driveId,
  }) async {
    refreshedDriveId = driveId;
    return DriveCapacityItem(
      driveId: driveId,
      provider: 'google_drive',
      providerLabel: 'Google Drive',
      accountEmail: 'personal@gmail.com',
      connectionStatus: 'connected',
      quotaStatus: DriveQuotaStatus.fresh,
      isStale: false,
      totalBytes: 15000000000,
      usedBytes: 5000000000,
      availableBytes: 10000000000,
      usagePercent: 33.3,
      quotaRefreshedAt: DateTime.utc(2026, 11, 30, 12, 0),
    );
  }
}

class _FakeActivityApiClient implements ActivityApiClient {
  int lastOffset = 0;

  @override
  Future<ActivityPageResult> listActivities({
    required String accessToken,
    int limit = 25,
    int offset = 0,
    String? activityType,
    String? category,
    DateTime? dateFrom,
    DateTime? dateTo,
  }) async {
    lastOffset = offset;
    if (offset == 0) {
      return ActivityPageResult(
        total: 2,
        limit: limit,
        offset: 0,
        hasMore: true,
        items: <ActivityLogItem>[
          ActivityLogItem(
            activityId: 'act-1',
            aktivitas: 'file_uploaded',
            category: 'file',
            description: 'Anda mengunggah file "Laporan.pdf"',
            actorUserId: 'u-1',
            actorName: 'Agung',
            isSelfActor: true,
            itemName: 'Laporan.pdf',
            itemType: 'file',
            accountEmail: 'personal@gmail.com',
            activityAt: DateTime.utc(2026, 11, 30, 12, 0),
          ),
        ],
      );
    }
    return ActivityPageResult(
      total: 2,
      limit: limit,
      offset: offset,
      hasMore: false,
      items: <ActivityLogItem>[
        ActivityLogItem(
          activityId: 'act-2',
          aktivitas: 'item_shared',
          category: 'sharing',
          description: 'Johannes membagikan file "Presentasi.pptx"',
          actorUserId: 'u-2',
          actorName: 'Johannes',
          isSelfActor: false,
          itemName: 'Presentasi.pptx',
          itemType: 'file',
          accountEmail: 'campus@univ.ac.id',
          activityAt: DateTime.utc(2026, 11, 30, 11, 30),
        ),
      ],
    );
  }
}

void main() {
  testWidgets(
      'CapacityDashboardScreen shows separate accounts, unavailable state, disclaimer, and refresh',
      (tester) async {
    final api = _FakeCapacityApiClient();
    final ctrl = CapacityController(
      apiClient: api,
      accessTokenProvider: () => 'tok-1',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CapacityDashboardScreen(controller: ctrl),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Google Drive — personal@gmail.com'), findsOneWidget);
    expect(find.text('Google Drive — unknown@univ.ac.id'), findsOneWidget);
    expect(find.text('Perlu Disegarkan'), findsOneWidget);
    expect(find.text('Tidak Tersedia'), findsOneWidget);
    expect(
      find.textContaining('Ringkasan Kuota Terpisah (Informasional)'),
      findsOneWidget,
    );
    expect(
      find.textContaining('tidak menampilkan kuota yang tidak diketahui sebagai 0'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('capacity_refresh_all_button')));
    await tester.pumpAndSettle();

    expect(api.refreshAllCalled, isTrue);
    expect(find.text('Terbaru'), findsOneWidget);
  });

  testWidgets(
      'ActivityHistoryScreen renders Indonesian descriptions and supports Muat Lebih Banyak pagination',
      (tester) async {
    final api = _FakeActivityApiClient();
    final ctrl = ActivityController(
      apiClient: api,
      accessTokenProvider: () => 'tok-1',
      pageSize: 1,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ActivityHistoryScreen(controller: ctrl),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Anda mengunggah file "Laporan.pdf"'), findsOneWidget);
    expect(find.text('file_uploaded'), findsNothing);

    await tester.ensureVisible(
      find.byKey(const Key('activity_load_more_button')),
    );
    await tester.tap(find.byKey(const Key('activity_load_more_button')));
    await tester.pumpAndSettle();

    expect(api.lastOffset, equals(1));
    expect(
      find.text('Johannes membagikan file "Presentasi.pptx"'),
      findsOneWidget,
    );
    expect(find.text('User: Johannes'), findsOneWidget);
  });
}
