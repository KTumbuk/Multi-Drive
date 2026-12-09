import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/file_formatters.dart';
import '../../../core/widgets/prototype_widgets.dart';
import '../../connected_drives/application/drive_accounts_controller.dart';
import '../../connected_drives/domain/drive_account.dart';
import '../../guest_links/application/guest_links_controller.dart';
import '../../sharing/application/sharing_controller.dart';
import '../../sharing/presentation/widgets/access_and_link_drawer.dart';
import '../application/file_explorer_controller.dart';
import '../domain/drive_file_item.dart';
import '../domain/drive_file_query.dart';
import 'widgets/breadcrumb_bar.dart';
import 'widgets/file_list_row.dart';
import 'widgets/file_operation_dialogs.dart';
import 'widgets/transfer_progress_banner.dart';

/// Main Windows desktop File Explorer ("File Saya") workspace (`#layar-3`, `#layar-11`, `#layar-12`).
class FileExplorerScreen extends StatefulWidget {
  const FileExplorerScreen({
    required this.controller,
    this.sharingController,
    this.guestLinksController,
    this.onOpenAccountsScreen,
    super.key,
  });

  final FileExplorerController controller;
  final SharingController? sharingController;
  final GuestLinksController? guestLinksController;
  final VoidCallback? onOpenAccountsScreen;

  @override
  State<FileExplorerScreen> createState() => _FileExplorerScreenState();
}

