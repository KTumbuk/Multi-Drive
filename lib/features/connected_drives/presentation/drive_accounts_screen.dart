import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/prototype_widgets.dart';
import '../application/drive_accounts_controller.dart';
import '../domain/backend_drive_api_client.dart';
import '../domain/drive_account.dart';
import 'widgets/account_card.dart';
import 'widgets/disconnect_account_dialog.dart';
import 'widgets/oauth_setup_banner.dart';

/// Workspace content for the Drive Accounts section (`#layar-4`, `#layar-5`, `#layar-6`).
class DriveAccountsWorkspace extends StatelessWidget {
  const DriveAccountsWorkspace({
    required this.controller,
    super.key,
  });

  final DriveAccountsController controller;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.f5): () {
          if (controller.isGoogleOAuthConfigured &&
              controller.accounts.isNotEmpty) {
            controller.verifyAllAccounts();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): () {
          if (controller.isGoogleOAuthConfigured &&
              controller.accounts.isNotEmpty) {
            controller.verifyAllAccounts();
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => _MainWorkspace(controller: controller),
        ),
      ),
    );
  }
}

/// Standalone Drive Accounts screen (kept compatible for isolated embedding).
class DriveAccountsScreen extends StatelessWidget {
  const DriveAccountsScreen({
    required this.controller,
    super.key,
  });

