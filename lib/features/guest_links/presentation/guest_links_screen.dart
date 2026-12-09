import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/prototype_widgets.dart';
import '../../connected_drives/presentation/date_time_formatter.dart';
import '../application/guest_links_controller.dart';
import '../domain/guest_link_models.dart';

/// Owner management screen for Guest download links ("Tautan Guest").
class GuestLinksScreen extends StatelessWidget {
  const GuestLinksScreen({
    required this.controller,
    super.key,
  });

  final GuestLinksController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return Column(
          children: [
            PrototypePageHeader(
              title: 'Tautan Guest',
              subtitle:
                  'Kelola tautan unduhan Guest, pantau klaim yang diterima, atau cabut akses kapan saja.',
              actions: [
                Tooltip(
                  message: 'Segarkan',
                  child: OutlinedButton(
                    key: const Key('guest_links_refresh_button'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.all(10),
                      minimumSize: const Size(38, 38),
                    ),
                    onPressed: controller.isLoading
                        ? null
                        : () => controller.loadLinks(),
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
                    constraints: const BoxConstraints(maxWidth: 1020),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            PrototypeStatusPill(
                              label: 'Total: ${controller.links.length}',
                              tone: PrototypePillTone.neutral,
                            ),
                            PrototypeStatusPill(
                              label: 'Aktif: ${controller.activeCount}',
                              tone: PrototypePillTone.success,
                            ),
                            PrototypeStatusPill(
                              label: 'Habis: ${controller.exhaustedCount}',
                              tone: PrototypePillTone.warning,
                            ),
                            PrototypeStatusPill(
                              label: 'Dicabut: ${controller.revokedCount}',
                              tone: PrototypePillTone.danger,
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        if (controller.errorMessage != null) ...[
                          PrototypeInfoBox(
                            text: controller.errorMessage!,
                            icon: Icons.error_outline_rounded,
                            tone: PrototypePillTone.danger,
                          ),
                          const SizedBox(height: 14),
                        ],
                        if (controller.isLoading && controller.links.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 48),
                            child: Center(child: CircularProgressIndicator()),
                          )
                        else if (controller.links.isEmpty)
                          const PrototypeEmptyState(
                            icon: Icons.link_off_rounded,
                            title: 'Belum ada tautan Guest',
                            message:
                                'Buka menu "File Saya", klik lencana akses atau ikon menu pada file milik Anda, lalu buat tautan Guest.',
                          )
                        else
                          ListView.separated(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            itemCount: controller.links.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 10),
                            itemBuilder: (context, index) {
                              final link = controller.links[index];
                              return _GuestLinkCard(
                                link: link,
                                publicUrl: controller.publicUrlFor(link),
                                isBusy: controller.isSubmitting,
                                onViewLogs: () =>
                                    _openLogsDialog(context, link),
                                onRevoke: link.isActive
                                    ? () => _confirmRevoke(context, link)
                                    : null,
                              );
                            },
                          ),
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

  Future<void> _openLogsDialog(
    BuildContext context,
    GuestLinkSummary link,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _GuestClaimLogsDialog(
        link: link,
        controller: controller,
      ),
    );
  }

  Future<void> _confirmRevoke(
    BuildContext context,
    GuestLinkSummary link,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Cabut Tautan Guest?'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Text(
            'Tautan untuk "${link.namaItem}" akan segera dinonaktifkan.\n\n'
            'Klaim baru maupun unduhan ulang dari Guest yang sudah mengklaim tidak akan diizinkan lagi.',
          ),
        ),
        actions: [
          OutlinedButton(
            key: const Key('revoke_guest_link_cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            key: const Key('revoke_guest_link_confirm'),
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Cabut Tautan'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        await controller.revokeLink(link.linkId);
      } catch (_) {
        // Error already stored on controller.errorMessage
      }
    }
  }
}

class _GuestLinkCard extends StatelessWidget {
  const _GuestLinkCard({
    required this.link,
    this.publicUrl,
    required this.isBusy,
    required this.onViewLogs,
    this.onRevoke,
  });

  final GuestLinkSummary link;
  final String? publicUrl;
  final bool isBusy;
  final VoidCallback onViewLogs;
  final VoidCallback? onRevoke;

  @override
  Widget build(BuildContext context) {
    final tone = switch (link.status) {
      GuestLinkStatus.active => PrototypePillTone.success,
      GuestLinkStatus.exhausted => PrototypePillTone.warning,
      GuestLinkStatus.revoked => PrototypePillTone.danger,
      GuestLinkStatus.fileUnavailable => PrototypePillTone.neutral,
    };

    return PrototypeCard(
      padding: const EdgeInsets.all(14),
      borderColor: link.isActive ? AppColors.success : AppColors.border,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const PrototypeFileIconTile(isFolder: false, size: 36),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      link.namaItem,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    PrototypeStatusPill(
                      label: link.status.indonesianLabel,
                      tone: tone,
                    ),
                    if (link.isActive)
                      _CopyGuestLinkIconButton(
                        linkId: link.linkId,
                        publicUrl: publicUrl,
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 14,
                  runSpacing: 4,
                  children: [
                    Text(
                      'Klaim: ${link.jumlahUnduhan} / ${link.batasUnduhan} (Sisa: ${link.remainingClaims})',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    Text(
                      'Unduhan tercatat: ${link.totalDownloadEvents}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    if (link.accountEmail != null)
                      Text(
                        link.accountEmail!,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                    Text(
                      'Dibuat: ${formatIndonesianDateTime(link.createdAt)}',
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
          const SizedBox(width: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              Tooltip(
                message: 'Riwayat Klaim',
                child: OutlinedButton(
                  key: Key('view_logs_${link.linkId}'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.all(10),
                    minimumSize: const Size(38, 38),
                  ),
                  onPressed: onViewLogs,
                  child: const Icon(Icons.history_rounded, size: 16),
                ),
              ),
              if (onRevoke != null)
                OutlinedButton.icon(
                  key: Key('revoke_link_${link.linkId}'),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: AppColors.dangerBg,
                    foregroundColor: AppColors.danger,
                    side: BorderSide(color: AppColors.dangerBorder),
                  ),
                  onPressed: isBusy ? null : onRevoke,
                  icon: const Icon(Icons.block_rounded, size: 16),
                  label: const Text('Cabut'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _GuestClaimLogsDialog extends StatefulWidget {
  const _GuestClaimLogsDialog({
    required this.link,
    required this.controller,
  });

  final GuestLinkSummary link;
  final GuestLinksController controller;

  @override
  State<_GuestClaimLogsDialog> createState() => _GuestClaimLogsDialogState();
}

class _GuestClaimLogsDialogState extends State<_GuestClaimLogsDialog> {
  late Future<GuestClaimLogPage> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.controller.loadLinkLogs(widget.link.linkId);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Riwayat Klaim · ${widget.link.namaItem}'),
      content: SizedBox(
        width: 500,
        child: FutureBuilder<GuestClaimLogPage>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const SizedBox(
                height: 150,
                child: Center(child: CircularProgressIndicator()),
              );
            }
            if (snapshot.hasError) {
              return Text(
                'Gagal memuat riwayat klaim: ${snapshot.error}',
                style: TextStyle(color: AppColors.danger),
              );
            }
            final page = snapshot.data!;
            if (page.items.isEmpty) {
              return Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Text(
                  'Belum ada Guest yang mengajukan klaim untuk tautan ini.',
                  style: TextStyle(color: AppColors.textMuted),
                ),
              );
            }
            return ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 360),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: page.items.length,
                separatorBuilder: (_, _) =>
                    Divider(height: 16, color: AppColors.divider),
                itemBuilder: (context, index) {
                  final log = page.items[index];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              log.namaGuest,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ),
                          PrototypeStatusPill(
                            label: '${log.downloadCount}x unduh',
                            tone: PrototypePillTone.info,
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Diklaim: ${formatIndonesianDateTime(log.claimedAt)}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                      if (log.lastDownloadedAt != null)
                        Text(
                          'Unduhan terakhir: ${formatIndonesianDateTime(log.lastDownloadedAt!)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppColors.textMuted,
                          ),
                        ),
                      if (log.failureReason != null)
                        Text(
                          'Kendala: ${log.failureReason}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppColors.danger,
                          ),
                        ),
                    ],
                  );
                },
              ),
            );
          },
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Tutup'),
        ),
      ],
    );
  }
}

class _CopyGuestLinkIconButton extends StatefulWidget {
  const _CopyGuestLinkIconButton({
    required this.linkId,
    this.publicUrl,
  });

