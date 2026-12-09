import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/file_formatters.dart';
import '../../../core/widgets/prototype_widgets.dart';
import '../../connected_drives/domain/drive_account.dart';
import '../../connected_drives/presentation/date_time_formatter.dart';
import '../application/capacity_controller.dart';
import '../domain/capacity_models.dart';

/// Per-drive Storage Capacity Dashboard ("Kapasitas Penyimpanan").
///
/// Displays each connected cloud account separately without physical pooling.
class CapacityDashboardScreen extends StatefulWidget {
  const CapacityDashboardScreen({
    required this.controller,
    this.onOpenAccountsScreen,
    super.key,
  });

  final CapacityController controller;
  final VoidCallback? onOpenAccountsScreen;

  @override
  State<CapacityDashboardScreen> createState() =>
      _CapacityDashboardScreenState();
}

class _CapacityDashboardScreenState extends State<CapacityDashboardScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.controller.loadDashboard(refresh: false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        return Column(
          children: [
            PrototypePageHeader(
              title: 'Kapasitas Penyimpanan',
              subtitle:
                  'Pantau kuota masing-masing akun cloud secara terpisah. Multi Drive tidak menggabungkan ruang fisik antar penyedia.',
              actions: [
                Tooltip(
                  message: ctrl.isRefreshingAll
                      ? 'Menyegarkan...'
                      : 'Segarkan Semua',
                  child: FilledButton(
                    key: const Key('capacity_refresh_all_button'),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.all(10),
                      minimumSize: const Size(38, 38),
                    ),
                    onPressed: ctrl.isLoading ||
                            ctrl.isRefreshingAll ||
                            ctrl.drives.isEmpty
                        ? null
                        : () => ctrl.loadDashboard(refresh: true),
                    child: ctrl.isRefreshingAll
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.refresh_rounded, size: 17),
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
                    child: _buildBody(context, ctrl),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildBody(BuildContext context, CapacityController ctrl) {
    if (ctrl.isLoading && ctrl.dashboard == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 72),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 14),
              Text('Memuat ringkasan kapasitas penyimpanan...'),
            ],
          ),
        ),
      );
    }

    if (ctrl.errorMessage != null && ctrl.drives.isEmpty) {
      return PrototypeEmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Gagal Memuat Kapasitas',
        message: ctrl.errorMessage!,
        actionLabel: 'Coba Lagi',
        onAction: () => ctrl.loadDashboard(refresh: false),
      );
    }

    if (ctrl.drives.isEmpty) {
      return PrototypeEmptyState(
        icon: Icons.storage_outlined,
        title: 'Belum Ada Akun Drive Terhubung',
        message:
            'Hubungkan minimal satu akun cloud di menu Akun Drive untuk melihat ringkasan kapasitas penyimpanannya.',
        actionLabel:
            widget.onOpenAccountsScreen != null ? 'Buka Akun Drive' : null,
        onAction: widget.onOpenAccountsScreen,
      );
    }

    final summary = ctrl.summary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (ctrl.errorMessage != null) ...[
          PrototypeInfoBox(
            text: ctrl.errorMessage!,
            icon: Icons.error_outline_rounded,
            tone: PrototypePillTone.danger,
          ),
          const SizedBox(height: 14),
        ],
        if (summary != null) ...[
          _InformationalSummaryCard(summary: summary),
          const SizedBox(height: 18),
        ],
        Text(
          'Kapasitas Per Akun (${ctrl.drives.length} akun)',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 10),
        for (final drive in ctrl.drives) ...[
          _DriveCapacityCard(
            drive: drive,
            isRefreshing:
                ctrl.isRefreshingAll || ctrl.refreshingDriveId == drive.driveId,
            onRefresh: () => ctrl.refreshSingleDrive(drive.driveId),
          ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }
}

class _InformationalSummaryCard extends StatelessWidget {
  const _InformationalSummaryCard({required this.summary});

  final CapacityInformationalSummary summary;

  @override
  Widget build(BuildContext context) {
    final hasKnown = summary.drivesWithKnownQuota > 0 &&
        summary.sumKnownTotalBytes != null &&
        summary.sumKnownUsedBytes != null &&
        summary.sumKnownAvailableBytes != null;

    return PrototypeCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.info_outline_rounded,
                color: AppColors.primary,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Ringkasan Kuota Terpisah (Informasional)',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              Text(
                '${summary.drivesWithKnownQuota} dari ${summary.totalDrives} akun diketahui',
                style: TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (hasKnown)
            Wrap(
              spacing: 28,
              runSpacing: 8,
              children: [
                _MetricPill(
                  label: 'Jumlah Kuota Diketahui',
                  value: FileFormatters.formatSize(summary.sumKnownTotalBytes),
                ),
                _MetricPill(
                  label: 'Jumlah Terpakai',
                  value: FileFormatters.formatSize(summary.sumKnownUsedBytes),
                ),
                _MetricPill(
                  label: 'Jumlah Tersedia',
                  value: FileFormatters.formatSize(
                    summary.sumKnownAvailableBytes,
                  ),
                ),
              ],
            )
          else
            Text(
              'Belum ada akun dengan data kuota yang tersedia. Tekan "Segarkan Semua" untuk mengambil kuota terbaru dari penyedia.',
              style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
            ),
          const SizedBox(height: 12),
          PrototypeInfoBox(
            text: summary.disclaimer,
            tone: PrototypePillTone.neutral,
          ),
        ],
      ),
    );
  }
}

