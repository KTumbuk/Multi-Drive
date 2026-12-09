/// Safe activity history item returned by `GET /api/v1/activities`.
final class ActivityLogItem {
  const ActivityLogItem({
    required this.activityId,
    required this.aktivitas,
    required this.category,
    required this.description,
    required this.actorUserId,
    required this.actorName,
    required this.isSelfActor,
    this.itemId,
    this.itemName,
    this.itemType,
    this.accountEmail,
    required this.activityAt,
    this.safeDetail,
  });

  final String activityId;
  final String aktivitas;
  final String category;
  final String description;
  final String actorUserId;
  final String actorName;
  final bool isSelfActor;
  final String? itemId;
  final String? itemName;
  final String? itemType;
  final String? accountEmail;
  final DateTime activityAt;
  final String? safeDetail;

  factory ActivityLogItem.fromJson(Map<String, dynamic> json) {
    return ActivityLogItem(
      activityId: json['activity_id'].toString(),
      aktivitas: json['aktivitas']?.toString() ?? '',
      category: json['category']?.toString() ?? 'file',
      description: json['description']?.toString() ?? '',
      actorUserId: json['actor_user_id'].toString(),
      actorName: json['actor_name']?.toString() ?? '',
      isSelfActor: json['is_self_actor'] == true,
      itemId: json['item_id']?.toString(),
      itemName: json['item_name']?.toString(),
      itemType: json['item_type']?.toString(),
      accountEmail: json['account_email']?.toString(),
      activityAt: DateTime.parse(json['activity_at'].toString()).toUtc(),
      safeDetail: json['safe_detail']?.toString(),
    );
  }
}

final class ActivityPageResult {
  const ActivityPageResult({
    required this.items,
    required this.total,
    required this.limit,
    required this.offset,
    required this.hasMore,
  });

  final List<ActivityLogItem> items;
  final int total;
  final int limit;
  final int offset;
  final bool hasMore;

  factory ActivityPageResult.fromJson(Map<String, dynamic> json) {
    final raw = json['items'] as List<dynamic>? ?? const <dynamic>[];
    return ActivityPageResult(
      items: raw
          .whereType<Map<String, dynamic>>()
          .map(ActivityLogItem.fromJson)
          .toList(growable: false),
      total: (json['total'] as num?)?.toInt() ?? 0,
      limit: (json['limit'] as num?)?.toInt() ?? 25,
      offset: (json['offset'] as num?)?.toInt() ?? 0,
      hasMore: json['has_more'] == true,
    );
  }
}

enum ActivityDateRangeFilter {
  all('Semua Waktu', null),
  today('Hari Ini', Duration(hours: 24)),
  last7Days('7 Hari Terakhir', Duration(days: 7)),
  last30Days('30 Hari Terakhir', Duration(days: 30));

  const ActivityDateRangeFilter(this.label, this.window);

  final String label;
  final Duration? window;
}
