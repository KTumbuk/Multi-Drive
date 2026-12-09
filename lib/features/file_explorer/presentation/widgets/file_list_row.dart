import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/file_formatters.dart';
import '../../../../core/widgets/prototype_widgets.dart';
import '../../../connected_drives/domain/drive_account.dart';
import '../../../connected_drives/presentation/date_time_formatter.dart';
import '../../domain/drive_file_item.dart';

/// Menu action identifiers for a file or folder row.
enum FileRowAction {
  open,
  openContainingFolder,
  download,
  accessDrawer,
  share,
  guestLink,
  manageAccess,
  makePrivate,
  viewCollaborators,
  rename,
  move,
  trash,
}

/// Desktop file/folder row matching prototype `#layar-3` / `#layar-10`.
class FileListRow extends StatelessWidget {
  const FileListRow({
    required this.item,
    required this.isSearchResult,
    required this.isBusy,
    required this.onOpen,
    required this.onOpenContainingFolder,
    required this.onDownload,
    required this.onRename,
    required this.onMove,
    required this.onTrash,
    this.isSelected = false,
    this.onOpenAccessDrawer,
    this.onShare,
    this.onCreateGuestLink,
    this.onManageAccess,
    this.onMakePrivate,
    this.onViewCollaborators,
    super.key,
  });

  final DriveFileItem item;
  final bool isSearchResult;
  final bool isBusy;
  final bool isSelected;
  final VoidCallback onOpen;
  final VoidCallback onOpenContainingFolder;
  final VoidCallback onDownload;
  final VoidCallback onRename;
  final VoidCallback onMove;
  final VoidCallback onTrash;
  final VoidCallback? onOpenAccessDrawer;
  final VoidCallback? onShare;
  final VoidCallback? onCreateGuestLink;
  final VoidCallback? onManageAccess;
  final VoidCallback? onMakePrivate;
  final VoidCallback? onViewCollaborators;

