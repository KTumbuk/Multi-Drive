import 'package:material_ui/material_ui.dart';

import '../../features/connected_drives/domain/drive_account.dart';
import '../theme/app_theme.dart';
import '../theme/theme_controller.dart';

/// Visual semantic tone for badges and info boxes matching the prototype.
enum PrototypePillTone {
  success,
  warning,
  danger,
  info,
  neutral,
}

/// Multi-Drive brand icon: rounded `#2563EB` square with 3 stacked white bars.
class MultiDriveLogo extends StatelessWidget {
  const MultiDriveLogo({this.size = 28, super.key});

  final double size;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final radius = size * 0.26;
    final barWidth = size * 0.56;
    final barHeight = (size * 0.12).clamp(2.5, 8.0);
    final gap = (size * 0.09).clamp(2.0, 6.0);

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AppColors.primary,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _LogoBar(width: barWidth, height: barHeight, alpha: 1.0),
            SizedBox(height: gap),
            _LogoBar(width: barWidth, height: barHeight, alpha: 0.85),
            SizedBox(height: gap),
            _LogoBar(width: barWidth, height: barHeight, alpha: 0.7),
          ],
        ),
      ),
    );
  }
}

class _LogoBar extends StatelessWidget {
  const _LogoBar({
    required this.width,
    required this.height,
    required this.alpha,
  });

  final double width;
  final double height;
  final double alpha;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: alpha),
        borderRadius: BorderRadius.circular(height / 2),
      ),
    );
  }
}

/// White page header bar (`#FFFFFF`, bottom border `#E2E8F0`) with responsive actions.
class PrototypePageHeader extends StatelessWidget {
  const PrototypePageHeader({
    required this.title,
    this.subtitle,
    this.actions = const <Widget>[],
    super.key,
  });

  final String title;
  final String? subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final themeController = ThemeControllerScope.maybeOf(context);
    final effectiveActions = <Widget>[
      if (themeController != null)
        ThemeModeMenuButton(controller: themeController),
      ...actions,
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(24, 14, 24, 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(
          bottom: BorderSide(color: AppColors.divider),
        ),
      ),
      child: Wrap(
        spacing: 16,
        runSpacing: 12,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (effectiveActions.isNotEmpty)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: effectiveActions,
            ),
        ],
      ),
    );
  }
}

/// White surface card with crisp border and subtle prototype shadow.
class PrototypeCard extends StatelessWidget {
  const PrototypeCard({
    required this.child,
    this.padding = const EdgeInsets.all(AppSpacing.cardPadding),
    this.borderColor,
    this.backgroundColor,
    this.radius = AppRadii.card,
    this.onTap,
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;
  final Color? backgroundColor;
  final double radius;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final content = Container(
      decoration: BoxDecoration(
        color: backgroundColor ?? AppColors.surface,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: borderColor ?? AppColors.border),
        boxShadow: [
          BoxShadow(
            color: AppColors.cardShadow,
            offset: Offset(0, 2),
            blurRadius: 6,
          ),
        ],
      ),
      child: Padding(
        padding: padding,
        child: child,
      ),
    );

    if (onTap == null) {
      return content;
    }

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(radius),
      child: InkWell(
        borderRadius: BorderRadius.circular(radius),
        onTap: onTap,
        child: content,
      ),
    );
  }
}

/// Pill badge matching prototype status pills (`Terhubung`, `Dibagikan`, `Private`, etc.).
class PrototypeStatusPill extends StatelessWidget {
  const PrototypeStatusPill({
    required this.label,
    required this.tone,
    this.icon,
    this.onTap,
    super.key,
  });

