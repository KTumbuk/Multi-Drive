import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/file_formatters.dart';
import '../../../core/widgets/prototype_widgets.dart';
import '../../connected_drives/application/drive_accounts_controller.dart';
import '../../connected_drives/domain/drive_account.dart';
import '../../connected_drives/presentation/date_time_formatter.dart';
import '../../file_explorer/domain/drive_file_item.dart';
import '../application/trash_controller.dart';

/// Trash ("Sampah") management screen for viewing, restoring, and permanently deleting items.
class TrashScreen extends StatefulWidget {
  const TrashScreen({
    required this.controller,
    this.onOpenAccountsScreen,
    super.key,
  });

  final TrashController controller;
  final VoidCallback? onOpenAccountsScreen;

  @override
  State<TrashScreen> createState() => _TrashScreenState();
}

class _TrashScreenState extends State<TrashScreen> {
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.controller.ensureLoaded();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _confirmAndDeletePermanently(DriveFileItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final kind = item.isFolder ? 'folder' : 'file';
        return AlertDialog(
          title: const Text('Hapus permanen?'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Text(
              'Anda akan menghapus $kind "${item.name}" (${item.accountEmail}) secara permanen.\n\n'
              'Tindakan ini tidak dapat dibatalkan dan item tidak dapat dipulihkan lagi.',
            ),
          ),
          actions: [
            TextButton(
              key: const Key('trash_delete_cancel_button'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Batal'),
            ),
            FilledButton(
              key: const Key('trash_delete_confirm_button'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.danger,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Hapus Permanen'),
            ),
          ],
        );
      },
    );

    if (confirmed == true && mounted) {
      await widget.controller.deleteItemPermanently(item);
    }
  }

