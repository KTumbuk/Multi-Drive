import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';

/// Actionable setup notice shown when local Google OAuth credentials are absent.
class OAuthSetupBanner extends StatelessWidget {
  const OAuthSetupBanner({
    required this.issueMessage,
    super.key,
  });

  final String issueMessage;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.warningBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.settings_outlined,
            color: AppColors.warningText,
            size: 22,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Konfigurasi Google OAuth Diperlukan',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.warningText,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  issueMessage,
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.warningText,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Lihat panduan langkah demi langkah di README.md bagian '
                  '"Konfigurasi Google OAuth Desktop" (aktifkan Google Drive API '
                  'dan buat OAuth Client ID bertipe Desktop app).',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.warningText,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