  final String label;
  final PrototypePillTone tone;
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final (Color bg, Color border, Color fg) = switch (tone) {
      PrototypePillTone.success => (
          AppColors.successBg,
          AppColors.successBorder,
          AppColors.successDark,
        ),
      PrototypePillTone.warning => (
          AppColors.warningBg,
          AppColors.warningBorder,
          AppColors.warningText,
        ),
      PrototypePillTone.danger => (
          AppColors.dangerSoftBg,
          AppColors.dangerStrongBorder,
          AppColors.dangerDark,
        ),
      PrototypePillTone.info => (
          AppColors.primaryLight,
          AppColors.pillBlueBorder,
          AppColors.primaryHover,
        ),
      PrototypePillTone.neutral => (
          AppColors.mutedSurface,
          AppColors.divider,
          AppColors.textBody,
        ),
    };

    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadii.pill),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );

    if (onTap == null) {
      return pill;
    }

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadii.pill),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.pill),
        onTap: onTap,
        child: pill,
      ),
    );
  }
}

/// Horizontal quota bar matching `#layar-3` / `#layar-4` (`#D97706` when >=75%, else `#2563EB`).
class PrototypeQuotaBar extends StatelessWidget {
  const PrototypeQuotaBar({
    required this.fraction,
    this.height = 6,
    super.key,
  });

  final double? fraction;
  final double height;

  @override
  Widget build(BuildContext context) {
    final clamped = fraction?.clamp(0.0, 1.0);
    if (clamped == null) {
      return Container(
        height: height,
        decoration: BoxDecoration(
          color: AppColors.divider,
          borderRadius: BorderRadius.circular(AppRadii.progress),
        ),
      );
    }
    final fillColor =
        clamped >= 0.75 ? AppColors.warning : AppColors.primary;

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.progress),
      child: LinearProgressIndicator(
        value: clamped,
        minHeight: height,
        backgroundColor: AppColors.divider,
        color: fillColor,
      ),
    );
  }
}

/// Square icon tile matching `#layar-3`: amber for folders, soft blue for files.
class PrototypeFileIconTile extends StatelessWidget {
  const PrototypeFileIconTile({
    required this.isFolder,
    this.size = 32,
    this.customIcon,
    super.key,
  });

  final bool isFolder;
  final double size;
  final IconData? customIcon;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final bg = isFolder ? AppColors.warningBg : AppColors.primaryLight;
    final fg = isFolder ? AppColors.warning : AppColors.primary;
    final icon = customIcon ??
        (isFolder ? Icons.folder_rounded : Icons.description_outlined);

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Icon(icon, size: size * 0.56, color: fg),
    );
  }
}

/// Rounded `#DBEAFE` provider icon tile matching `#layar-4` / `#layar-5`.
class PrototypeProviderIconTile extends StatelessWidget {
  const PrototypeProviderIconTile({
    required this.provider,
    this.size = 36,
    super.key,
  });

  final DriveProvider provider;
  final double size;

  @override
  Widget build(BuildContext context) {
    final icon = switch (provider) {
      DriveProvider.googleDrive => Icons.add_to_drive_rounded,
      DriveProvider.oneDrive => Icons.cloud_queue_rounded,
      DriveProvider.dropbox => Icons.inventory_2_outlined,
    };

    return Semantics(
      label: 'Ikon ${provider.displayName}',
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: AppColors.primaryLight,
          borderRadius: BorderRadius.circular(AppRadii.card),
        ),
        child: Icon(
          icon,
          size: size * 0.54,
          color: AppColors.primary,
        ),
      ),
    );
  }
}

/// Bottom desktop status bar (`26px`, `#F8FAFC`, `#16A34A` online indicator).
class PrototypeStatusBar extends StatelessWidget {
  const PrototypeStatusBar({
    required this.leftText,
    this.rightText = 'Online',
    this.isOnline = true,
    super.key,
  });