  Future<void> _confirmAndEmptyTrash(TrashController ctrl) async {
    final target = ctrl.selectedAccount;
    final scopeLabel = target != null
        ? 'akun ${target.accountEmail}'
        : 'semua akun Google Drive terhubung';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Kosongkan Sampah?'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Text(
              'Semua file dan folder di Sampah pada $scopeLabel akan dihapus secara permanen.\n\n'
              'Tindakan ini tidak dapat dibatalkan dan seluruh item di Sampah tidak dapat dipulihkan lagi.',
            ),
          ),
          actions: [
            TextButton(
              key: const Key('empty_trash_cancel_button'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Batal'),
            ),
            FilledButton(
              key: const Key('empty_trash_confirm_button'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.danger,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Kosongkan Sampah'),
            ),
          ],
        );
      },
    );

    if (confirmed == true && mounted) {
      await ctrl.emptyTrash();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final canEmpty =
            !ctrl.isLoading && !ctrl.isMutating && ctrl.items.isNotEmpty;
        return Column(
          children: [
            PrototypePageHeader(
              title: 'Sampah',
              subtitle:
                  'Lihat file dan folder yang dihapus, pulihkan ke Drive, atau hapus secara permanen.',
              actions: [
                Tooltip(
                  message: 'Segarkan',
                  child: OutlinedButton(
                    key: const Key('trash_refresh_button'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.all(10),
                      minimumSize: const Size(38, 38),
                    ),
                    onPressed: ctrl.isLoading || ctrl.isMutating
                        ? null
                        : () => ctrl.loadTrash(resetPagination: true),
                    child: const Icon(Icons.refresh_rounded, size: 17),
                  ),
                ),
                OutlinedButton.icon(
                  key: const Key('empty_trash_button'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor:
                        canEmpty ? AppColors.dangerDark : AppColors.textMuted,
                    side: BorderSide(
                      color: canEmpty
                          ? AppColors.dangerStrongBorder
                          : AppColors.border,
                    ),
                  ),
                  onPressed:
                      canEmpty ? () => _confirmAndEmptyTrash(ctrl) : null,
                  icon: const Icon(Icons.delete_forever_outlined, size: 17),
                  label: const Text('Kosongkan Sampah'),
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
                        _buildInfoBanner(),
                        if (ctrl.feedbackBanner != null) ...[
                          const SizedBox(height: 12),
                          _TrashFeedbackBanner(
                            banner: ctrl.feedbackBanner!,
                            onDismiss: ctrl.dismissFeedbackBanner,
                          ),
                        ],
                        if (ctrl.accountFailures.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          _AccountFailuresCard(ctrl: ctrl),
                        ],
                        const SizedBox(height: 12),
                        _buildToolbar(context, ctrl),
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

  Widget _buildInfoBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.primarySoftTint,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.pillBlueBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 17,
            color: AppColors.primaryHover,
          ),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Item di Sampah Google Drive akan dihapus otomatis setelah 30 hari. '
              'Anda dapat memulihkan atau menghapusnya secara permanen kapan saja.',
              style: TextStyle(
                fontSize: 12.5,
                color: AppColors.textBody,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar(BuildContext context, TrashController ctrl) {
    final accounts = ctrl.accounts;
    final selectedDriveId = ctrl.selectedDriveId;
    final hasSelected = selectedDriveId != null &&
        accounts.any((a) => a.driveId == selectedDriveId);

    return PrototypeCard(
      padding: const EdgeInsets.all(12),
      child: Wrap(
        spacing: 12,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 240,
                child: DropdownButtonFormField<String?>(
                  key: ValueKey<String?>(hasSelected ? selectedDriveId : null),
                  initialValue: hasSelected ? selectedDriveId : null,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Filter Akun',
                    isDense: true,
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  ),
                  items: <DropdownMenuItem<String?>>[
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Semua Akun'),
                    ),
                    for (final acc in accounts)
                      DropdownMenuItem<String?>(
                        value: acc.driveId,
                        child: Text(
                          acc.accountEmail,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: ctrl.isLoading || ctrl.isMutating
                      ? null
                      : (v) => ctrl.selectAccountFilter(v),
                ),
              ),
              SizedBox(
                width: 260,
                child: TextField(
                  controller: _searchController,
                  enabled: !ctrl.isLoading && !ctrl.isMutating,
                  decoration: InputDecoration(
                    hintText: 'Cari di sampah...',
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    suffixIcon: ctrl.searchQuery.isNotEmpty
                        ? IconButton(
                            tooltip: 'Hapus pencarian',
                            icon: const Icon(Icons.close_rounded, size: 16),
                            onPressed: () {
                              _searchController.clear();
                              ctrl.clearSearch();
                            },
                          )
                        : null,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  ),
                  onSubmitted: (value) => ctrl.search(value),
                ),
              ),
              FilledButton.tonal(
                onPressed: ctrl.isLoading || ctrl.isMutating
                    ? null
                    : () => ctrl.search(_searchController.text),
                child: const Text('Cari'),
              ),
            ],
          ),
          Text(
            '${ctrl.items.length} item di sampah',
            style: TextStyle(
              fontSize: 12,
              color: AppColors.textMuted,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, TrashController ctrl) {
    if (ctrl.isLoading && ctrl.items.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: 72),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 14),
              Text(
                'Memuat daftar sampah...',
                style: TextStyle(color: AppColors.textMuted),
              ),
            ],
          ),
        ),
      );
    }

    if (ctrl.errorMessage != null && ctrl.items.isEmpty) {
      return PrototypeCard(
        borderColor: AppColors.dangerBorder,
        child: Column(
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: 40,
              color: AppColors.danger,
            ),
            const SizedBox(height: 10),
            Text(
              ctrl.errorMessage!,
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textBody),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => ctrl.loadTrash(resetPagination: true),
              child: const Text('Coba Lagi'),
            ),
          ],
        ),
      );
    }

    if (ctrl.items.isEmpty) {
      if (ctrl.accounts.isEmpty) {
        return PrototypeEmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Belum ada akun cloud terhubung',
          message:
              'Hubungkan akun Google Drive terlebih dahulu untuk melihat dan mengelola item di Sampah.',
          actionLabel:
              widget.onOpenAccountsScreen != null ? 'Buka Akun Drive' : null,
          onAction: widget.onOpenAccountsScreen,
        );
      }
      if (ctrl.searchQuery.isNotEmpty) {
        return PrototypeEmptyState(
          icon: Icons.search_off_rounded,
          title: 'Tidak ada item yang cocok',
          message:
              'Tidak ditemukan file atau folder di Sampah dengan kata kunci "${ctrl.searchQuery}".',
          actionLabel: 'Hapus Pencarian',
          onAction: () {
            _searchController.clear();
            ctrl.clearSearch();
          },
        );
      }
      return const PrototypeEmptyState(
        icon: Icons.delete_outline_rounded,
        title: 'Sampah kosong',
        message:
            'File atau folder yang Anda hapus dari Google Drive akan muncul di sini sebelum dihapus permanen.',
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (int i = 0; i < ctrl.items.length; i++) ...[
          _TrashItemRow(
            item: ctrl.items[i],
            isBusy: ctrl.isMutating,
            onRestore: () => ctrl.restoreItem(ctrl.items[i]),
            onDeletePermanently: () =>
                _confirmAndDeletePermanently(ctrl.items[i]),
          ),
          if (i != ctrl.items.length - 1) const SizedBox(height: 8),
        ],
        if (ctrl.hasMore) ...[
          const SizedBox(height: 14),
          Center(
            child: OutlinedButton(
              onPressed: ctrl.isLoadingMore || ctrl.isMutating
                  ? null
                  : () => ctrl.loadMore(),
              child: ctrl.isLoadingMore
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Muat Lebih Banyak'),
            ),
          ),
        ],
      ],
    );
  }
}

