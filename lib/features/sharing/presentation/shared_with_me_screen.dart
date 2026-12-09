import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/file_formatters.dart';
import '../../../core/widgets/prototype_widgets.dart';
import '../../connected_drives/presentation/date_time_formatter.dart';
import '../../file_explorer/domain/drive_file_item.dart';
import '../../file_explorer/presentation/widgets/breadcrumb_bar.dart';
import '../../file_explorer/presentation/widgets/file_list_row.dart';
import '../../file_explorer/presentation/widgets/file_operation_dialogs.dart';
import '../../file_explorer/presentation/widgets/transfer_progress_banner.dart';
import '../application/sharing_controller.dart';
import '../domain/sharing_models.dart';

/// Collaborator workspace "Dibagikan kepada Saya" (`#layar-14`).
class SharedWithMeScreen extends StatefulWidget {
  const SharedWithMeScreen({
    required this.controller,
    this.onOpenInvitations,
    super.key,
  });

  final SharingController controller;
  final VoidCallback? onOpenInvitations;

  @override
  State<SharedWithMeScreen> createState() => _SharedWithMeScreenState();
}

class _SharedWithMeScreenState extends State<SharedWithMeScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.controller.loadSharedWithMe();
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
              title: 'Dibagikan kepada Saya',
              subtitle:
                  'Akses file dan folder yang dibagikan Owner kepada Anda sesuai izin yang diberikan.',
              actions: [
                Tooltip(
                  message: 'Segarkan',
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.all(10),
                      minimumSize: const Size(38, 38),
                    ),
                    onPressed: ctrl.isLoadingShared
                        ? null
                        : () => ctrl.refreshCurrentSharedView(),
                    child: const Icon(Icons.refresh_rounded, size: 17),
                  ),
                ),
                if (ctrl.isInsideSharedFolder)
                  FilledButton.icon(
                    key: const Key('shared_upload_button'),
                    onPressed: ctrl.canUploadInCurrentSharedFolder
                        ? () => ctrl.pickAndUploadToSharedFolder()
                        : null,
                    icon: const Icon(Icons.upload_file_rounded, size: 17),
                    label: const Text('Upload'),
                  ),
              ],
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(AppSpacing.pagePadding),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1020),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (ctrl.isInsideSharedFolder) ...[
                          BreadcrumbBar(
                            rootLabel: 'Dibagikan kepada Saya',
                            breadcrumbs: ctrl.sharedBreadcrumbs,
                            isSearching: false,
                            searchQuery: '',
                            onNavigateRoot: () => ctrl.navigateSharedRoot(),
                            onNavigateUp: () => ctrl.navigateSharedUp(),
                            onNavigateCrumb: (index) =>
                                ctrl.navigateSharedBreadcrumb(index),
                            onClearSearch: () {},
                          ),
                          const SizedBox(height: 12),
                        ],
                        if (ctrl.activeTransfer != null) ...[
                          TransferProgressBanner(
                            transfer: ctrl.activeTransfer!,
                            onCancel: ctrl.cancelActiveTransfer,
                          ),
                          const SizedBox(height: 12),
                        ],
                        if (ctrl.feedbackBanner != null) ...[
                          _SharedBanner(
                            banner: ctrl.feedbackBanner!,
                            onDismiss: ctrl.dismissFeedbackBanner,
                          ),
                          const SizedBox(height: 12),
                        ],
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

  Widget _buildBody(BuildContext context, SharingController ctrl) {
    final pendingInvites = ctrl.invitations
        .where((i) => i.isActionablePending)
        .toList(growable: false);

    if (ctrl.isLoadingShared) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 72),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 14),
              Text('Memuat item yang dibagikan...'),
            ],
          ),
        ),
      );
    }

    if (ctrl.accessRevoked) {
      return PrototypeEmptyState(
        icon: Icons.lock_person_outlined,
        title: 'Akses Telah Dicabut',
        message: ctrl.sharedError ??
            'Owner telah mencabut akses Anda atau menjadikan item ini Privat.',
        actionLabel: 'Kembali ke Daftar Dibagikan',
        onAction: () => ctrl.loadSharedWithMe(),
      );
    }

    if (ctrl.sharedError != null &&
        ((!ctrl.isInsideSharedFolder && ctrl.sharedItems.isEmpty) ||
            (ctrl.isInsideSharedFolder && ctrl.folderChildren.isEmpty))) {
      return PrototypeEmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Gagal Memuat Item Bersama',
        message: ctrl.sharedError!,
        actionLabel: 'Coba Lagi',
        onAction: () => ctrl.refreshCurrentSharedView(),
      );
    }

    if (!ctrl.isInsideSharedFolder) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (pendingInvites.isNotEmpty) ...[
            Text(
              'Undangan (${pendingInvites.length})',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            for (final inv in pendingInvites) ...[
              _InlinePendingInvitationCard(
                invitation: inv,
                isResponding: ctrl.respondingMemberId == inv.memberId,
                onAccept: () => ctrl.acceptInvitation(inv.memberId),
                onReject: () => ctrl.rejectInvitation(inv.memberId),
              ),
              const SizedBox(height: 10),
            ],
            const SizedBox(height: 8),
          ],
          if (ctrl.sharedItems.isEmpty)
            PrototypeEmptyState(
              icon: Icons.people_outline_rounded,
              title: 'Belum Ada Item yang Dibagikan kepada Anda',
              message:
                  'Item yang dibagikan oleh pengguna lain dan sudah Anda terima akan muncul di sini.',
              actionLabel:
                  widget.onOpenInvitations != null ? 'Lihat Undangan' : null,
              onAction: widget.onOpenInvitations,
            )
          else ...[
            Text(
              'Folder & file yang dibagikan',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            for (final shared in ctrl.sharedItems) ...[
              _SharedRootCard(
                item: shared,
                isBusy: ctrl.activeTransfer != null,
                onOpenFolder:
                    shared.isFolder ? () => ctrl.openSharedRoot(shared) : null,
                onDownload: !shared.isFolder
                    ? () => _handleDownload(context, shared.toDriveFileItem())
                    : null,
              ),
              const SizedBox(height: 8),
            ],
            const SizedBox(height: 8),
            const PrototypeInfoBox(
              text:
                  'Tombol hapus hanya muncul jika Owner memberi izin hapus pada folder.',
              icon: Icons.info_outline_rounded,
              tone: PrototypePillTone.neutral,
            ),
          ],
        ],
      );
    }

    if (ctrl.folderChildren.isEmpty) {
      return PrototypeEmptyState(
        icon: Icons.folder_open_outlined,
        title: 'Folder Bersama Ini Kosong',
        message: ctrl.canUploadInCurrentSharedFolder
            ? 'Belum ada file di folder ini. Anda memiliki izin untuk mengunggah file.'
            : 'Belum ada file atau subfolder di dalam folder bersama ini.',
        actionLabel: ctrl.canUploadInCurrentSharedFolder ? 'Upload File' : null,
        onAction: ctrl.canUploadInCurrentSharedFolder
            ? () => ctrl.pickAndUploadToSharedFolder()
            : null,
      );
    }

    final busy = ctrl.isMutatingShared || ctrl.activeTransfer != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final child in ctrl.folderChildren) ...[
          FileListRow(
            key: ValueKey<String>('shared-child-${child.compositeId}'),
            item: child,
            isSearchResult: false,
            isBusy: busy,
            onOpen: () => ctrl.openSharedSubfolder(child),
            onOpenContainingFolder: () {},
            onDownload: () => _handleDownload(context, child),
            onRename: () {},
            onMove: () {},
            onTrash: () => _handleDeleteChild(context, child),
          ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  Future<void> _handleDownload(BuildContext context, DriveFileItem item) async {
    if (item.isGoogleWorkspaceDocument) {
      final format = await ExportFormatDialog.show(context, item);
      if (format == null) return;
      await widget.controller.downloadSharedItem(item, exportFormat: format);
      return;
    }
    await widget.controller.downloadSharedItem(item);
  }

  Future<void> _handleDeleteChild(
    BuildContext context,
    DriveFileItem item,
  ) async {
    final confirmed = await TrashItemDialog.show(context, item);
    if (confirmed) {
      await widget.controller.deleteSharedChildItem(item);
    }
  }
}

class _InlinePendingInvitationCard extends StatelessWidget {
  const _InlinePendingInvitationCard({
    required this.invitation,
    required this.isResponding,
    required this.onAccept,
    required this.onReject,
  });

  final ReceivedInvitation invitation;
  final bool isResponding;
  final VoidCallback onAccept;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    return PrototypeCard(
      borderColor: AppColors.primary,
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          PrototypeFileIconTile(isFolder: invitation.isFolder, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  invitation.namaItem,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Dari: ${invitation.ownerName} (Owner)',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final perm in invitation.permissions)
                      PrototypeStatusPill(
                        label: perm.label,
                        tone: PrototypePillTone.neutral,
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton(
                onPressed: isResponding ? null : onReject,
                child: const Text('Tolak'),
              ),
              FilledButton(
                onPressed: isResponding ? null : onAccept,
                child: Text(isResponding ? 'Memproses...' : 'Terima'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SharedRootCard extends StatelessWidget {
  const _SharedRootCard({
    required this.item,
    required this.isBusy,
    this.onOpenFolder,
    this.onDownload,
  });

  final SharedWithMeItem item;
  final bool isBusy;
  final VoidCallback? onOpenFolder;
  final VoidCallback? onDownload;

  @override
  Widget build(BuildContext context) {
    final driveItem = item.toDriveFileItem();

    return PrototypeCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          PrototypeFileIconTile(isFolder: item.isFolder, size: 36),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      item.namaItem,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    PrototypeStatusPill(
                      label: SharePermission.formatSummary(item.permissions),
                      tone: PrototypePillTone.info,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    Text(
                      driveItem.typeLabel,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    if (!item.isFolder)
                      Text(
                        FileFormatters.formatSize(item.ukuranFile),
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                    Text(
                      'Owner: ${item.ownerName} (${item.ownerEmail})',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    Text(
                      'Akun asal: ${item.accountEmail}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    Text(
                      'Dibagikan: ${formatIndonesianDateTime(item.sharedAt)}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          if (item.isFolder)
            OutlinedButton.icon(
              onPressed: isBusy ? null : onOpenFolder,
              icon: const Icon(Icons.folder_open_rounded, size: 16),
              label: const Text('Buka'),
            )
          else if (driveItem.isDownloadableOrExportable)
            OutlinedButton.icon(
              onPressed: isBusy ? null : onDownload,
              icon: const Icon(Icons.download_rounded, size: 16),
              label: Text(
                driveItem.isGoogleWorkspaceDocument ? 'Ekspor' : 'Unduh',
              ),
            ),
        ],
      ),
    );
  }
}

class _SharedBanner extends StatelessWidget {
  const _SharedBanner({required this.banner, required this.onDismiss});

  final SharingBanner banner;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final isError = banner.isError;
    return PrototypeInfoBox(
      text: banner.message,
      icon: isError
          ? Icons.error_outline_rounded
          : Icons.check_circle_outline_rounded,
      tone: isError ? PrototypePillTone.danger : PrototypePillTone.info,
      trailing: IconButton(
        onPressed: onDismiss,
        icon: const Icon(Icons.close_rounded, size: 17),
      ),
    );
  }
}