  final DriveAccountsController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: AppColors.canvasBg,
          body: Column(
            children: [
              Expanded(
                child: Row(
                  children: [
                    _DesktopSidebar(
                      totalCount: controller.accounts.length,
                    ),
                    Expanded(
                      child: DriveAccountsWorkspace(controller: controller),
                    ),
                  ],
                ),
              ),
              PrototypeStatusBar(
                leftText: '${controller.connectedCount} drive terhubung',
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DesktopSidebar extends StatelessWidget {
  const _DesktopSidebar({required this.totalCount});

  final int totalCount;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: AppSpacing.sidebarWidth,
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(
          right: BorderSide(color: AppColors.divider),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, 18, 16, 16),
            child: Row(
              children: [
                MultiDriveLogo(size: 28),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Multi-Drive',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              decoration: BoxDecoration(
                color: AppColors.primaryLight,
                borderRadius: BorderRadius.circular(AppRadii.control),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.storage_rounded,
                    size: 17,
                    color: AppColors.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Akun Drive',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                  if (totalCount > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(AppRadii.pill),
                      ),
                      child: Text(
                        '$totalCount',
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MainWorkspace extends StatelessWidget {
  const _MainWorkspace({required this.controller});

  final DriveAccountsController controller;

  @override
  Widget build(BuildContext context) {
    final connectButtonLabel =
        controller.isBackendMode && controller.accounts.isNotEmpty
            ? 'Hubungkan Akun Lain'
            : 'Hubungkan Google Drive';

    return Column(
      children: [
        PrototypePageHeader(
          title: 'Akun Drive',
          subtitle: controller.isBackendMode
              ? 'Kelola akun Google Drive, OneDrive, dan Dropbox secara aman dan terisolasi.'
              : 'Hubungkan dan kelola beberapa akun Google Drive secara independen dalam satu antarmuka Multi Drive.',
          actions: [
            if (controller.accounts.isNotEmpty)
              Tooltip(
                message: 'Verifikasi status seluruh akun (F5 atau Ctrl+R)',
                child: OutlinedButton.icon(
                  onPressed: controller.isVerifyingAll ||
                          !controller.isGoogleOAuthConfigured
                      ? null
                      : () => controller.verifyAllAccounts(),
                  icon: controller.isVerifyingAll
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.sync_rounded, size: 17),
                  label: Text(
                    controller.isVerifyingAll
                        ? 'Memverifikasi...'
                        : 'Verifikasi Semua',
                  ),
                ),
              ),
            if (controller.isBackendMode)
              FilledButton.tonalIcon(
                key: const Key('add_cloud_account_button'),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.primarySoftTint,
                  foregroundColor: AppColors.primary,
                  side: BorderSide(color: AppColors.softBlueBorder),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadii.buttonPrimary),
                  ),
                ),
                onPressed: controller.isAuthInProgress
                    ? null
                    : () => _showProviderPicker(context, controller),
                icon: const Icon(Icons.cloud_outlined, size: 17),
                label: const Text('Tambah Akun Cloud'),
              ),
            Tooltip(
              message: controller.isGoogleOAuthConfigured
                  ? 'Buka browser sistem untuk menghubungkan akun Google Drive'
                  : 'Lengkapi konfigurasi Google OAuth terlebih dahulu',
              child: FilledButton.icon(
                key: const Key('connect_google_drive_button'),
                onPressed: controller.isAuthInProgress ||
                        !controller.isGoogleOAuthConfigured
                    ? null
                    : () => controller.connectGoogleAccount(),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(connectButtonLabel),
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
                    if (!controller.isGoogleOAuthConfigured &&
                        controller.googleConfigurationIssueMessage != null) ...[
                      OAuthSetupBanner(
                        issueMessage:
                            controller.googleConfigurationIssueMessage!,
                      ),
                      const SizedBox(height: 14),
                    ],
                    if (controller.isAuthInProgress) ...[
                      _ActiveAuthBanner(
                        message: controller.authStatusLabel ??
                            'Menunggu autentikasi penyedia di browser sistem...',
                        onCancel: () => controller.cancelActiveAuthorization(),
                      ),
                      const SizedBox(height: 14),
                    ],
                    if (controller.feedbackBanner != null) ...[
                      _FeedbackBannerCard(
                        banner: controller.feedbackBanner!,
                        onDismiss: controller.dismissFeedbackBanner,
                      ),
                      const SizedBox(height: 14),
                    ],
                    _buildBodyContent(context),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _showProviderPicker(
    BuildContext context,
    DriveAccountsController controller,
  ) async {
    final statusesByProvider = <DriveProvider, BackendProviderStatus>{
      for (final p in controller.providers) p.provider: p,
    };
    DriveProvider selectedProvider = DriveProvider.values.firstWhere(
      (p) => controller.isProviderConfigured(p),
      orElse: () => DriveProvider.googleDrive,
    );

    final confirmedProvider = await showDialog<DriveProvider>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final isSelectedConfigured =
              controller.isProviderConfigured(selectedProvider);
          final selectedStatusMsg =
              statusesByProvider[selectedProvider]?.message;

          return AlertDialog(
            title: const Text('Hubungkan akun drive'),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Pilih penyedia drive',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  for (final provider in DriveProvider.values) ...[
                    _ProviderChoiceTile(
                      provider: provider,
                      selected: selectedProvider == provider,
                      configured: controller.isProviderConfigured(provider),
                      statusMessage: statusesByProvider[provider]?.message,
                      onSelect: () =>
                          setDialogState(() => selectedProvider = provider),
                    ),
                    const SizedBox(height: 8),
                  ],
                  const SizedBox(height: 6),
                  PrototypeInfoBox(
                    text: isSelectedConfigured
                        ? 'Browser akan terbuka untuk otorisasi resmi penyedia.\nAnda memberi izin langsung di halaman penyedia.'
                        : (selectedStatusMsg ??
                            'OAuth penyedia ini belum dikonfigurasi di server.'),
                    icon: isSelectedConfigured
                        ? Icons.open_in_browser_rounded
                        : Icons.info_outline_rounded,
                    tone: isSelectedConfigured
                        ? PrototypePillTone.info
                        : PrototypePillTone.warning,
                  ),
                ],
              ),
            ),
            actions: [
              OutlinedButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Tutup'),
              ),
              FilledButton(
                key: const Key('continue_provider_auth_button'),
                onPressed: isSelectedConfigured
                    ? () => Navigator.of(dialogContext).pop(selectedProvider)
                    : null,
                child: const Text('Lanjutkan otorisasi'),
              ),
            ],
          );
        },
      ),
    );
    if (confirmedProvider != null) {
      await controller.connectProviderAccount(confirmedProvider);
    }
  }

  Widget _buildBodyContent(BuildContext context) {
    if (controller.isInitialLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 80),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('Memuat daftar akun cloud...'),
            ],
          ),
        ),
      );
    }

    if (controller.loadErrorMessage != null) {
      return _LoadErrorState(
        message: controller.loadErrorMessage!,
        onRetry: () => controller.initialize(),
      );
    }

    if (controller.accounts.isEmpty) {
      return _EmptyAccountsState(
        isOAuthConfigured: controller.isGoogleOAuthConfigured,
        isAuthInProgress: controller.isAuthInProgress,
        isBackendMode: controller.isBackendMode,
        onConnect: () => controller.connectGoogleAccount(),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SummaryRow(
          totalCount: controller.accounts.length,
          connectedCount: controller.connectedCount,
          needsAttentionCount: controller.needsAttentionCount,
        ),
        const SizedBox(height: 18),
        for (final account in controller.accounts) ...[
          AccountCard(
            key: ValueKey<String>(account.driveId),
            account: account,
            isBusy: controller.isAccountBusy(account.driveId),
            isAuthInProgress: controller.isAuthInProgress,
            isOAuthConfigured: controller.isGoogleOAuthConfigured,
            onVerify: () => controller.verifyAccount(account),
            onReauthorize: () => controller.reauthorizeAccount(account),
            onDisconnect: () => _confirmAndDisconnect(context, account),
          ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Future<void> _confirmAndDisconnect(
    BuildContext context,
    DriveAccount account,
  ) async {
    final confirmed = await DisconnectAccountDialog.show(context, account);
    if (confirmed) {
      await controller.disconnectAccount(account);
    }
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({
    required this.totalCount,
    required this.connectedCount,
    required this.needsAttentionCount,
  });

  final int totalCount;
  final int connectedCount;
  final int needsAttentionCount;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _SummaryMetricCard(
            icon: Icons.cloud_queue_rounded,
            label: 'Total Akun Drive',
            value: '$totalCount',
            accentColor: AppColors.primary,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _SummaryMetricCard(
            icon: Icons.check_circle_outline_rounded,
            label: 'Terhubung Aktif',
            value: '$connectedCount',
            accentColor: AppColors.successDark,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _SummaryMetricCard(
            icon: Icons.warning_amber_rounded,
            label: 'Perlu Perhatian',
            value: '$needsAttentionCount',
            accentColor: needsAttentionCount > 0
                ? AppColors.warning
                : AppColors.textMuted,
          ),
        ),
      ],
    );
  }
}

class _SummaryMetricCard extends StatelessWidget {
  const _SummaryMetricCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.accentColor,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color accentColor;

  @override
  Widget build(BuildContext context) {
    return PrototypeCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Icon(icon, color: accentColor, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: accentColor,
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

class _ActiveAuthBanner extends StatelessWidget {
  const _ActiveAuthBanner({
    required this.message,
    required this.onCancel,
  });

  final String message;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.primarySoftTint,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.softBlueBorder),
      ),
      child: Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Otorisasi Google Sedang Berlangsung',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primaryHover,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton(
            onPressed: onCancel,
            child: const Text('Batalkan'),
          ),
        ],
      ),
    );
  }
}

