import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/file_formatters.dart';
import '../../domain/file_transfer_state.dart';

/// Non-blocking progress card (`#layar-8`) shown during active upload, download, or export.
class TransferProgressBanner extends StatelessWidget {
  const TransferProgressBanner({
    required this.transfer,
    required this.onCancel,
    super.key,
  });

  final ActiveFileTransfer transfer;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final fraction = transfer.fraction;
    final percentLabel =
        fraction != null ? '${(fraction * 100).round()}%' : null;
    final progressLabel = transfer.totalBytes != null && transfer.totalBytes! > 0
        ? '${FileFormatters.formatSize(transfer.transferredBytes)} / '
            '${FileFormatters.formatSize(transfer.totalBytes)} '
            '(${percentLabel ?? '0%'})'
        : '${FileFormatters.formatSize(transfer.transferredBytes)} diproses...';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.primarySoftTint,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.softBlueBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: AppColors.primaryLight,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Icon(
                  transfer.kind == FileTransferKind.upload
                      ? Icons.cloud_upload_outlined
                      : Icons.cloud_download_outlined,
                  color: AppColors.primary,
                  size: 18,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${transfer.kind.verbLabel}: ${transfer.fileName}',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${transfer.accountEmail} · $progressLabel',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: onCancel,
                child: const Text('Batalkan'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.progress),
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 6,
              backgroundColor: AppColors.divider,
              color: AppColors.primary,
            ),
          ),
        ],
      ),
    );
  }
}
