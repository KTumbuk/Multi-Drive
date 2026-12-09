import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/prototype_widgets.dart';
import '../../connected_drives/presentation/date_time_formatter.dart';
import '../application/sharing_controller.dart';
import '../domain/sharing_models.dart';

/// Collaborator screen for viewing and responding to received sharing invitations.
class InvitationsScreen extends StatefulWidget {
  const InvitationsScreen({
    required this.controller,
    this.onOpenSharedWithMe,
    super.key,
  });

  final SharingController controller;
  final VoidCallback? onOpenSharedWithMe;

  @override
  State<InvitationsScreen> createState() => _InvitationsScreenState();
}

class _InvitationsScreenState extends State<InvitationsScreen> {
  bool _pendingOnly = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.controller.loadInvitations();
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final all = widget.controller.invitations;
        final visible = _pendingOnly
            ? all.where((i) => i.isActionablePending).toList(growable: false)
            : all;

        return Column(
          children: [
            PrototypePageHeader(
              title: 'Undangan Kolaborasi',
              subtitle:
                  'Tinjau undangan berbagi file atau folder dari Owner lain dan pilih untuk menerima atau menolak.',
              actions: [
                SegmentedButton<bool>(
                  segments: const <ButtonSegment<bool>>[
                    ButtonSegment<bool>(
                      value: true,
                      label: Text('Menunggu'),
                    ),
                    ButtonSegment<bool>(
                      value: false,
                      label: Text('Semua Riwayat'),
                    ),
                  ],
                  selected: <bool>{_pendingOnly},
                  onSelectionChanged: (sel) =>
                      setState(() => _pendingOnly = sel.first),
                ),
                Tooltip(
                  message: 'Segarkan',
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.all(10),
                      minimumSize: const Size(38, 38),
                    ),
                    onPressed: widget.controller.isLoadingInvitations
                        ? null
                        : () => widget.controller.loadInvitations(),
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
                    constraints: const BoxConstraints(maxWidth: 960),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.controller.feedbackBanner != null) ...[
                          PrototypeInfoBox(
                            text: widget.controller.feedbackBanner!.message,
                            icon: widget.controller.feedbackBanner!.isError
                                ? Icons.error_outline_rounded
                                : Icons.check_circle_outline_rounded,
                            tone: widget.controller.feedbackBanner!.isError
                                ? PrototypePillTone.danger
                                : PrototypePillTone.info,
                            trailing: IconButton(
                              onPressed:
                                  widget.controller.dismissFeedbackBanner,
                              icon: const Icon(Icons.close_rounded, size: 17),
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                        if (widget.controller.isLoadingInvitations)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 72),
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CircularProgressIndicator(),
                                  SizedBox(height: 14),
                                  Text('Memuat undangan kolaborasi...'),
                                ],
                              ),
                            ),
                          )
                        else if (widget.controller.invitationsError != null &&
                            visible.isEmpty)
                          PrototypeEmptyState(
                            icon: Icons.error_outline_rounded,
                            title: 'Gagal Memuat Undangan',
                            message: widget.controller.invitationsError!,
                            actionLabel: 'Coba Lagi',
                            onAction: () =>
                                widget.controller.loadInvitations(),
                          )
                        else if (visible.isEmpty)
                          PrototypeEmptyState(
                            icon: Icons.mark_email_read_outlined,
                            title: _pendingOnly
                                ? 'Tidak Ada Undangan Tertunda'
                                : 'Belum Ada Undangan Kolaborasi',
                            message: _pendingOnly
                                ? 'Semua undangan kolaborasi Anda sudah ditanggapi atau belum ada undangan baru.'
                                : 'Anda belum pernah menerima undangan berbagi dari pengguna Multi Drive lain.',
                            actionLabel: widget.onOpenSharedWithMe != null
                                ? 'Buka Dibagikan kepada Saya'
                                : null,
                            onAction: widget.onOpenSharedWithMe,
                          )
                        else
                          for (final inv in visible) ...[
                            _InvitationCard(
                              invitation: inv,
                              isResponding:
                                  widget.controller.respondingMemberId ==
                                      inv.memberId,
                              onAccept: inv.isActionablePending
                                  ? () => widget.controller
                                      .acceptInvitation(inv.memberId)
                                  : null,
                              onReject: inv.isActionablePending
                                  ? () => widget.controller
                                      .rejectInvitation(inv.memberId)
                                  : null,
                            ),
                            const SizedBox(height: 10),
                          ],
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
}

class _InvitationCard extends StatelessWidget {
  const _InvitationCard({
    required this.invitation,
    required this.isResponding,
    this.onAccept,
    this.onReject,
  });

  final ReceivedInvitation invitation;
  final bool isResponding;
  final VoidCallback? onAccept;
  final VoidCallback? onReject;

  @override
  Widget build(BuildContext context) {
    final isPending = invitation.isActionablePending;
    final statusLabel = invitation.shareIsActive
        ? invitation.invitationStatus.label
        : 'Dicabut';
    final statusTone = !invitation.shareIsActive
        ? PrototypePillTone.danger
        : switch (invitation.invitationStatus) {
            InvitationStatus.accepted => PrototypePillTone.success,
            InvitationStatus.pending => PrototypePillTone.warning,
            InvitationStatus.rejected => PrototypePillTone.neutral,
            InvitationStatus.revoked => PrototypePillTone.danger,
          };

    return PrototypeCard(
      borderColor: isPending ? AppColors.primary : AppColors.border,
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PrototypeFileIconTile(isFolder: invitation.isFolder, size: 40),
          const SizedBox(width: 14),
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
                      invitation.namaItem,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    PrototypeStatusPill(
                      label: invitation.isFolder ? 'Folder' : 'File',
                      tone: PrototypePillTone.neutral,
                    ),
                    PrototypeStatusPill(
                      label: statusLabel,
                      tone: statusTone,
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  'Owner: ${invitation.ownerName} (${invitation.ownerEmail})',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Akun Asal: ${invitation.accountEmail} · Izin: ${SharePermission.formatSummary(invitation.permissions)} · Diundang ${formatIndonesianDateTime(invitation.invitedAt)}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
                if (onAccept != null || onReject != null) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        key: Key('reject_invite_${invitation.memberId}'),
                        onPressed: isResponding ? null : onReject,
                        icon: const Icon(Icons.close_rounded, size: 16),
                        label: const Text('Tolak'),
                      ),
                      FilledButton.icon(
                        key: Key('accept_invite_${invitation.memberId}'),
                        onPressed: isResponding ? null : onAccept,
                        icon: const Icon(Icons.check_rounded, size: 16),
                        label: Text(isResponding ? 'Memproses...' : 'Terima'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
