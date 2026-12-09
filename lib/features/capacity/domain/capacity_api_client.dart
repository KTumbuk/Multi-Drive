import 'capacity_models.dart';

/// Contract for per-drive Storage Capacity Dashboard backend endpoints.
abstract interface class CapacityApiClient {
  Future<CapacityDashboardData> getCapacityDashboard({
    required String accessToken,
    bool refresh = false,
  });

  Future<DriveCapacityItem> refreshDriveCapacity({
    required String accessToken,
    required String driveId,
  });
}