class _FeedbackBannerCard extends StatelessWidget {
  const _FeedbackBannerCard({
    required this.banner,
    required this.onDismiss,
  });

  final UiFeedbackBanner banner;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final tone = switch (banner.kind) {
      FeedbackBannerKind.success => PrototypePillTone.success,
      FeedbackBannerKind.info => PrototypePillTone.info,
      FeedbackBannerKind.warning => PrototypePillTone.warning,
      FeedbackBannerKind.error => PrototypePillTone.danger,
    };
    final icon = switch (banner.kind) {
      FeedbackBannerKind.success => Icons.check_circle_outline_rounded,
      FeedbackBannerKind.info => Icons.info_outline_rounded,
      FeedbackBannerKind.warning => Icons.warning_amber_rounded,
      FeedbackBannerKind.error => Icons.error_outline_rounded,
    };

    return PrototypeInfoBox(
      text: banner.message,
      icon: icon,
      tone: tone,
      trailing: IconButton(
        tooltip: 'Tutup notifikasi',
        onPressed: onDismiss,
        icon: const Icon(Icons.close_rounded, size: 17),
      ),
    );
  }
}

class _EmptyAccountsState extends StatelessWidget {
  const _EmptyAccountsState({
    required this.isOAuthConfigured,
    required this.isAuthInProgress,
    required this.isBackendMode,
    required this.onConnect,
  });

  final bool isOAuthConfigured;
  final bool isAuthInProgress;
  final bool isBackendMode;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    return PrototypeEmptyState(
      icon: Icons.add_to_drive_rounded,
      title: 'Belum Ada Akun Google Drive Terhubung',
      message: isBackendMode
          ? 'Hubungkan akun cloud pertama ke akun Multi Drive Anda melalui otorisasi resmi di browser sistem. Anda dapat menambahkan beberapa akun secara bersamaan.'
          : 'Hubungkan akun Google Drive pertama Anda melalui otorisasi resmi Google di browser sistem. Anda dapat menambahkan lebih dari satu akun secara bersamaan.',
      actionLabel: 'Hubungkan Google Drive Pertama',
      onAction: isOAuthConfigured && !isAuthInProgress ? onConnect : null,
    );
  }
}

class _LoadErrorState extends StatelessWidget {
  const _LoadErrorState({
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AppColors.dangerBg,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.dangerStrongBorder),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.error_outline_rounded,
            size: 36,
            color: AppColors.danger,
          ),
          const SizedBox(height: 10),
          Text(
            'Gagal Memuat Data Akun Drive',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: AppColors.dangerDark,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              color: AppColors.dangerDark,
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text('Coba Muat Ulang'),
          ),
        ],
      ),
    );
  }
}

class _ProviderChoiceTile extends StatelessWidget {
  const _ProviderChoiceTile({
    required this.provider,
    required this.selected,
    required this.configured,
    required this.onSelect,
    this.statusMessage,
  });

  final DriveProvider provider;
  final bool selected;
  final bool configured;
  final String? statusMessage;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(AppRadii.card),
      child: InkWell(
        key: Key('select_provider_${provider.storageKey}'),
        borderRadius: BorderRadius.circular(AppRadii.card),
        onTap: onSelect,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.card),
            border: Border.all(
              color: selected ? AppColors.primary : AppColors.border,
              width: selected ? 1.5 : 1.0,
            ),
          ),
          child: Row(
            children: [
              PrototypeProviderIconTile(provider: provider, size: 32),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      provider.displayName,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    if (!configured)
                      Text(
                        statusMessage ?? 'Belum dikonfigurasi',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.warningText,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? AppColors.primary : AppColors.border,
                    width: selected ? 5 : 1.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
