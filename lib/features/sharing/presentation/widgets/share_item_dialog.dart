import 'package:material_ui/material_ui.dart';

import '../../../../core/errors/app_exceptions.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/prototype_widgets.dart';
import '../../../file_explorer/domain/drive_file_item.dart';
import '../../application/sharing_controller.dart';
import '../../domain/sharing_models.dart';

/// Dialog "Bagikan" (`#layar-13`) for inviting a registered Multi Drive user.
class ShareItemDialog extends StatefulWidget {
  const ShareItemDialog({
    required this.item,
    required this.sharingController,
    this.existingShareId,
    super.key,
  });

  final DriveFileItem item;
  final SharingController sharingController;
  final String? existingShareId;

  @override
  State<ShareItemDialog> createState() => _ShareItemDialogState();
}

class _ShareItemDialogState extends State<ShareItemDialog> {
  final TextEditingController _emailController = TextEditingController();
  bool _allowUpload = false;
  bool _allowDelete = false;
  bool _isSubmitting = false;
  String? _errorMessage;

  static final RegExp _emailRegex = RegExp(
    r'^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$',
  );

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  List<SharePermission> get _selectedPermissions => <SharePermission>[
        SharePermission.view,
        if (widget.item.isFolder && _allowUpload) SharePermission.upload,
        if (widget.item.isFolder && _allowDelete) SharePermission.delete,
      ];

  Future<void> _submit() async {
    final email = _emailController.text.trim().toLowerCase();
    if (email.isEmpty || !_emailRegex.hasMatch(email)) {
      setState(() {
        _errorMessage = 'Masukkan alamat email pengguna Multi Drive yang valid.';
      });
      return;
    }

    final itemId = widget.item.itemId;
    if (itemId == null || itemId.isEmpty) {
      setState(() {
        _errorMessage =
            'Metadata item belum tersinkronisasi. Segarkan daftar file terlebih dahulu.';
      });
      return;
    }

    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      if (widget.existingShareId != null &&
          widget.existingShareId!.isNotEmpty) {
        await widget.sharingController.inviteCollaborator(
          shareId: widget.existingShareId!,
          email: email,
          permissions: _selectedPermissions,
        );
      } else {
        await widget.sharingController.createShareAndInvite(
          itemId: itemId,
          recipientEmail: email,
          permissions: _selectedPermissions,
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on MultiDriveException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.userMessage;
        _isSubmitting = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Gagal mengirim undangan kolaborasi.';
        _isSubmitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isFolder = widget.item.isFolder;

    return AlertDialog(
      title: Row(
        children: [
          Expanded(
            child: Text(
              'Bagikan ${isFolder ? 'Folder' : 'File'}',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Tutup',
            onPressed:
                _isSubmitting ? null : () => Navigator.of(context).pop(false),
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: AppColors.textMuted,
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.subtleSurface,
                  borderRadius: BorderRadius.circular(AppRadii.card),
                  border: Border.all(color: AppColors.divider),
                ),
                child: Row(
                  children: [
                    PrototypeFileIconTile(isFolder: isFolder, size: 36),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.item.name,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Status saat ini: ${widget.item.isPrivate ? 'Privat' : 'Dibagikan'} · ${widget.item.accountEmail}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: AppColors.textMuted,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Email Kolaborator Terdaftar',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                key: const Key('share_recipient_email_field'),
                controller: _emailController,
                enabled: !_isSubmitting,
                keyboardType: TextInputType.emailAddress,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'kolaborator@contoh.com',
                  isDense: true,
                  prefixIcon: Icon(Icons.person_add_alt_1_outlined, size: 18),
                ),
                onSubmitted: (_) => _isSubmitting ? null : _submit(),
              ),
              const SizedBox(height: 14),
              Text(
                'Izin',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              CheckboxListTile(
                value: true,
                onChanged: null,
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text(
                  'Lihat & Unduh (wajib)',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                ),
                subtitle: Text(
                  'Kolaborator dapat melihat item dan mengunduh file yang diizinkan.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
                ),
              ),
              if (isFolder) ...[
                CheckboxListTile(
                  key: const Key('share_perm_upload_checkbox'),
                  value: _allowUpload,
                  onChanged: _isSubmitting
                      ? null
                      : (v) => setState(() => _allowUpload = v ?? false),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    'Unggah ke Folder',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                  subtitle: Text(
                    'Mengizinkan kolaborator mengunggah file dan membuat subfolder di dalam folder ini.',
                    style:
                        TextStyle(fontSize: 11.5, color: AppColors.textMuted),
                  ),
                ),
                CheckboxListTile(
                  key: const Key('share_perm_delete_checkbox'),
                  value: _allowDelete,
                  onChanged: _isSubmitting
                      ? null
                      : (v) => setState(() => _allowDelete = v ?? false),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    'Hapus Isi Folder',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                  subtitle: Text(
                    'Mengizinkan kolaborator menghapus file/subfolder di dalam folder bersama ini.',
                    style:
                        TextStyle(fontSize: 11.5, color: AppColors.textMuted),
                  ),
                ),
                if (_allowDelete)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: PrototypeInfoBox(
                      text:
                          'Perhatian: Izin Hapus memungkinkan kolaborator memindahkan file di dalam folder ini ke Sampah cloud Anda.',
                      icon: Icons.warning_amber_rounded,
                      tone: PrototypePillTone.danger,
                    ),
                  ),
              ] else
                Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(
                    'Untuk file tunggal, kolaborator hanya mendapatkan izin Lihat & Unduh.',
                    style: TextStyle(fontSize: 12, color: AppColors.textMuted),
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
            ],
          ),
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed:
              _isSubmitting ? null : () => Navigator.of(context).pop(false),
          child: const Text('Batal'),
        ),
        FilledButton.icon(
          key: const Key('share_invite_submit_button'),
          onPressed: _isSubmitting ? null : _submit,
          icon: _isSubmitting
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.send_rounded, size: 16),
          label: Text(_isSubmitting ? 'Mengundang...' : 'Undang Kolaborator'),
        ),
      ],
    );
  }
}