  final String leftText;
  final String rightText;
  final bool isOnline;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return Container(
      height: AppSpacing.statusBarHeight,
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: AppColors.subtleSurface,
        border: Border(
          top: BorderSide(color: AppColors.divider),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              leftText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: AppColors.textMuted,
              ),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: isOnline ? AppColors.success : AppColors.textMuted,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                rightText,
                style: TextStyle(
                  fontSize: 11,
                  color: AppColors.textMuted,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Soft notice box matching `#layar-5`, `#layar-8`, `#layar-11`, and `#layar-14`.
class PrototypeInfoBox extends StatelessWidget {
  const PrototypeInfoBox({
    required this.text,
    this.icon,
    this.tone = PrototypePillTone.neutral,
    this.trailing,
    super.key,
  });

  final String text;
  final IconData? icon;
  final PrototypePillTone tone;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final (Color bg, Color border, Color fg) = switch (tone) {
      PrototypePillTone.info => (
          AppColors.primarySoftTint,
          AppColors.softBlueBorder,
          AppColors.primaryHover,
        ),
      PrototypePillTone.warning => (
          AppColors.warningBg,
          AppColors.warningBorder,
          AppColors.warningText,
        ),
      PrototypePillTone.danger => (
          AppColors.dangerBg,
          AppColors.dangerBorder,
          AppColors.dangerDark,
        ),
      PrototypePillTone.success => (
          AppColors.successBg,
          AppColors.successBorder,
          AppColors.successDark,
        ),
      PrototypePillTone.neutral => (
          AppColors.mutedSurface,
          AppColors.divider,
          AppColors.textBody,
        ),
    };

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18, color: fg),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                color: fg,
                height: 1.4,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 10),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// Clean empty-state card matching `#layar-11`.
class PrototypeEmptyState extends StatelessWidget {
  const PrototypeEmptyState({
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
    super.key,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 34),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: AppColors.primarySoftTint,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 24, color: AppColors.primary),
          ),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                color: AppColors.textMuted,
                height: 1.45,
              ),
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 16),
            FilledButton(
              onPressed: onAction,
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}

/// Horizontal filter pill button matching `#layar-15`.
class PrototypeFilterPill extends StatelessWidget {
  const PrototypeFilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.primary : AppColors.surface,
      borderRadius: BorderRadius.circular(AppRadii.pill),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.pill),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.pill),
            border: Border.all(
              color: selected ? AppColors.primary : AppColors.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? Colors.white : AppColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// Icon-only theme mode dropdown (`Terang`, `Gelap`, `Ikuti Sistem`) for page headers.
class ThemeModeMenuButton extends StatelessWidget {
  const ThemeModeMenuButton({
    required this.controller,
    super.key,
  });

  final ThemeController controller;

  @override
  Widget build(BuildContext context) {
    final currentIcon = switch (controller.themeMode) {
      ThemeMode.light => Icons.light_mode_outlined,
      ThemeMode.dark => Icons.dark_mode_outlined,
      ThemeMode.system => Icons.brightness_auto_outlined,
    };

    return PopupMenuButton<ThemeMode>(
      key: const Key('theme_mode_dropdown_button'),
      tooltip: 'Tema tampilan',
      offset: const Offset(0, 42),
      initialValue: controller.themeMode,
      onSelected: (mode) => controller.setThemeMode(mode),
      itemBuilder: (context) => <PopupMenuEntry<ThemeMode>>[
        _buildMenuItem(
          mode: ThemeMode.light,
          icon: Icons.light_mode_outlined,
          label: 'Terang',
        ),
        _buildMenuItem(
          mode: ThemeMode.dark,
          icon: Icons.dark_mode_outlined,
          label: 'Gelap',
        ),
        _buildMenuItem(
          mode: ThemeMode.system,
          icon: Icons.brightness_auto_outlined,
          label: 'Ikuti Sistem',
        ),
      ],
      child: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(AppRadii.control),
          border: Border.all(color: AppColors.border),
        ),
        child: Icon(
          currentIcon,
          size: 17,
          color: AppColors.textPrimary,
        ),
      ),
    );
  }

  PopupMenuItem<ThemeMode> _buildMenuItem({
    required ThemeMode mode,
    required IconData icon,
    required String label,
  }) {
    final isSelected = controller.themeMode == mode;
    return PopupMenuItem<ThemeMode>(
      value: mode,
      child: Row(
        children: [
          Icon(
            icon,
            size: 17,
            color: isSelected ? AppColors.primary : AppColors.textSecondary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                color: isSelected ? AppColors.primary : AppColors.textPrimary,
              ),
            ),
          ),
          if (isSelected) ...[
            const SizedBox(width: 8),
            Icon(Icons.check_rounded, size: 16, color: AppColors.primary),
          ],
        ],
      ),
    );
  }
}