class _TrashItemRow extends StatelessWidget {
  const _TrashItemRow({
    required this.item,
    required this.isBusy,
    required this.onRestore,
    required this.onDeletePermanently,
  });

  final DriveFileItem item;
  final bool isBusy;
  final VoidCallback onRestore;
  final VoidCallback onDeletePermanently;

  @override
  Widget build(BuildContext context) {
    final deletedAt = item.trashedTime ?? item.modifiedTime;

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.border),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          PrototypeFileIconTile(isFolder: item.isFolder),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight:
                        item.isFolder ? FontWeight.w600 : FontWeight.w500,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      item.typeLabel,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    if (!item.isFolder)
                      Text(
                        FileFormatters.formatSize(item.sizeBytes),
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                    if (deletedAt != null)
                      Text(
                        'Dihapus: ${formatIndonesianDateTime(deletedAt)}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                    _InfoChip(
                      icon: switch (item.provider) {
                        DriveProvider.googleDrive => Icons.add_to_drive_rounded,
                        DriveProvider.oneDrive => Icons.cloud_queue_rounded,
                        DriveProvider.dropbox => Icons.inventory_2_outlined,
                      },
                      label: item.provider.displayName,
                      background: AppColors.primaryLight,
                      foreground: AppColors.primaryHover,
                    ),
                    _InfoChip(
                      icon: Icons.alternate_email_rounded,
                      label: item.accountEmail,
                      background: AppColors.mutedSurface,
                      foreground: AppColors.textBody,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          OutlinedButton.icon(
            key: Key('trash_restore_${item.compositeId}'),
            onPressed: isBusy ? null : onRestore,
            icon: const Icon(Icons.restore_from_trash_rounded, size: 16),
            label: const Text('Pulihkan'),
          ),
          const SizedBox(width: 6),
          Tooltip(
            message: 'Hapus Permanen',
            child: OutlinedButton(
              key: Key('trash_delete_forever_${item.compositeId}'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.dangerDark,
                side: BorderSide(color: AppColors.dangerStrongBorder),
                padding: const EdgeInsets.all(10),
                minimumSize: const Size(38, 38),
              ),
              onPressed: isBusy ? null : onDeletePermanently,
              child: const Icon(Icons.delete_forever_outlined, size: 17),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({
    required this.icon,
    required this.label,
    required this.background,
    required this.foreground,
  });

  final IconData icon;
  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: foreground),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 210),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: foreground,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TrashFeedbackBanner extends StatelessWidget {
  const _TrashFeedbackBanner({
    required this.banner,
    required this.onDismiss,
  });

  final UiFeedbackBanner banner;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final (Color bg, Color border, Color fg, IconData icon) =
        switch (banner.kind) {
      FeedbackBannerKind.success => (
          AppColors.successBg,
          AppColors.successBorder,
          AppColors.successDark,
          Icons.check_circle_outline_rounded,
        ),
      FeedbackBannerKind.warning => (
          AppColors.warningBg,
          AppColors.warningBorder,
          AppColors.warningText,
          Icons.warning_amber_rounded,
        ),
      FeedbackBannerKind.error => (
          AppColors.dangerSoftBg,
          AppColors.dangerBorder,
          AppColors.dangerDark,
          Icons.error_outline_rounded,
        ),
      FeedbackBannerKind.info => (
          AppColors.primarySoftTint,
          AppColors.pillBlueBorder,
          AppColors.primaryHover,
          Icons.info_outline_rounded,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: fg),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              banner.message,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: fg,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Tutup',
            visualDensity: VisualDensity.compact,
            onPressed: onDismiss,
            icon: Icon(Icons.close_rounded, size: 16, color: fg),
          ),
        ],
      ),
    );
  }
}

class _AccountFailuresCard extends StatelessWidget {
  const _AccountFailuresCard({required this.ctrl});

  final TrashController ctrl;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.warningBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: 17,
                color: AppColors.warningText,
              ),
              SizedBox(width: 8),
              Text(
                'Informasi Akun Drive',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.warningText,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final failure in ctrl.accountFailures)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '• ${failure.accountEmail}: ${failure.message}',
                style: TextStyle(
                  fontSize: 12,
                  color: AppColors.warningText,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
