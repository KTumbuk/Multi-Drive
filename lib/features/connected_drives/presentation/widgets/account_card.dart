import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/file_formatters.dart';
import '../../../../core/widgets/prototype_widgets.dart';
import '../../domain/drive_account.dart';
import '../date_time_formatter.dart';

/// Displays one independently connected cloud drive account (`#layar-4`).
class AccountCard extends StatelessWidget {
  const AccountCard({
    required this.account,
    required this.isBusy,
    required this.isAuthInProgress,
    required this.isOAuthConfigured,
    required this.onVerify,
    required this.onReauthorize,
    required this.onDisconnect,
    super.key,
  });

  final DriveAccount account;
  final bool isBusy;
  final bool isAuthInProgress;
  final bool isOAuthConfigured;
  final VoidCallback onVerify;
  final VoidCallback onReauthorize;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    final (String statusLabel, PrototypePillTone statusTone) =
        switch (account.connectionStatus) {
      DriveConnectionStatus.connected => ('Terhubung', PrototypePillTone.success),
      DriveConnectionStatus.needsAuth =>
        ('Perlu Otorisasi Ulang', PrototypePillTone.warning),
      DriveConnectionStatus.disconnected =>
        ('Terputus', PrototypePillTone.neutral),
      DriveConnectionStatus.connectionFailed =>
        ('Gagal Terhubung', PrototypePillTone.danger),
    };

    final needsReauthAction =
        account.connectionStatus == DriveConnectionStatus.needsAuth ||
            account.connectionStatus == DriveConnectionStatus.disconnected;
    final disconnectLabel =
        account.isBackendManaged ? 'Putuskan Koneksi' : 'Lepas Akun';
    final quotaText = _formatQuota(account);
    final total = account.kapasitasTotal;
    final used = account.kapasitasTerpakai;
    final quotaFraction = (total != null && total > 0 && used != null)
        ? (used / total).clamp(0.0, 1.0)
        : null;

    return PrototypeCard(
      padding: const EdgeInsets.all(16),
      borderColor: account.connectionStatus == DriveConnectionStatus.connected
          ? AppColors.border
          : (statusTone == PrototypePillTone.warning
              ? AppColors.warningBorder
              : AppColors.dangerStrongBorder),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PrototypeProviderIconTile(
                provider: account.provider,
                size: 42,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 10,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          account.accountEmail,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        PrototypeStatusPill(
                          label: statusLabel,
                          tone: statusTone,
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      children: [
                        Text(
                          account.provider.displayName,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: AppColors.textMuted,
                          ),
                        ),
                        if (account.displayName != null &&
                            account.displayName!.trim().isNotEmpty)
                          Text(
                            account.displayName!,
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.textMuted,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (quotaFraction != null || quotaText != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: PrototypeQuotaBar(fraction: quotaFraction),
                ),
                if (quotaText != null) ...[
                  const SizedBox(width: 14),
                  Text(
                    quotaText,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textMuted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ],
            ),
          ],
          const SizedBox(height: 12),
          if (isBusy)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 10),
                  Text(
                    'Memproses akun...',
                    style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
                  ),
                ],
              ),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (needsReauthAction)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: AppColors.primarySoftTint,
                      foregroundColor: AppColors.primary,
                      side: BorderSide(color: AppColors.softBlueBorder),
                    ),
                    onPressed: isAuthInProgress || !isOAuthConfigured
                        ? null
                        : onReauthorize,
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Otorisasi Ulang'),
                  )
                else if (account.isBackendManaged)
                  OutlinedButton.icon(
                    onPressed: isAuthInProgress || !isOAuthConfigured
                        ? null
                        : onReauthorize,
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Otorisasi Ulang'),
                  ),
                OutlinedButton.icon(
                  onPressed: !isOAuthConfigured ? null : onVerify,
                  icon: const Icon(Icons.verified_user_outlined, size: 16),
                  label: const Text('Verifikasi'),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: AppColors.dangerBg,
                    foregroundColor: AppColors.danger,
                    side: BorderSide(color: AppColors.dangerBorder),
                  ),
                  onPressed: onDisconnect,
                  icon: const Icon(Icons.link_off_rounded, size: 16),
                  label: Text(disconnectLabel),
                ),
              ],
            ),
          const SizedBox(height: 12),
          Divider(height: 1, color: AppColors.divider),
          const SizedBox(height: 10),
          Wrap(
            spacing: 18,
            runSpacing: 6,
            children: [
              _MetadataItem(
                icon: Icons.calendar_today_outlined,
                label:
                    'Terhubung sejak: ${formatIndonesianDateTime(account.connectedAt)}',
              ),
              _MetadataItem(
                icon: Icons.verified_outlined,
                label: account.lastVerifiedAt != null
                    ? 'Terakhir diverifikasi: ${formatIndonesianDateTime(account.lastVerifiedAt!)}'
                    : 'Belum pernah diverifikasi ulang',
              ),
              _MetadataItem(
                icon: Icons.lock_outline_rounded,
                label: account.isBackendManaged
                    ? 'Kredensial terenkripsi di server Multi Drive'
                    : 'Token di Windows Credential Manager',
              ),
            ],
          ),
          if (account.lastErrorMessage != null &&
              account.lastErrorMessage!.trim().isNotEmpty &&
              account.connectionStatus != DriveConnectionStatus.connected) ...[
            const SizedBox(height: 12),
            PrototypeInfoBox(
              text: account.lastErrorMessage!,
              icon: statusTone == PrototypePillTone.warning
                  ? Icons.warning_amber_rounded
                  : Icons.error_outline_rounded,
              tone: statusTone,
            ),
          ],
        ],
      ),
    );
  }

  String? _formatQuota(DriveAccount account) {
    final total = account.kapasitasTotal;
    final used = account.kapasitasTerpakai;
    if (total != null && used != null) {
      return '${FileFormatters.formatSize(used)} / ${FileFormatters.formatSize(total)}';
    }
    if (used != null) {
      return 'Terpakai: ${FileFormatters.formatSize(used)}';
    }
    return null;
  }
}

class _MetadataItem extends StatelessWidget {
  const _MetadataItem({
    required this.icon,
    required this.label,
  });

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: AppColors.textMuted),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: AppColors.textMuted,
          ),
        ),
      ],
    );
  }
}