class _DriveCapacityCard extends StatelessWidget {
  const _DriveCapacityCard({
    required this.drive,
    required this.isRefreshing,
    required this.onRefresh,
  });

  final DriveCapacityItem drive;
  final bool isRefreshing;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final pct = drive.usagePercent;
    final progressValue = pct != null ? (pct / 100.0).clamp(0.0, 1.0) : null;

    final quotaTone = switch (drive.quotaStatus) {
      DriveQuotaStatus.fresh => PrototypePillTone.info,
      DriveQuotaStatus.stale => PrototypePillTone.warning,
      DriveQuotaStatus.unavailable => PrototypePillTone.neutral,
      DriveQuotaStatus.error => PrototypePillTone.danger,
    };

    final (String connLabel, PrototypePillTone connTone) =
        switch (drive.connectionStatus) {
      'connected' => ('Terhubung', PrototypePillTone.success),
      'needs_auth' => ('Perlu Otorisasi Ulang', PrototypePillTone.warning),
      _ => ('Gagal Terhubung', PrototypePillTone.danger),
    };

    final providerEnum = switch (drive.provider) {
      'onedrive' => DriveProvider.oneDrive,
      'dropbox' => DriveProvider.dropbox,
      _ => DriveProvider.googleDrive,
    };

    return PrototypeCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PrototypeProviderIconTile(provider: providerEnum, size: 40),
              const SizedBox(width: 12),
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
                          '${drive.providerLabel} — ${drive.accountEmail ?? drive.driveId}',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        PrototypeStatusPill(
                          label: connLabel,
                          tone: connTone,
                        ),
                        PrototypeStatusPill(
                          label: drive.quotaStatus.label,
                          tone: quotaTone,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      drive.quotaRefreshedAt != null
                          ? 'Pembaruan kuota terakhir: ${formatIndonesianDateTime(drive.quotaRefreshedAt!)}'
                          : 'Kuota belum pernah disegarkan dari penyedia',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Tooltip(
                message: 'Segarkan',
                child: OutlinedButton(
                  key: Key('refresh_drive_${drive.driveId}'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.all(10),
                    minimumSize: const Size(38, 38),
                  ),
                  onPressed: isRefreshing ? null : onRefresh,
                  child: isRefreshing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 16),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (drive.hasValidQuota) ...[
            PrototypeQuotaBar(fraction: progressValue, height: 7),
            const SizedBox(height: 10),
            Wrap(
              spacing: 24,
              runSpacing: 8,
              children: [
                _MetricPill(
                  label: 'Total',
                  value: FileFormatters.formatSize(drive.totalBytes),
                ),
                _MetricPill(
                  label: 'Terpakai',
                  value: FileFormatters.formatSize(drive.usedBytes),
                ),
                _MetricPill(
                  label: 'Tersedia',
                  value: FileFormatters.formatSize(drive.availableBytes),
                ),
                if (pct != null)
                  _MetricPill(
                    label: 'Penggunaan',
                    value: '${pct.toStringAsFixed(1)}%',
                  ),
              ],
            ),
          ] else
            const PrototypeInfoBox(
              text:
                  'Data kuota tidak tersedia untuk akun ini. Multi Drive tidak menampilkan kuota yang tidak diketahui sebagai 0.',
              tone: PrototypePillTone.neutral,
            ),
          if (drive.quotaErrorMessage != null &&
              drive.quotaErrorMessage!.isNotEmpty) ...[
            const SizedBox(height: 10),
            PrototypeInfoBox(
              text: drive.hasValidQuota
                  ? 'Pembaruan terakhir gagal (${drive.quotaErrorMessage}). Menampilkan nilai valid terakhir yang tersimpan.'
                  : drive.quotaErrorMessage!,
              icon: Icons.warning_amber_rounded,
              tone: PrototypePillTone.warning,
            ),
          ],
        ],
      ),
    );
  }
}

class _MetricPill extends StatelessWidget {
  const _MetricPill({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: AppColors.textMuted,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
      ],
    );
  }
}