  @override
  Widget build(BuildContext context) {
    final isShared = !item.isPrivate || item.shared;

    return Container(
      decoration: BoxDecoration(
        color: isSelected ? AppColors.primarySoftTint : AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(
          color: isSelected ? AppColors.primary : AppColors.border,
        ),
      ),
      child: GestureDetector(
        onSecondaryTapDown: (details) =>
            _showContextMenuAt(context, details.globalPosition),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppRadii.control),
                  onTap: item.isFolder && !isBusy ? onOpen : null,
                  onDoubleTap: !item.isFolder &&
                          item.isDownloadableOrExportable &&
                          !isBusy
                      ? onDownload
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 2,
                      vertical: 2,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        _FileThumbnailOrIcon(item: item),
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
                                  fontWeight: item.isFolder
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Wrap(
                                spacing: 10,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  _MetaLabel(label: item.typeLabel),
                                  if (!item.isFolder)
                                    _MetaLabel(
                                      label: FileFormatters.formatSize(
                                        item.sizeBytes,
                                      ),
                                    ),
                                  if (item.modifiedTime != null)
                                    _MetaLabel(
                                      label:
                                          'Diubah: ${formatIndonesianDateTime(item.modifiedTime!)}',
                                    ),
                                  _SmallChip(
                                    icon: switch (item.provider) {
                                      DriveProvider.googleDrive =>
                                        Icons.add_to_drive_rounded,
                                      DriveProvider.oneDrive =>
                                        Icons.cloud_queue_rounded,
                                      DriveProvider.dropbox =>
                                        Icons.inventory_2_outlined,
                                    },
                                    label: item.provider.displayName,
                                    background: AppColors.primaryLight,
                                    foreground: AppColors.primaryHover,
                                  ),
                                  _SmallChip(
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
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (isShared) ...[
                PrototypeStatusPill(
                  key: Key('access_pill_${item.compositeId}'),
                  label: 'Dibagikan',
                  tone: PrototypePillTone.info,
                  onTap: item.ownedByMe ? onOpenAccessDrawer : null,
                ),
                const SizedBox(width: 8),
              ] else if (item.ownedByMe) ...[
                PrototypeStatusPill(
                  key: Key('access_pill_${item.compositeId}'),
                  label: 'Privat',
                  tone: PrototypePillTone.neutral,
                  onTap: onOpenAccessDrawer,
                ),
                const SizedBox(width: 8),
              ],
              if (item.isFolder)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                  ),
                  onPressed: isBusy ? null : onOpen,
                  icon: const Icon(Icons.folder_open_rounded, size: 16),
                  label: const Text('Buka'),
                )
              else if (item.isDownloadableOrExportable)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                  ),
                  onPressed: isBusy ? null : onDownload,
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: Text(
                    item.isGoogleWorkspaceDocument ? 'Ekspor' : 'Unduh',
                  ),
                ),
              const SizedBox(width: 4),
              PopupMenuButton<FileRowAction>(
                tooltip: 'Aksi lainnya untuk ${item.name}',
                enabled: !isBusy,
                onSelected: _dispatchAction,
                itemBuilder: _buildMenuEntries,
                icon: Icon(
                  Icons.more_vert_rounded,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showContextMenuAt(
    BuildContext context,
    Offset globalPosition,
  ) async {
    if (isBusy) return;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;

    final selected = await showMenu<FileRowAction>(
      context: context,
      position: RelativeRect.fromRect(
        globalPosition & const Size(40, 40),
        Offset.zero & overlay.size,
      ),
      items: _buildMenuEntries(context),
    );
    if (selected != null) {
      _dispatchAction(selected);
    }
  }

  List<PopupMenuEntry<FileRowAction>> _buildMenuEntries(BuildContext context) {
    return <PopupMenuEntry<FileRowAction>>[
      if (item.isFolder)
        const PopupMenuItem<FileRowAction>(
          value: FileRowAction.open,
          child: _MenuRow(
            icon: Icons.folder_open_rounded,
            label: 'Buka',
          ),
        ),
      if (isSearchResult)
        const PopupMenuItem<FileRowAction>(
          value: FileRowAction.openContainingFolder,
          child: _MenuRow(
            icon: Icons.drive_file_move_rtl_outlined,
            label: 'Buka Folder Induk',
          ),
        ),
      if (!item.isFolder)
        PopupMenuItem<FileRowAction>(
          value: FileRowAction.download,
          enabled: item.isDownloadableOrExportable,
          child: _MenuRow(
            icon: Icons.download_rounded,
            label: item.isGoogleWorkspaceDocument
                ? (item.exportFormats.isNotEmpty
                    ? 'Ekspor / Unduh'
                    : 'Tidak dapat diekspor')
                : (item.capabilities.canDownload
                    ? 'Unduh'
                    : 'Unduh (tidak diizinkan)'),
            shortcut: 'Ctrl+D',
          ),
        ),
      if (item.ownedByMe &&
          item.itemId != null &&
          (onOpenAccessDrawer != null ||
              onShare != null ||
              (!item.isFolder && onCreateGuestLink != null) ||
              onManageAccess != null ||
              onMakePrivate != null ||
              onViewCollaborators != null)) ...[
        const PopupMenuDivider(),
        if (onOpenAccessDrawer != null)
          const PopupMenuItem<FileRowAction>(
            value: FileRowAction.accessDrawer,
            child: _MenuRow(
              icon: Icons.tune_rounded,
              label: 'Atur Akses & Tautan',
              shortcut: 'Ctrl+L',
            ),
          ),
        if (onShare != null)
          const PopupMenuItem<FileRowAction>(
            value: FileRowAction.share,
            child: _MenuRow(
              icon: Icons.share_outlined,
              label: 'Bagikan',
            ),
          ),
        if (!item.isFolder && onCreateGuestLink != null)
          const PopupMenuItem<FileRowAction>(
            value: FileRowAction.guestLink,
            child: _MenuRow(
              icon: Icons.link_rounded,
              label: 'Buat Tautan Guest',
            ),
          ),
        if (onManageAccess != null)
          const PopupMenuItem<FileRowAction>(
            value: FileRowAction.manageAccess,
            child: _MenuRow(
              icon: Icons.manage_accounts_outlined,
              label: 'Kelola Akses',
            ),
          ),
        if (onViewCollaborators != null)
          const PopupMenuItem<FileRowAction>(
            value: FileRowAction.viewCollaborators,
            child: _MenuRow(
              icon: Icons.group_outlined,
              label: 'Lihat Kolaborator',
            ),
          ),
        if (!item.isPrivate && onMakePrivate != null)
          const PopupMenuItem<FileRowAction>(
            value: FileRowAction.makePrivate,
            child: _MenuRow(
              icon: Icons.lock_outline_rounded,
              label: 'Jadikan Privat',
            ),
          ),
      ],
      PopupMenuItem<FileRowAction>(
        value: FileRowAction.rename,
        enabled: item.capabilities.canRename,
        child: _MenuRow(
          icon: Icons.edit_outlined,
          label: item.capabilities.canRename
              ? 'Ubah Nama'
              : 'Ubah Nama (tidak diizinkan)',
          shortcut: 'F2',
        ),
      ),
      PopupMenuItem<FileRowAction>(
        value: FileRowAction.move,
        enabled: item.capabilities.canMoveItemWithinDrive,
        child: _MenuRow(
          icon: Icons.drive_file_move_outlined,
          label: item.capabilities.canMoveItemWithinDrive
              ? 'Pindahkan'
              : 'Pindahkan (tidak diizinkan)',
        ),
      ),
      const PopupMenuDivider(),
      PopupMenuItem<FileRowAction>(
        value: FileRowAction.trash,
        enabled: item.capabilities.canTrash,
        child: _MenuRow(
          icon: Icons.delete_outline_rounded,
          label: item.capabilities.canTrash
              ? 'Pindahkan ke Sampah'
              : 'Sampah (tidak diizinkan)',
          color: item.capabilities.canTrash ? AppColors.danger : null,
          shortcut: 'Del',
        ),
      ),
    ];
  }

  void _dispatchAction(FileRowAction action) {
    switch (action) {
      case FileRowAction.open:
        onOpen();
      case FileRowAction.openContainingFolder:
        onOpenContainingFolder();
      case FileRowAction.download:
        onDownload();
      case FileRowAction.accessDrawer:
        onOpenAccessDrawer?.call();
      case FileRowAction.share:
        onShare?.call();
      case FileRowAction.guestLink:
        onCreateGuestLink?.call();
      case FileRowAction.manageAccess:
        onManageAccess?.call();
      case FileRowAction.makePrivate:
        onMakePrivate?.call();
      case FileRowAction.viewCollaborators:
        onViewCollaborators?.call();
      case FileRowAction.rename:
        onRename();
      case FileRowAction.move:
        onMove();
      case FileRowAction.trash:
        onTrash();
    }
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.icon,
    required this.label,
    this.color,
    this.shortcut,
  });

  final IconData icon;
  final String label;
  final Color? color;
  final String? shortcut;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 17, color: color ?? AppColors.textSecondary),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              color: color ?? AppColors.textPrimary,
            ),
          ),
        ),
        if (shortcut != null) ...[
          const SizedBox(width: 18),
          Text(
            shortcut!,
            style: TextStyle(
              fontSize: 11,
              color: AppColors.textMuted,
            ),
          ),
        ],
      ],
    );
  }
}

