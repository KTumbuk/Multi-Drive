import 'package:material_ui/material_ui.dart';

import '../../../../core/errors/app_exceptions.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/prototype_widgets.dart';
import '../../../connected_drives/presentation/date_time_formatter.dart';
import '../../../file_explorer/domain/drive_file_item.dart';
import '../../application/sharing_controller.dart';
import '../../domain/sharing_models.dart';
import 'share_item_dialog.dart';

/// Dialog "Kelola Akses" & "Lihat Kolaborator" for an Owner's file or folder.
class ManageAccessDialog extends StatefulWidget {
  const ManageAccessDialog({
    required this.item,
    required this.sharingController,
    super.key,
  });

  final DriveFileItem item;
  final SharingController sharingController;

  @override
  State<ManageAccessDialog> createState() => _ManageAccessDialogState();
}

class _ManageAccessDialogState extends State<ManageAccessDialog> {
  ItemShareStatus? _status;
  bool _isLoading = true;
  bool _isMutating = false;
  bool _didChange = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    final itemId = widget.item.itemId;
    if (itemId == null || itemId.isEmpty) {
      setState(() {
        _isLoading = false;
        _errorMessage = 'Metadata item belum tersedia di server.';
      });
      return;
    }
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final status = await widget.sharingController.getItemShareStatus(itemId);
      if (!mounted) return;
      setState(() {
        _status = status;
        _isLoading = false;
      });
    } on MultiDriveException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.userMessage;
        _isLoading = false;
      });
    }
  }

  Future<void> _inviteMore() async {
    final invited = await showDialog<bool>(
      context: context,
      builder: (_) => ShareItemDialog(
        item: widget.item,
        sharingController: widget.sharingController,
        existingShareId: _status?.activeShare?.shareId,
      ),
    );
    if (invited == true) {
      _didChange = true;
      await _loadStatus();
    }
  }

  Future<void> _editMemberPermissions(ShareMemberInfo member) async {
    final isFolder = widget.item.isFolder;
    var allowUpload = member.permissions.contains(SharePermission.upload);
    var allowDelete = member.permissions.contains(SharePermission.delete);

    final updated = await showDialog<List<SharePermission>>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text('Ubah Izin — ${member.nama}'),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      member.email,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    const CheckboxListTile(
                      value: true,
                      onChanged: null,
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('Lihat & Unduh (wajib)'),
                    ),
                    if (isFolder) ...[
                      CheckboxListTile(
                        value: allowUpload,
                        onChanged: (v) =>
                            setDialogState(() => allowUpload = v ?? false),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Unggah ke Folder'),
                      ),
                      CheckboxListTile(
                        value: allowDelete,
                        onChanged: (v) =>
                            setDialogState(() => allowDelete = v ?? false),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Hapus Isi Folder'),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Batal'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(
                    <SharePermission>[
                      SharePermission.view,
                      if (isFolder && allowUpload) SharePermission.upload,
                      if (isFolder && allowDelete) SharePermission.delete,
                    ],
                  ),
                  child: const Text('Simpan Izin'),
                ),
              ],
            );
          },
        );
      },
    );

    if (updated == null || _status?.activeShare == null) return;
    await _runMutation(() async {
      await widget.sharingController.updateCollaboratorPermissions(
        shareId: _status!.activeShare!.shareId,
        memberId: member.memberId,
        permissions: updated,
      );
    });
  }

  Future<void> _removeMember(ShareMemberInfo member) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Hapus Akses Kolaborator?'),
        content: Text(
          '${member.nama} (${member.email}) akan segera kehilangan akses ke "${widget.item.name}".',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Hapus Akses'),
          ),
        ],
      ),
    );
    if (confirmed != true || _status?.activeShare == null) return;

    await _runMutation(() async {
      await widget.sharingController.removeCollaborator(
        shareId: _status!.activeShare!.shareId,
        memberId: member.memberId,
      );
    });
  }

  Future<void> _makePrivate() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Jadikan Privat?'),
        content: Text(
          'Semua kolaborator pada "${widget.item.name}" akan dicabut aksesnya dan item kembali berstatus Privat.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Jadikan Privat'),
          ),
        ],
      ),
    );
    if (confirmed != true || _status == null) return;

    await _runMutation(() async {
      await widget.sharingController.setItemPrivateStatus(
        itemId: _status!.itemId,
        isPrivate: true,
      );
    });
  }

  Future<void> _runMutation(Future<void> Function() action) async {
    setState(() {
      _isMutating = true;
      _errorMessage = null;
    });
    try {
      await action();
      _didChange = true;
      await _loadStatus();
    } on MultiDriveException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.userMessage;
      });
    } finally {
      if (mounted) {
        setState(() => _isMutating = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isPrivate = _status?.isPrivate ?? widget.item.isPrivate;
    final activeShare = _status?.activeShare;
    final members = activeShare?.members ?? const <ShareMemberInfo>[];

    return AlertDialog(
      title: const Text('Kelola Akses & Kolaborator'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540, maxHeight: 520),
        child: _isLoading
            ? const SizedBox(
                height: 160,
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerHighest.withValues(
                          alpha: 0.4,
                        ),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: colorScheme.outlineVariant),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            isPrivate
                                ? Icons.lock_outline_rounded
                                : Icons.people_outline_rounded,
                            color: isPrivate
                                ? colorScheme.onSurfaceVariant
                                : colorScheme.primary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.item.name,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  isPrivate
                                      ? 'Status: Privat (hanya Anda yang dapat mengakses)'
                                      : 'Status: Dibagikan (${members.where((m) => m.isActiveOrPending).length} kolaborator)',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonalIcon(
                            onPressed: _isMutating ? null : _inviteMore,
                            icon: const Icon(
                              Icons.person_add_alt_1_outlined,
                              size: 17,
                            ),
                            label: const Text('Undang'),
                          ),
                        ],
                      ),
                    ),
                    if (_errorMessage != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colorScheme.errorContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          _errorMessage!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    if (members.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 20),
                        child: Text(
                          'Belum ada kolaborator yang diundang untuk item ini.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    else
                      for (final member in members) ...[
                        _MemberAccessTile(
                          member: member,
                          isBusy: _isMutating,
                          onEditPermissions: member.isActiveOrPending
                              ? () => _editMemberPermissions(member)
                              : null,
                          onRemove: member.isActiveOrPending
                              ? () => _removeMember(member)
                              : null,
                        ),
                        const SizedBox(height: 8),
                      ],
                  ],
                ),
              ),
      ),
      actions: [
        if (!isPrivate)
          TextButton.icon(
            key: const Key('manage_access_make_private_button'),
            onPressed: _isMutating ? null : _makePrivate,
            icon: Icon(
              Icons.lock_outline_rounded,
              size: 17,
              color: colorScheme.error,
            ),
            label: Text(
              'Jadikan Privat',
              style: TextStyle(color: colorScheme.error),
            ),
          ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_didChange),
          child: const Text('Tutup'),
        ),
      ],
    );
  }
}

