import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/errors/app_exceptions.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/file_formatters.dart';
import '../../../../core/widgets/prototype_widgets.dart';
import '../../../file_explorer/domain/drive_file_item.dart';
import '../../../guest_links/application/guest_links_controller.dart';
import '../../../guest_links/domain/guest_link_models.dart';
import '../../application/sharing_controller.dart';
import '../../domain/sharing_models.dart';
import 'manage_access_dialog.dart';
import 'share_item_dialog.dart';

/// Right slide-over drawer (`#layar-12`) for managing access status,
/// collaborators, and Guest download links for a selected owned item.
class AccessAndLinkDrawer extends StatefulWidget {
  const AccessAndLinkDrawer({
    required this.item,
    required this.onClose,
    required this.onChanged,
    this.sharingController,
    this.guestLinksController,
    super.key,
  });

  final DriveFileItem item;
  final VoidCallback onClose;
  final VoidCallback onChanged;
  final SharingController? sharingController;
  final GuestLinksController? guestLinksController;

  @override
  State<AccessAndLinkDrawer> createState() => _AccessAndLinkDrawerState();
}

class _AccessAndLinkDrawerState extends State<AccessAndLinkDrawer> {
  static const int _minClaims = 1;
  static const int _maxClaimsLimit = 10000;

  ItemShareStatus? _shareStatus;
  CreatedGuestLink? _createdLink;
  int _maxClaims = 5;
  late final TextEditingController _maxClaimsController;
  bool _isLoadingStatus = false;
  bool _isMutating = false;
  bool _copied = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _maxClaimsController = TextEditingController(text: '$_maxClaims');
    _loadInitial();
  }

  @override
  void dispose() {
    _maxClaimsController.dispose();
    super.dispose();
  }

  void _setMaxClaims(int value) {
    final clamped = value.clamp(_minClaims, _maxClaimsLimit);
    setState(() {
      _maxClaims = clamped;
      _maxClaimsController.value = TextEditingValue(
        text: '$clamped',
        selection: TextSelection.collapsed(offset: '$clamped'.length),
      );
      _errorMessage = null;
    });
  }

  void _handleMaxClaimsChanged(String raw) {
    final parsed = int.tryParse(raw.trim());
    setState(() {
      if (parsed != null) {
        _maxClaims = parsed.clamp(_minClaims, _maxClaimsLimit);
      }
      _errorMessage = null;
    });
  }

  @override
  void didUpdateWidget(covariant AccessAndLinkDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.compositeId != widget.item.compositeId) {
      _createdLink = null;
      _copied = false;
      _errorMessage = null;
      _loadInitial();
    }
  }

  Future<void> _loadInitial() async {
    final itemId = widget.item.itemId;
    if (itemId == null || itemId.isEmpty) {
      return;
    }
    if (widget.sharingController != null) {
      setState(() => _isLoadingStatus = true);
      try {
        final status =
            await widget.sharingController!.getItemShareStatus(itemId);
        if (mounted) {
          setState(() {
            _shareStatus = status;
            _isLoadingStatus = false;
          });
        }
      } on MultiDriveException catch (e) {
        if (mounted) {
          setState(() {
            _errorMessage = e.userMessage;
            _isLoadingStatus = false;
          });
        }
      } catch (_) {
        if (mounted) {
          setState(() => _isLoadingStatus = false);
        }
      }
    }
    if (widget.guestLinksController != null && !widget.item.isFolder) {
      await widget.guestLinksController!.loadLinks();
      if (mounted) {
        setState(() {});
      }
    }
  }

  Future<void> _setPrivate(bool makePrivate) async {
    final sharing = widget.sharingController;
    final itemId = widget.item.itemId;
    if (sharing == null || itemId == null || itemId.isEmpty || _isMutating) {
      return;
    }
    if (!makePrivate) {
      final shared = await showDialog<bool>(
        context: context,
        builder: (_) => ShareItemDialog(
          item: widget.item,
          sharingController: sharing,
          existingShareId: _shareStatus?.activeShare?.shareId,
        ),
      );
      if (shared == true) {
        widget.onChanged();
        await _loadInitial();
      }
      return;
    }

    setState(() {
      _isMutating = true;
      _errorMessage = null;
    });
    try {
      final updated = await sharing.setItemPrivateStatus(
        itemId: itemId,
        isPrivate: true,
      );
      if (!mounted) return;
      setState(() => _shareStatus = updated);
      widget.onChanged();
    } on MultiDriveException catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.userMessage);
    } finally {
      if (mounted) setState(() => _isMutating = false);
    }
  }

  Future<void> _openManageCollaborators() async {
    final sharing = widget.sharingController;
    if (sharing == null) return;
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => ManageAccessDialog(
        item: widget.item,
        sharingController: sharing,
      ),
    );
    if (changed == true) {
      widget.onChanged();
      await _loadInitial();
    }
  }

  Future<void> _createGuestLink() async {
    final guestLinks = widget.guestLinksController;
    final itemId = widget.item.itemId;
    if (guestLinks == null || itemId == null || itemId.isEmpty || _isMutating) {
      return;
    }
    final parsed = int.tryParse(_maxClaimsController.text.trim());
    if (parsed == null || parsed < _minClaims || parsed > _maxClaimsLimit) {
      setState(() {
        _errorMessage =
            'Masukkan batas jumlah pengakses antara 1 hingga 10.000.';
      });
      return;
    }
    setState(() {
      _maxClaims = parsed;
      _isMutating = true;
      _errorMessage = null;
      _copied = false;
    });
    try {
      final created = await guestLinks.createGuestLink(
        itemId: itemId,
        maxClaims: parsed,
      );
      if (!mounted) return;
      setState(() => _createdLink = created);
      widget.onChanged();
    } on MultiDriveException catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.userMessage);
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Gagal membuat tautan unduhan: $e');
    } finally {
      if (mounted) setState(() => _isMutating = false);
    }
  }

  Future<void> _revokeGuestLink(GuestLinkSummary link) async {
    final guestLinks = widget.guestLinksController;
    if (guestLinks == null || _isMutating) return;
    setState(() {
      _isMutating = true;
      _errorMessage = null;
    });
    try {
      await guestLinks.revokeLink(link.linkId);
      if (!mounted) return;
      setState(() {
        if (_createdLink?.linkId == link.linkId) {
          _createdLink = null;
        }
      });
      widget.onChanged();
    } on MultiDriveException catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.userMessage);
    } finally {
      if (mounted) setState(() => _isMutating = false);
    }
  }

  Future<void> _copyUrl(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final isPrivate = _shareStatus?.isPrivate ?? widget.item.isPrivate;
    final activeShare = _shareStatus?.activeShare;
    final members = activeShare?.members ?? const <ShareMemberInfo>[];
    final guestLinks = widget.guestLinksController;
    GuestLinkSummary? activeGuestLink;
    if (guestLinks != null && widget.item.itemId != null) {
      for (final l in guestLinks.links) {
        if (l.itemId == widget.item.itemId && l.isActive) {
          activeGuestLink = l;
          break;
        }
      }
    }
    final displayLink = _createdLink ?? activeGuestLink;
    final resolvedPublicUrl = _createdLink?.publicUrl ??
        (displayLink != null ? guestLinks?.publicUrlFor(displayLink) : null);
    final hasPublicUrl =
        resolvedPublicUrl != null && resolvedPublicUrl.isNotEmpty;
    final itemMeta = widget.item.isFolder
        ? '${widget.item.provider.displayName} · Folder'
        : '${widget.item.provider.displayName} · ${FileFormatters.formatSize(widget.item.sizeBytes)}';

    return Material(
      color: Colors.transparent,
      child: Container(
        key: const Key('access_and_link_drawer'),
        width: AppSpacing.drawerWidth,
        height: double.infinity,
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border(
            left: BorderSide(color: AppColors.divider),
          ),
          boxShadow: [
            BoxShadow(
              color: Color(0x180F172A),
              blurRadius: 16,
              offset: Offset(-4, 0),
            ),
          ],
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 12, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Akses & tautan',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const Key('close_access_drawer_button'),
                    tooltip: 'Tutup panel',
                    onPressed: widget.onClose,
                    icon: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: AppColors.divider),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(AppRadii.card),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Row(
                        children: [
                          PrototypeFileIconTile(
                            isFolder: widget.item.isFolder,
                            size: 36,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  itemMeta,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: AppColors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_errorMessage != null) ...[
                      const SizedBox(height: 12),
                      PrototypeInfoBox(
                        text: _errorMessage!,
                        icon: Icons.error_outline_rounded,
                        tone: PrototypePillTone.danger,
                      ),
                    ],
                    if (widget.sharingController != null) ...[
                      const SizedBox(height: 18),
                      Text(
                        'Status akses',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        height: 36,
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(AppRadii.pill),
                          border: Border.all(color: AppColors.primary),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: _AccessToggleSegment(
                                label: 'Privat',
                                selected: isPrivate,
                                onTap: _isMutating || isPrivate
                                    ? null
                                    : () => _setPrivate(true),
                              ),
                            ),
                            Expanded(
                              child: _AccessToggleSegment(
                                label: 'Dibagikan',
                                selected: !isPrivate,
                                onTap: _isMutating
                                    ? null
                                    : () => _setPrivate(false),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        isPrivate
                            ? 'Hanya Anda dan pengguna yang diberi izin dapat membuka.'
                            : '${members.length} kolaborator memiliki akses ke item ini.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textMuted,
                          height: 1.4,
                        ),
                      ),
                      const SizedBox(height: 10),
                      if (_isLoadingStatus)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: LinearProgressIndicator(minHeight: 3),
                        )
                      else
                        OutlinedButton.icon(
                          key: const Key('drawer_manage_collaborators_button'),
                          onPressed:
                              _isMutating ? null : _openManageCollaborators,
                          icon: const Icon(
                            Icons.group_add_outlined,
                            size: 17,
                          ),
                          label: Text(
                            members.isEmpty
                                ? 'Undang Kolaborator'
                                : 'Kelola Kolaborator (${members.length})',
                          ),
                        ),
                    ],
                    if (!widget.item.isFolder &&
                        widget.guestLinksController != null) ...[
                      const SizedBox(height: 20),
                      Divider(height: 1, color: AppColors.divider),
                      const SizedBox(height: 16),
                      Text(
                        'Tautan unduhan untuk Guest (tanpa akun)',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Batas jumlah pengakses',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textMuted,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(AppRadii.control),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 56,
                              child: TextField(
                                key: const Key('drawer_max_claims_input'),
                                controller: _maxClaimsController,
                                enabled: !_isMutating,
                                keyboardType: TextInputType.number,
                                inputFormatters: <TextInputFormatter>[
                                  FilteringTextInputFormatter.digitsOnly,
                                ],
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: AppColors.textPrimary,
                                ),
                                decoration: const InputDecoration(
                                  isDense: true,
                                  filled: false,
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                  disabledBorder: InputBorder.none,
                                  contentPadding:
                                      EdgeInsets.symmetric(vertical: 4),
                                ),
                                onChanged: _handleMaxClaimsChanged,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                'orang',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: AppColors.textMuted,
                                ),
                              ),
                            ),
                            _StepperButton(
                              icon: Icons.remove_rounded,
                              onPressed: _isMutating || _maxClaims <= _minClaims
                                  ? null
                                  : () {
                                      final current = int.tryParse(
                                            _maxClaimsController.text.trim(),
                                          ) ??
                                          _maxClaims;
                                      _setMaxClaims(current - 1);
                                    },
                            ),
                            const SizedBox(width: 6),
                            _StepperButton(
                              icon: Icons.add_rounded,
                              onPressed:
                                  _isMutating || _maxClaims >= _maxClaimsLimit
                                      ? null
                                      : () {
                                          final current = int.tryParse(
                                                _maxClaimsController.text
                                                    .trim(),
                                              ) ??
                                              _maxClaims;
                                          _setMaxClaims(current + 1);
                                        },
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 40,
                        child: FilledButton(
                          key: const Key('drawer_create_guest_link_button'),
                          onPressed: _isMutating ? null : _createGuestLink,
                          child: Text(
                            _isMutating
                                ? 'Membuat tautan...'
                                : 'Buat tautan unduhan',
                          ),
                        ),
                      ),
                      if (displayLink != null) ...[
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: AppColors.surface,
                            borderRadius: BorderRadius.circular(AppRadii.card),
                            border: Border.all(color: AppColors.success),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Tautan aktif',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.success,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.mutedSurface,
                                        borderRadius: BorderRadius.circular(
                                          AppRadii.control,
                                        ),
                                        border: Border.all(
                                          color: AppColors.divider,
                                        ),
                                      ),
                                      child: Text(
                                        resolvedPublicUrl ??
                                            'Tautan aktif (${displayLink.namaItem})',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: AppColors.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Tooltip(
                                    message: hasPublicUrl
                                        ? (_copied ? 'Tersalin' : 'Salin tautan')
                                        : 'Tautan lama tidak tersimpan di perangkat ini. Buat tautan baru untuk menyalinnya.',
                                    child: OutlinedButton(
                                      key: const Key(
                                        'drawer_copy_guest_link_button',
                                      ),
                                      style: OutlinedButton.styleFrom(
                                        backgroundColor: hasPublicUrl
                                            ? AppColors.primarySoftTint
                                            : AppColors.mutedSurface,
                                        foregroundColor: hasPublicUrl
                                            ? AppColors.primary
                                            : AppColors.textMuted,
                                        side: BorderSide(
                                          color: hasPublicUrl
                                              ? AppColors.softBlueBorder
                                              : AppColors.divider,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 8,
                                        ),
                                      ),
                                      onPressed: hasPublicUrl
                                          ? () => _copyUrl(resolvedPublicUrl)
                                          : null,
                                      child: Text(_copied ? 'Tersalin' : 'Salin'),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Terpakai ${displayLink.jumlahUnduhan} dari ${displayLink.batasUnduhan} pengakses',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: AppColors.textMuted,
                                ),
                              ),
                              const SizedBox(height: 6),
                              InkWell(
                                key: const Key('drawer_revoke_guest_link_button'),
                                onTap: _isMutating
                                    ? null
                                    : () => _revokeGuestLink(displayLink),
                                child: Padding(
                                  padding: EdgeInsets.symmetric(vertical: 2),
                                  child: Text(
                                    'Nonaktifkan tautan',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.danger,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AccessToggleSegment extends StatelessWidget {
  const _AccessToggleSegment({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.primary : Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadii.pill),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.pill),
        onTap: onTap,
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: selected ? Colors.white : AppColors.primary,
            ),
          ),
        ),
      ),
    );
  }
}

class _StepperButton extends StatelessWidget {
  const _StepperButton({
    required this.icon,
    required this.onPressed,
  });

  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.mutedSurface,
      borderRadius: BorderRadius.circular(4),
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: onPressed,
        child: SizedBox(
          width: 26,
          height: 26,
          child: Icon(
            icon,
            size: 16,
            color: onPressed == null
                ? AppColors.border
                : AppColors.textPrimary,
          ),
        ),
      ),
    );
  }
}
