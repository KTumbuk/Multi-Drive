import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../domain/drive_file_query.dart';

/// Clickable desktop breadcrumb trail with Up and Root navigation.
class BreadcrumbBar extends StatelessWidget {
  const BreadcrumbBar({
    required this.rootLabel,
    required this.breadcrumbs,
    required this.isSearching,
    required this.searchQuery,
    required this.onNavigateRoot,
    required this.onNavigateUp,
    required this.onNavigateCrumb,
    required this.onClearSearch,
    super.key,
  });

  final String rootLabel;
  final List<FolderBreadcrumb> breadcrumbs;
  final bool isSearching;
  final String searchQuery;
  final VoidCallback onNavigateRoot;
  final VoidCallback onNavigateUp;
  final ValueChanged<int> onNavigateCrumb;
  final VoidCallback onClearSearch;

  @override
  Widget build(BuildContext context) {
    final activeFolder = breadcrumbs.isNotEmpty ? breadcrumbs.last : null;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.border),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (breadcrumbs.isNotEmpty)
            Tooltip(
              message: 'Kembali ke folder induk',
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: onNavigateUp,
                icon: const Icon(Icons.arrow_upward_rounded, size: 15),
                label: const Text('Naik'),
              ),
            ),
          if (isSearching) ...[
            Icon(
              Icons.search_rounded,
              size: 17,
              color: AppColors.primary,
            ),
            Text(
              'Hasil pencarian: "$searchQuery"',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              onPressed: onClearSearch,
              icon: const Icon(Icons.close_rounded, size: 15),
              label: const Text('Hapus Pencarian'),
            ),
          ] else ...[
            _CrumbButton(
              icon: Icons.home_outlined,
              label: rootLabel,
              isCurrent: breadcrumbs.isEmpty,
              onPressed: breadcrumbs.isEmpty ? null : onNavigateRoot,
            ),
            for (var i = 0; i < breadcrumbs.length; i++) ...[
              Icon(
                Icons.chevron_right_rounded,
                size: 17,
                color: AppColors.textMuted,
              ),
              _CrumbButton(
                label: breadcrumbs[i].name,
                isCurrent: i == breadcrumbs.length - 1,
                onPressed: i == breadcrumbs.length - 1
                    ? null
                    : () => onNavigateCrumb(i),
              ),
            ],
            if (activeFolder != null) ...[
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.primaryLight,
                  borderRadius: BorderRadius.circular(AppRadii.pill),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.cloud_done_outlined,
                      size: 13,
                      color: AppColors.primary,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      activeFolder.accountEmail,
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.primaryHover,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _CrumbButton extends StatelessWidget {
  const _CrumbButton({
    required this.label,
    required this.isCurrent,
    required this.onPressed,
    this.icon,
  });

  final IconData? icon;
  final String label;
  final bool isCurrent;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    if (isCurrent) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 15, color: AppColors.primary),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
          ],
        ),
      );
    }

    return TextButton(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        minimumSize: Size.zero,
        visualDensity: VisualDensity.compact,
      ),
      onPressed: onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 15),
            const SizedBox(width: 5),
          ],
          Text(label),
        ],
      ),
    );
  }
}