class _MemberAccessTile extends StatelessWidget {
  const _MemberAccessTile({
    required this.member,
    required this.isBusy,
    this.onEditPermissions,
    this.onRemove,
  });

  final ShareMemberInfo member;
  final bool isBusy;
  final VoidCallback? onEditPermissions;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final tone = switch (member.invitationStatus) {
      InvitationStatus.accepted => PrototypePillTone.success,
      InvitationStatus.pending => PrototypePillTone.warning,
      InvitationStatus.rejected ||
      InvitationStatus.revoked =>
        PrototypePillTone.neutral,
    };

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 16,
            backgroundColor: AppColors.avatarBg,
            child: Text(
              member.nama.trim().isNotEmpty
                  ? member.nama.trim()[0].toUpperCase()
                  : 'K',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.primary,
              ),
            ),
          ),
          const SizedBox(width: 10),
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
                      member.nama,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    PrototypeStatusPill(
                      label: member.invitationStatus.label,
                      tone: tone,
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  member.email,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Izin: ${SharePermission.formatSummary(member.permissions)} · Diundang ${formatIndonesianDateTime(member.invitedAt)}',
                  style: TextStyle(
                    fontSize: 11,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          if (onEditPermissions != null)
            IconButton(
              tooltip: 'Ubah Izin',
              onPressed: isBusy ? null : onEditPermissions,
              icon: Icon(
                Icons.tune_rounded,
                size: 18,
                color: AppColors.textSecondary,
              ),
            ),
          if (onRemove != null)
            IconButton(
              tooltip: 'Hapus Akses',
              onPressed: isBusy ? null : onRemove,
              icon: Icon(
                Icons.person_remove_outlined,
                size: 18,
                color: AppColors.danger,
              ),
            ),
        ],
      ),
    );
  }
}
