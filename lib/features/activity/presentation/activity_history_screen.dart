import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/prototype_widgets.dart';
import '../../connected_drives/presentation/date_time_formatter.dart';
import '../application/activity_controller.dart';
import '../domain/activity_models.dart';

/// Registered-user Activity History screen ("Riwayat Aktivitas", `#layar-15`).
class ActivityHistoryScreen extends StatefulWidget {
  const ActivityHistoryScreen({
    required this.controller,
    super.key,
  });

  final ActivityController controller;

  @override
  State<ActivityHistoryScreen> createState() => _ActivityHistoryScreenState();
}

class _ActivityHistoryScreenState extends State<ActivityHistoryScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.controller.loadActivities();
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        return Column(
          children: [
            PrototypePageHeader(
              title: 'Riwayat Aktivitas',
              subtitle:
                  'Catatan kronologis aktivitas akun drive, pengelolaan file, dan kolaborasi terbaru.',
              actions: [
                Tooltip(
                  message: 'Segarkan',
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.all(10),
                      minimumSize: const Size(38, 38),
                    ),
                    onPressed:
                        ctrl.isLoading ? null : () => ctrl.loadActivities(),
                    child: const Icon(Icons.refresh_rounded, size: 17),
                  ),
                ),
              ],
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(AppSpacing.pagePadding),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 980),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildFilterBar(context, ctrl),
                        const SizedBox(height: 14),
                        _buildBody(context, ctrl),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildFilterBar(BuildContext context, ActivityController ctrl) {
    return Wrap(
      spacing: 8,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            PrototypeFilterPill(
              label: 'Semua',
              selected: ctrl.selectedCategory == null,
              onTap: () => ctrl.setCategoryFilter(null),
            ),
            PrototypeFilterPill(
              label: 'File & Folder',
              selected: ctrl.selectedCategory == 'file',
              onTap: () => ctrl.setCategoryFilter('file'),
            ),
            PrototypeFilterPill(
              label: 'Akun Drive',
              selected: ctrl.selectedCategory == 'drive',
              onTap: () => ctrl.setCategoryFilter('drive'),
            ),
            PrototypeFilterPill(
              label: 'Bagikan',
              selected: ctrl.selectedCategory == 'sharing',
              onTap: () => ctrl.setCategoryFilter('sharing'),
            ),
          ],
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 185,
              child: DropdownButtonFormField<ActivityDateRangeFilter>(
                key: ValueKey<ActivityDateRangeFilter>(ctrl.dateFilter),
                initialValue: ctrl.dateFilter,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Rentang Waktu',
                  isDense: true,
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                ),
                items: <DropdownMenuItem<ActivityDateRangeFilter>>[
                  for (final f in ActivityDateRangeFilter.values)
                    DropdownMenuItem<ActivityDateRangeFilter>(
                      value: f,
                      child: Text(f.label),
                    ),
                ],
                onChanged: (v) {
                  if (v != null) ctrl.setDateFilter(v);
                },
              ),
            ),
            if (ctrl.total > 0) ...[
              const SizedBox(width: 12),
              Text(
                '${ctrl.items.length} / ${ctrl.total}',
                style: TextStyle(
                  fontSize: 12,
                  color: AppColors.textMuted,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildBody(BuildContext context, ActivityController ctrl) {
    if (ctrl.isLoading && ctrl.items.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 72),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 14),
              Text('Memuat riwayat aktivitas...'),
            ],
          ),
        ),
      );
    }

    if (ctrl.errorMessage != null && ctrl.items.isEmpty) {
      return PrototypeEmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Gagal Memuat Riwayat Aktivitas',
        message: ctrl.errorMessage!,
        actionLabel: 'Coba Lagi',
        onAction: () => ctrl.loadActivities(),
      );
    }

    if (ctrl.items.isEmpty) {
      return const PrototypeEmptyState(
        icon: Icons.history_rounded,
        title: 'Belum Ada Aktivitas Tercatat',
        message:
            'Aktivitas unggah, unduh, pengelolaan file, akun drive, dan berbagi akan muncul secara otomatis di sini.',
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(AppRadii.card),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: AppColors.subtleSurface,
                  borderRadius: BorderRadius.vertical(
                    top: Radius.circular(AppRadii.card),
                  ),
                  border: Border(
                    bottom: BorderSide(color: AppColors.divider),
                  ),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 150,
                      child: Text(
                        'Waktu',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 3,
                      child: Text(
                        'Aktivitas',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Text(
                        'User',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Text(
                        'Sumber',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              for (var i = 0; i < ctrl.items.length; i++) ...[
                _ActivityTableRow(item: ctrl.items[i]),
                if (i < ctrl.items.length - 1)
                  Divider(height: 1, color: AppColors.divider),
              ],
            ],
          ),
        ),
        if (ctrl.hasMore) ...[
          const SizedBox(height: 14),
          Center(
            child: OutlinedButton.icon(
              key: const Key('activity_load_more_button'),
              onPressed: ctrl.isLoadingMore ? null : () => ctrl.loadMore(),
              icon: ctrl.isLoadingMore
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.expand_more_rounded),
              label: Text(
                ctrl.isLoadingMore
                    ? 'Memuat lebih banyak...'
                    : 'Muat Lebih Banyak',
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _ActivityTableRow extends StatelessWidget {
  const _ActivityTableRow({required this.item});

  final ActivityLogItem item;

  @override
  Widget build(BuildContext context) {
    final icon = _iconForActivity(item.aktivitas);
    final actorLabel =
        item.isSelfActor ? 'Anda' : 'User: ${item.actorName}';
    final sourceLabel = item.accountEmail ?? item.itemName ?? 'Multi-Drive';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 150,
            child: Row(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: AppColors.primaryLight,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Icon(icon, size: 15, color: AppColors.primary),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    formatIndonesianDateTime(item.activityAt),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 3,
            child: Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.description,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  if (item.safeDetail != null &&
                      item.safeDetail!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      item.safeDetail!,
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              actorLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: AppColors.textBody,
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              sourceLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: AppColors.textMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static IconData _iconForActivity(String aktivitas) {
    return switch (aktivitas) {
      'drive_connected' => Icons.cloud_done_outlined,
      'drive_disconnected' => Icons.cloud_off_outlined,
      'drive_reauthorized' => Icons.verified_user_outlined,
      'file_uploaded' => Icons.upload_file_rounded,
      'file_downloaded' => Icons.download_rounded,
      'folder_created' => Icons.create_new_folder_outlined,
      'item_renamed' => Icons.edit_outlined,
      'item_moved' => Icons.drive_file_move_outlined,
      'item_trashed' => Icons.delete_outline_rounded,
      'item_restored' => Icons.restore_from_trash_rounded,
      'item_deleted_permanently' => Icons.delete_forever_outlined,
      'trash_emptied' => Icons.delete_sweep_outlined,
      'item_shared' ||
      'collaborator_invited' ||
      'permission_changed' =>
        Icons.share_outlined,
      'invitation_accepted' => Icons.how_to_reg_outlined,
      'invitation_rejected' ||
      'collaborator_removed' ||
      'share_revoked' =>
        Icons.person_off_outlined,
      'sharing_status_changed' => Icons.lock_outline_rounded,
      _ => Icons.history_rounded,
    };
  }
}