  final String linkId;
  final String? publicUrl;

  @override
  State<_CopyGuestLinkIconButton> createState() =>
      _CopyGuestLinkIconButtonState();
}

class _CopyGuestLinkIconButtonState extends State<_CopyGuestLinkIconButton> {
  bool _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  Future<void> _handleCopy() async {
    final url = widget.publicUrl;
    if (url == null || url.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    setState(() => _copied = true);
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() => _copied = false);
      }
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      const SnackBar(
        content: Text('Tautan Guest disalin ke clipboard.'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasUrl = widget.publicUrl != null && widget.publicUrl!.isNotEmpty;
    return Tooltip(
      message: !hasUrl
          ? 'Tautan lama tidak tersimpan di perangkat ini. Buat tautan baru untuk menyalinnya.'
          : (_copied ? 'Tersalin' : 'Salin tautan'),
      child: SizedBox(
        width: 26,
        height: 26,
        child: OutlinedButton(
          key: Key('copy_link_${widget.linkId}'),
          style: OutlinedButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: const Size(26, 26),
            side: BorderSide(
              color: _copied ? AppColors.successBorder : AppColors.border,
            ),
            backgroundColor: _copied ? AppColors.successBg : AppColors.surface,
          ),
          onPressed: hasUrl ? _handleCopy : null,
          child: Icon(
            _copied ? Icons.check_rounded : Icons.copy_rounded,
            size: 14,
            color: !hasUrl
                ? AppColors.textMuted
                : (_copied ? AppColors.success : AppColors.textSecondary),
          ),
        ),
      ),
    );
  }
}