class _FileExplorerScreenState extends State<FileExplorerScreen> {
  final TextEditingController _searchController = TextEditingController();
  DriveFileItem? _drawerItem;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  FileExplorerController get _controller => widget.controller;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.f5): () {
          if (!_controller.isLoading) {
            _controller.refresh();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): () {
          if (!_controller.isLoading) {
            _controller.refresh();
          }
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_drawerItem != null) {
            setState(() => _drawerItem = null);
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) {
            final showDrawer = _drawerItem != null &&
                (widget.sharingController != null ||
                    widget.guestLinksController != null);

            return Stack(
              children: [
                Column(
                  children: [
                    _buildHeader(context),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1040),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (_controller.readyAccounts.isNotEmpty &&
                                    !_controller.isSearching) ...[
                                  _DriveSummaryCardsStrip(
                                    accounts: _controller.readyAccounts,
                                    onTapCard: widget.onOpenAccountsScreen,
                                  ),
                                  const SizedBox(height: 10),
                                ],
                                _buildToolbar(context),
                                const SizedBox(height: 10),
                                if (_controller.readyAccounts.isNotEmpty) ...[
                                  BreadcrumbBar(
                                    rootLabel: _rootBreadcrumbLabel(),
                                    breadcrumbs: _controller.breadcrumbs,
                                    isSearching: _controller.isSearching,
                                    searchQuery: _controller.activeSearchQuery,
                                    onNavigateRoot: () =>
                                        _controller.navigateToRoot(),
                                    onNavigateUp: () =>
                                        _controller.navigateUp(),
                                    onNavigateCrumb: (index) =>
                                        _controller.navigateToBreadcrumb(index),
                                    onClearSearch: () {
                                      _searchController.clear();
                                      _controller.clearSearch();
                                    },
                                  ),
                                  const SizedBox(height: 10),
                                ],
                                if (_controller.activeTransfer != null) ...[
                                  TransferProgressBanner(
                                    transfer: _controller.activeTransfer!,
                                    onCancel: _controller.cancelActiveTransfer,
                                  ),
                                  const SizedBox(height: 12),
                                ],
                                if (_controller.feedbackBanner != null) ...[
                                  _ExplorerFeedbackBanner(
                                    banner: _controller.feedbackBanner!,
                                    onDismiss:
                                        _controller.dismissFeedbackBanner,
                                  ),
                                  const SizedBox(height: 12),
                                ],
                                if (_controller.accountFailures.isNotEmpty) ...[
                                  for (final failure
                                      in _controller.accountFailures) ...[
                                    _AccountFailureBanner(
                                      failure: failure,
                                      onReauthorize: failure.requiresReauth
                                          ? () => _controller
                                              .reauthorizeAccountById(
                                                failure.driveId,
                                              )
                                          : null,
                                    ),
                                    const SizedBox(height: 10),
                                  ],
                                ],
                                _buildBody(context),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (showDrawer) ...[
                  Positioned.fill(
                    child: GestureDetector(
                      onTap: () => setState(() => _drawerItem = null),
                      child: Container(
                        color: AppColors.textPrimary.withValues(alpha: 0.14),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    child: AccessAndLinkDrawer(
                      item: _drawerItem!,
                      sharingController: widget.sharingController,
                      guestLinksController: widget.guestLinksController,
                      onClose: () => setState(() => _drawerItem = null),
                      onChanged: () => _controller.refresh(),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final canAct = _controller.canCreateOrUploadHere;
    final canUpload = _controller.canUploadHere;
    final transferBusy = _controller.isUploadingOrPicking ||
        _controller.activeTransfer != null;

    return PrototypePageHeader(
      title: 'File Saya',
      actions: [
        Tooltip(
          message: 'Segarkan daftar file (F5 / Ctrl+R)',
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.all(10),
              minimumSize: const Size(38, 38),
            ),
            onPressed:
                _controller.isLoading || _controller.readyAccounts.isEmpty
                    ? null
                    : () => _controller.refresh(),
            child: const Icon(Icons.refresh_rounded, size: 17),
          ),
        ),
        OutlinedButton.icon(
          onPressed: canAct && !_controller.isMutating
              ? () => _handleCreateFolder(context)
              : null,
          icon: const Icon(Icons.create_new_folder_outlined, size: 17),
          label: const Text('Folder Baru'),
        ),
        FilledButton.icon(
          onPressed: canUpload && !transferBusy
              ? () => _handleUploadFile(context)
              : null,
          icon: const Icon(Icons.upload_file_rounded, size: 17),
          label: Text(
            _controller.isUploadingOrPicking ? 'Mengunggah...' : 'Upload',
          ),
        ),
      ],
    );
  }

  Widget _buildToolbar(BuildContext context) {
    final accounts = _controller.readyAccounts;

    return PrototypeCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SegmentedButton<DriveBrowserSection>(
            style: SegmentedButton.styleFrom(
              visualDensity: VisualDensity.compact,
            ),
            segments: const <ButtonSegment<DriveBrowserSection>>[
              ButtonSegment<DriveBrowserSection>(
                value: DriveBrowserSection.myDrive,
                icon: Icon(Icons.folder_outlined, size: 15),
                label: Text('Drive Saya'),
              ),
              ButtonSegment<DriveBrowserSection>(
                value: DriveBrowserSection.sharedWithMe,
                icon: Icon(Icons.people_outline_rounded, size: 15),
                label: Text('Dibagikan dengan Saya'),
              ),
            ],
            selected: <DriveBrowserSection>{_controller.section},
            onSelectionChanged: accounts.isEmpty
                ? null
                : (selected) => _controller.selectSection(selected.first),
          ),
          SizedBox(
            width: 195,
            child: DropdownButtonFormField<String?>(
              key: ValueKey<String>(
                'account-filter-${_controller.selectedAccountId ?? 'all'}-${accounts.length}',
              ),
              initialValue: _controller.selectedAccountId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Filter Akun',
                isDense: true,
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
              items: <DropdownMenuItem<String?>>[
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('Semua Akun'),
                ),
                for (final account in accounts)
                  DropdownMenuItem<String?>(
                    value: account.driveId,
                    child: Text(
                      '${account.provider.displayName} · ${account.accountEmail}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: accounts.isEmpty
                  ? null
                  : (driveId) => _controller.selectAccount(driveId),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 190,
                child: TextField(
                  controller: _searchController,
                  enabled: accounts.isNotEmpty,
                  decoration: InputDecoration(
                    labelText: 'Cari file',
                    hintText: 'Ketik nama lalu Enter',
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    prefixIcon: const Icon(Icons.search_rounded, size: 17),
                    suffixIcon: _controller.isSearching
                        ? IconButton(
                            tooltip: 'Hapus pencarian',
                            onPressed: () {
                              _searchController.clear();
                              _controller.clearSearch();
                            },
                            icon: const Icon(Icons.close_rounded, size: 16),
                          )
                        : null,
                  ),
                  onSubmitted: (value) => _controller.submitSearch(value),
                ),
              ),
              const SizedBox(width: 6),
              FilledButton(
                onPressed: accounts.isEmpty
                    ? null
                    : () => _controller.submitSearch(_searchController.text),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                ),
                child: const Text('Cari'),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 150,
                child: DropdownButtonFormField<DriveSortField>(
                  key: ValueKey<DriveSortField>(_controller.sortField),
                  initialValue: _controller.sortField,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Urutkan',
                    isDense: true,
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                  items: <DropdownMenuItem<DriveSortField>>[
                    for (final field in DriveSortField.values)
                      DropdownMenuItem<DriveSortField>(
                        value: field,
                        child: Text(field.label),
                      ),
                  ],
                  onChanged: (field) {
                    if (field != null) {
                      _controller.setSort(field);
                    }
                  },
                ),
              ),
              const SizedBox(width: 2),
              IconButton(
                tooltip: _controller.sortOrder == DriveSortOrder.ascending
                    ? 'Urutan naik (A-Z / lama-baru)'
                    : 'Urutan turun (Z-A / baru-lama)',
                onPressed: () => _controller.setSort(
                  _controller.sortField,
                  order: _controller.sortOrder == DriveSortOrder.ascending
                      ? DriveSortOrder.descending
                      : DriveSortOrder.ascending,
                ),
                icon: Icon(
                  _controller.sortOrder == DriveSortOrder.ascending
                      ? Icons.arrow_upward_rounded
                      : Icons.arrow_downward_rounded,
                  size: 18,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_controller.readyAccounts.isEmpty) {
      return PrototypeEmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Belum Ada Akun Google Drive Terhubung',
        message:
            'Hubungkan minimal satu akun cloud di menu Akun Drive terlebih dahulu untuk mulai menjelajahi dan mengelola file.',
        actionLabel:
            widget.onOpenAccountsScreen != null ? 'Buka Akun Drive' : null,
        onAction: widget.onOpenAccountsScreen,
      );
    }

    if (_controller.isLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 72),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 14),
              Text('Memuat file dari cloud...'),
            ],
          ),
        ),
      );
    }

    if (_controller.errorMessage != null && _controller.items.isEmpty) {
      return _ErrorStateCard(
        message: _controller.errorMessage!,
        onRetry: () => _controller.refresh(),
      );
    }

    if (_controller.items.isEmpty) {
      if (_controller.isSearching) {
        return PrototypeEmptyState(
          icon: Icons.search_off_rounded,
          title: 'Tidak ditemukan',
          message:
              'Tidak ditemukan file atau folder untuk "${_controller.activeSearchQuery}". Coba kata kunci lain atau periksa drive yang terhubung.',
          actionLabel: 'Hapus Pencarian',
          onAction: () {
            _searchController.clear();
            _controller.clearSearch();
          },
        );
      }
      if (_controller.section == DriveBrowserSection.sharedWithMe &&
          _controller.currentFolder == null) {
        return const PrototypeEmptyState(
          icon: Icons.people_outline_rounded,
          title: 'Belum Ada File yang Dibagikan',
          message:
              'Tidak ada file atau folder pada "Dibagikan dengan Saya" untuk akun yang dipilih.',
        );
      }
      return PrototypeEmptyState(
        icon: Icons.folder_open_outlined,
        title: 'Folder Ini Masih Kosong',
        message:
            'Unggah file lokal atau buat folder baru untuk mulai mengisi lokasi cloud ini.',
        actionLabel: _controller.canUploadHere ? 'Upload File' : null,
        onAction: _controller.canUploadHere
            ? () => _handleUploadFile(context)
            : null,
      );
    }

    final busy = _controller.isMutating || _controller.activeTransfer != null;
    final hasDrawerSupport = widget.sharingController != null ||
        widget.guestLinksController != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.subtleSurface,
            borderRadius: BorderRadius.circular(AppRadii.card),
            border: Border.all(color: AppColors.divider),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Nama · Drive · Ukuran · Diubah · Akses (${_controller.items.length} item)',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
              Text(
                'Aksi',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        for (final item in _controller.items) ...[
          FileListRow(
            key: ValueKey<String>(item.compositeId),
            item: item,
            isSearchResult: _controller.isSearching,
            isBusy: busy,
            isSelected: _drawerItem?.compositeId == item.compositeId,
            onOpen: () => _controller.openFolder(item),
            onOpenContainingFolder: () =>
                _controller.openContainingFolder(item),
            onDownload: () => _handleDownloadOrExport(context, item),
            onRename: () => _handleRename(context, item),
            onMove: () => _handleMove(context, item),
            onTrash: () => _handleTrash(context, item),
            onOpenAccessDrawer: hasDrawerSupport &&
                    item.ownedByMe &&
                    item.itemId != null
                ? () => setState(() => _drawerItem = item)
                : null,
          ),
          const SizedBox(height: 8),
        ],
        if (_controller.hasMorePages) ...[
          const SizedBox(height: 8),
          Center(
            child: OutlinedButton.icon(
              onPressed: _controller.isLoadingMore
                  ? null
                  : () => _controller.loadMore(),
              icon: _controller.isLoadingMore
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.expand_more_rounded),
              label: Text(
                _controller.isLoadingMore
                    ? 'Memuat halaman berikutnya...'
                    : 'Muat Lebih Banyak',
              ),
            ),
          ),
        ],
      ],
    );
  }

  String _rootBreadcrumbLabel() {
    if (_controller.section == DriveBrowserSection.sharedWithMe) {
      final selected = _controller.selectedAccount;
      return selected != null
          ? 'Dibagikan (${selected.accountEmail})'
          : 'Dibagikan dengan Saya (Semua Akun)';
    }
    final selected = _controller.selectedAccount;
    return selected != null ? selected.accountEmail : 'Semua Akun';
  }

  Future<DriveAccount?> _resolveExplicitAccountIfNeeded(
    BuildContext context, {
    required String title,
    required String subtitle,
    bool disableFullDrives = false,
  }) async {
    final contextAccount = _controller.activeContextAccount;
    if (contextAccount != null) {
      return disableFullDrives && contextAccount.isStorageFull
          ? null
          : contextAccount;
    }
    final ready = _controller.readyAccounts;
    if (ready.isEmpty) {
      return null;
    }
    if (ready.length == 1) {
      return disableFullDrives && ready.first.isStorageFull
          ? null
          : ready.first;
    }
    return ChooseAccountDialog.show(
      context,
      title: title,
      subtitle: subtitle,
      accounts: ready,
      disableFullDrives: disableFullDrives,
    );
  }

  Future<void> _handleCreateFolder(BuildContext context) async {
    final target = await _resolveExplicitAccountIfNeeded(
      context,
      title: 'Pilih Akun untuk Folder Baru',
      subtitle: 'Anda sedang melihat Semua Akun. Pilih akun tujuan:',
    );
    if (target == null || !context.mounted) return;

    final locationLabel =
        _controller.currentFolder?.name ?? 'Drive Saya (Root)';
    final name = await CreateFolderDialog.show(
      context,
      destinationAccountEmail: target.accountEmail,
      destinationLocationLabel: locationLabel,
    );
    if (name == null) return;

    await _controller.createFolder(
      name: name,
      explicitTargetDriveId: target.driveId,
    );
  }

  Future<void> _handleUploadFile(BuildContext context) async {
    final target = await _resolveExplicitAccountIfNeeded(
      context,
      title: 'Pilih Akun Tujuan Upload',
      subtitle:
          'Anda sedang melihat Semua Akun. Pilih akun cloud tujuan unggahan:',
      disableFullDrives: true,
    );
    if (target == null) return;

    await _controller.pickAndUploadFile(
      explicitTargetDriveId: target.driveId,
    );
  }

  Future<void> _handleDownloadOrExport(
    BuildContext context,
    DriveFileItem item,
  ) async {
    GoogleWorkspaceExportFormat? exportFormat;
    if (item.isGoogleWorkspaceDocument && item.exportFormats.isNotEmpty) {
      exportFormat = await ExportFormatDialog.show(context, item);
      if (exportFormat == null) return;
    }
    await _controller.downloadOrExportItem(
      item,
      exportFormat: exportFormat,
    );
  }

  Future<void> _handleRename(BuildContext context, DriveFileItem item) async {
    final newName = await RenameItemDialog.show(context, item);
    if (newName == null) return;
    await _controller.renameItem(item, newName);
  }

  Future<void> _handleMove(BuildContext context, DriveFileItem item) async {
    final destination = await MoveItemDialog.show(
      context,
      item: item,
      controller: _controller,
    );
    if (destination == null) return;
    await _controller.moveItem(
      item,
      destinationFolderId: destination.folderId,
      destinationFolderLabel: destination.folderLabel,
    );
  }

  Future<void> _handleTrash(BuildContext context, DriveFileItem item) async {
    final confirmed = await TrashItemDialog.show(context, item);
    if (!confirmed) return;
    await _controller.trashItem(item);
  }
}

