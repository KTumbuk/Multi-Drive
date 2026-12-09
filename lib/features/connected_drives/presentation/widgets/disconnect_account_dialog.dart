import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/prototype_widgets.dart';
import '../../domain/drive_account.dart';

/// Confirmation dialog explaining the safe impact of disconnecting an account.
class DisconnectAccountDialog extends StatelessWidget {
  const DisconnectAccountDialog({
    required this.account,
    super.key,
  });

  final DriveAccount account;

  static Future<bool> show(BuildContext context, DriveAccount account) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => DisconnectAccountDialog(account: account),
    );
    return result ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final isBackend = account.isBackendManaged;

    return AlertDialog(
      icon: Icon(
        Icons.link_off_rounded,
        color: AppColors.danger,
        size: 28,
      ),
      title: Text(
        isBackend
            ? 'Putuskan Koneksi ${account.provider.displayName}?'
            : 'Lepas Akun ${account.provider.displayName}?',
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.mutedSurface,
                borderRadius: BorderRadius.circular(AppRadii.card),
                border: Border.all(color: AppColors.divider),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (account.displayName != null &&
                      account.displayName!.trim().isNotEmpty)
                    Text(
                      account.displayName!,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  Text(
                    account.accountEmail,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              isBackend
                  ? 'Tindakan ini hanya menghapus koneksi dan kredensial terenkripsi '
                      'akun ini dari akun Multi Drive Anda di server.'
                  : 'Tindakan ini hanya menghapus koneksi dan kredensial OAuth lokal '
                      'akun ini dari Multi Drive dan Windows Credential Manager.',
              style: TextStyle(
                fontSize: 13,
                color: AppColors.textBody,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 10),
            const PrototypeInfoBox(
              text:
                  'File di Google Drive Anda tidak akan dihapus, dan akun cloud lain yang terhubung tidak akan terpengaruh.',
              icon: Icons.shield_outlined,
              tone: PrototypePillTone.info,
            ),
          ],
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Batal'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.danger,
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(isBackend ? 'Putuskan Koneksi' : 'Lepas Akun'),
        ),
      ],
    );
  }
}