class _FileThumbnailOrIcon extends StatelessWidget {
  const _FileThumbnailOrIcon({required this.item});

  final DriveFileItem item;

  @override
  Widget build(BuildContext context) {
    final fallback = PrototypeFileIconTile(
      isFolder: item.isFolder,
      size: 34,
      customIcon: _iconForMime(item),
    );

    final thumb = item.thumbnailLink;
    if (!item.isFolder && thumb != null && thumb.startsWith('https://')) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 34,
          height: 34,
          child: Image.network(
            thumb,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => fallback,
          ),
        ),
      );
    }

    return fallback;
  }

  IconData _iconForMime(DriveFileItem item) {
    if (item.isFolder) return Icons.folder_rounded;
    final mime = item.mimeType.toLowerCase();
    if (mime == DriveFileItem.googleSheetMimeType ||
        mime.contains('spreadsheetml')) {
      return Icons.table_chart_outlined;
    }
    if (mime == DriveFileItem.googleSlidesMimeType ||
        mime.contains('presentationml')) {
      return Icons.slideshow_outlined;
    }
    if (mime == 'application/pdf') return Icons.picture_as_pdf_outlined;
    if (mime.startsWith('image/')) return Icons.image_outlined;
    if (mime.startsWith('video/')) return Icons.movie_outlined;
    if (mime.startsWith('audio/')) return Icons.audiotrack_outlined;
    return Icons.description_outlined;
  }
}

class _MetaLabel extends StatelessWidget {
  const _MetaLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: TextStyle(
        fontSize: 11.5,
        color: AppColors.textMuted,
      ),
    );
  }
}

class _SmallChip extends StatelessWidget {
  const _SmallChip({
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
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: foreground),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: foreground,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