/// Top 3 connected-drive summary cards matching `#layar-3`.
class _DriveSummaryCardsStrip extends StatelessWidget {
  const _DriveSummaryCardsStrip({
    required this.accounts,
    this.onTapCard,
  });

  final List<DriveAccount> accounts;
  final VoidCallback? onTapCard;

  @override
  Widget build(BuildContext context) {
    final visible = accounts.take(3).toList(growable: false);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 680) {
          return Row(
            children: [
              for (var i = 0; i < visible.length; i++) ...[
                Expanded(
                  child: _DriveSummaryCard(
                    account: visible[i],
                    onTap: onTapCard,
                  ),
                ),
                if (i < visible.length - 1) const SizedBox(width: 12),
              ],
            ],
          );
        }
        return Wrap(
          spacing: 12,
          runSpacing: 10,
          children: [
            for (final acc in visible)
              SizedBox(
                width: 240,
                child: _DriveSummaryCard(
                  account: acc,
                  onTap: onTapCard,
                ),
              ),
          ],
        );
      },
    );
  }
}

class _DriveSummaryCard extends StatelessWidget {
  const _DriveSummaryCard({
    required this.account,
    this.onTap,
  });

  final DriveAccount account;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final total = account.kapasitasTotal;
    final used = account.kapasitasTerpakai;
    final hasQuota = total != null && total > 0 && used != null;
    final fraction = hasQuota ? (used / total).clamp(0.0, 1.0) : null;
    final quotaText = hasQuota
        ? '${FileFormatters.formatSize(used)} / ${FileFormatters.formatSize(total)}'
        : account.accountEmail;

