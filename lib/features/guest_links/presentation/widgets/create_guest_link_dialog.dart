import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/errors/app_exceptions.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/prototype_widgets.dart';
import '../../../file_explorer/domain/drive_file_item.dart';
import '../../application/guest_links_controller.dart';
import '../../domain/guest_link_models.dart';

/// Dialog for an Owner to generate a shareable Guest download link for a file.
class CreateGuestLinkDialog extends StatefulWidget {
  const CreateGuestLinkDialog({
    required this.item,
    required this.controller,
    super.key,
  });

  final DriveFileItem item;
  final GuestLinksController controller;

  @override
  State<CreateGuestLinkDialog> createState() => _CreateGuestLinkDialogState();
}

class _CreateGuestLinkDialogState extends State<CreateGuestLinkDialog> {
  final TextEditingController _maxClaimsController =
      TextEditingController(text: '3');
  bool _isSubmitting = false;
  String? _errorText;
  CreatedGuestLink? _created;
  bool _copied = false;

  @override
  void dispose() {
    _maxClaimsController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final parsed = int.tryParse(_maxClaimsController.text.trim());
    if (parsed == null || parsed < 1 || parsed > 10000) {
      setState(() {
        _errorText = 'Masukkan angka batas klaim antara 1 hingga 10.000.';
      });
      return;
    }

    setState(() {
      _isSubmitting = true;
      _errorText = null;
    });

    try {
      final itemId = widget.item.itemId;
      if (itemId == null || itemId.isEmpty) {
        throw const InvalidOperationException('ID item tidak tersedia.');
      }
      final created = await widget.controller.createGuestLink(
        itemId: itemId,
        maxClaims: parsed,
      );
      if (!mounted) return;
      setState(() {
        _created = created;
      });
    } on MultiDriveException catch (e) {
      if (!mounted) return;
      setState(() => _errorText = e.userMessage);
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorText = 'Gagal membuat tautan Guest: $e');
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  Future<void> _copyLink() async {
    final link = _created;
    if (link == null) return;
    await Clipboard.setData(ClipboardData(text: link.publicUrl));
    if (!mounted) return;
    setState(() {
      _copied = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        _created == null ? 'Buat Tautan Guest' : 'Tautan Guest Siap Dibagikan',
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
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
                    const PrototypeFileIconTile(isFolder: false, size: 36),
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
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${widget.item.typeLabel} · ${widget.item.accountEmail}',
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
              const SizedBox(height: 14),
              if (_created == null) ...[
                TextField(
                  key: const Key('guest_link_max_claims_field'),
                  controller: _maxClaimsController,
                  enabled: !_isSubmitting,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    labelText: 'Batas Maksimal Klaim Guest',
                    hintText: 'Contoh: 5',
                    helperText:
                        'Menghitung jumlah klaim Guest yang diterima, bukan kunjungan halaman.',
                    isDense: true,
                  ),
                ),
                if (_errorText != null) ...[
                  const SizedBox(height: 12),
                  PrototypeInfoBox(
                    text: _errorText!,
                    icon: Icons.error_outline_rounded,
                    tone: PrototypePillTone.danger,
                  ),
                ],
              ] else ...[
                Text(
                  'Batas klaim: ${_created!.batasUnduhan} klaim Guest',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.mutedSurface,
                    borderRadius: BorderRadius.circular(AppRadii.control),
                    border: Border.all(color: AppColors.divider),
                  ),
                  child: SelectableText(
                    _created!.publicUrl,
                    key: const Key('guest_link_generated_url'),
                    style: TextStyle(
                      fontSize: 12,
                      fontFamily: 'monospace',
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                const PrototypeInfoBox(
                  text:
                      'Salin tautan ini sekarang. Demi keamanan, tautan penuh hanya ditampilkan sekali saat dibuat.',
                  icon: Icons.info_outline_rounded,
                  tone: PrototypePillTone.warning,
                ),
                if (_copied) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Tautan berhasil disalin ke papan klip.',
                    key: Key('guest_link_copied_feedback'),
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.successDark,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (_created == null) ...[
          OutlinedButton(
            onPressed:
                _isSubmitting ? null : () => Navigator.of(context).pop(),
            child: const Text('Batal'),
          ),
          FilledButton.icon(
            key: const Key('guest_link_create_submit_button'),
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
                : const Icon(Icons.link_rounded, size: 17),
            label: Text(_isSubmitting ? 'Membuat...' : 'Buat Tautan Guest'),
          ),
        ] else ...[
          OutlinedButton.icon(
            key: const Key('guest_link_copy_button'),
            onPressed: _copyLink,
            icon: Icon(
              _copied ? Icons.check_rounded : Icons.copy_rounded,
              size: 16,
            ),
            label: Text(_copied ? 'Tersalin' : 'Salin Tautan'),
          ),
          FilledButton(
            key: const Key('guest_link_done_button'),
            onPressed: () => Navigator.of(context).pop(_created),
            child: const Text('Selesai'),
          ),
        ],
      ],
    );
  }
}
