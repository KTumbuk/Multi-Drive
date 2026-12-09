import 'activity_models.dart';

/// Contract for Multi Drive backend Activity History APIs.
abstract interface class ActivityApiClient {
  Future<ActivityPageResult> listActivities({
    required String accessToken,
    int limit = 25,
    int offset = 0,
    String? activityType,
    String? category,
    DateTime? dateFrom,
    DateTime? dateTo,
  });
}