    return PrototypeCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  account.provider.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  quotaText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          PrototypeQuotaBar(fraction: fraction),
          const SizedBox(height: 6),
          Row(
            children: [
              Text(
                'Terhubung',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: AppColors.success,
                ),
              ),
              if (hasQuota) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    account.accountEmail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: AppColors.textMuted,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _AccountFailureBanner extends StatelessWidget {
  const _AccountFailureBanner({
    required this.failure,
    this.onReauthorize,
  });

  final AccountListingFailure failure;
  final VoidCallback? onReauthorize;

  @override
  Widget build(BuildContext context) {
    final isAuth = failure.requiresReauth;
    return PrototypeInfoBox(
      text: '${failure.accountEmail} — ${failure.message}',
      icon: isAuth
          ? Icons.warning_amber_rounded
          : Icons.error_outline_rounded,
      tone: isAuth ? PrototypePillTone.warning : PrototypePillTone.danger,
      trailing: onReauthorize != null
          ? FilledButton(
              onPressed: onReauthorize,
              child: const Text('Otorisasi Ulang'),
            )
          : null,
    );
  }
}

class _ExplorerFeedbackBanner extends StatelessWidget {
  const _ExplorerFeedbackBanner({
    required this.banner,
    required this.onDismiss,
  });

  final UiFeedbackBanner banner;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final tone = switch (banner.kind) {
      FeedbackBannerKind.success => PrototypePillTone.success,
      FeedbackBannerKind.info => PrototypePillTone.info,
      FeedbackBannerKind.warning => PrototypePillTone.warning,
      FeedbackBannerKind.error => PrototypePillTone.danger,
    };
    final icon = switch (banner.kind) {
      FeedbackBannerKind.success => Icons.check_circle_outline_rounded,
      FeedbackBannerKind.info => Icons.info_outline_rounded,
      FeedbackBannerKind.warning => Icons.warning_amber_rounded,
      FeedbackBannerKind.error => Icons.error_outline_rounded,
    };

    return PrototypeInfoBox(
      text: banner.message,
      icon: icon,
      tone: tone,
      trailing: IconButton(
        tooltip: 'Tutup notifikasi',
        onPressed: onDismiss,
        icon: const Icon(Icons.close_rounded, size: 17),
      ),
    );
  }
}

class _ErrorStateCard extends StatelessWidget {
  const _ErrorStateCard({
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AppColors.dangerBg,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.dangerStrongBorder),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.error_outline_rounded,
            size: 36,
            color: AppColors.danger,
          ),
          const SizedBox(height: 10),
          Text(
            'Gagal Memuat Daftar File',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: AppColors.dangerDark,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              color: AppColors.dangerDark,
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text('Coba Lagi'),
          ),
        ],
      ),
    );
  }
}
