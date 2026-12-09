import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/prototype_widgets.dart';
import '../../application/auth_controller.dart';

/// Prototype-aligned desktop authentication layout (`#layar-1` & `#layar-2`).
///
/// Centered white card (`rx=12`, `#CBD5E1` border) on `#F6F8FC` canvas with
/// the Multi-Drive logo and bottom Windows desktop status bar.
class AuthCardLayout extends StatelessWidget {
  const AuthCardLayout({
    required this.title,
    required this.subtitle,
    required this.formChild,
    required this.footerChild,
    this.banner,
    this.onDismissBanner,
    this.showBrandTitle = true,
    super.key,
  });

  final String title;
  final String subtitle;
  final Widget formChild;
  final Widget footerChild;
  final AuthBannerMessage? banner;
  final VoidCallback? onDismissBanner;
  final bool showBrandTitle;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvasBg,
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 24,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 380),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(28, 28, 28, 24),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(AppRadii.modal),
                      border: Border.all(color: AppColors.border),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.cardShadow,
                          blurRadius: 12,
                          offset: Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (showBrandTitle) ...[
                          const Center(child: MultiDriveLogo(size: 52)),
                          const SizedBox(height: 14),
                          Text(
                            'Multi-Drive',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                        ],
                        Text(
                          title,
                          textAlign: showBrandTitle
                              ? TextAlign.center
                              : TextAlign.start,
                          style: TextStyle(
                            fontSize: showBrandTitle ? 14 : 18,
                            fontWeight: FontWeight.w600,
                            color: showBrandTitle
                                ? AppColors.textSecondary
                                : AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          subtitle,
                          textAlign: showBrandTitle
                              ? TextAlign.center
                              : TextAlign.start,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.textMuted,
                            height: 1.4,
                          ),
                        ),
                        if (banner != null) ...[
                          const SizedBox(height: 16),
                          _AuthBanner(
                            banner: banner!,
                            onDismiss: onDismissBanner,
                          ),
                        ],
                        const SizedBox(height: 20),
                        formChild,
                        const SizedBox(height: 16),
                        footerChild,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const PrototypeStatusBar(leftText: 'Belum masuk'),
        ],
      ),
    );
  }
}

class _AuthBanner extends StatelessWidget {
  const _AuthBanner({
    required this.banner,
    this.onDismiss,
  });

  final AuthBannerMessage banner;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final (bg, border, fg, icon) = switch (banner.kind) {
      AuthBannerKind.error => (
          AppColors.dangerBg,
          AppColors.dangerBorder,
          AppColors.dangerDark,
          Icons.error_outline_rounded,
        ),
      AuthBannerKind.warning => (
          AppColors.warningBg,
          AppColors.warningBorder,
          AppColors.warningText,
          Icons.warning_amber_rounded,
        ),
      AuthBannerKind.success => (
          AppColors.successBg,
          AppColors.successBorder,
          AppColors.successDark,
          Icons.check_circle_outline_rounded,
        ),
      AuthBannerKind.info => (
          AppColors.primarySoftTint,
          AppColors.softBlueBorder,
          AppColors.primaryHover,
          Icons.info_outline_rounded,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              banner.text,
              style: TextStyle(
                fontSize: 12,
                color: fg,
                height: 1.4,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (onDismiss != null)
            InkWell(
              onTap: onDismiss,
              borderRadius: BorderRadius.circular(999),
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Icon(Icons.close_rounded, size: 15, color: fg),
              ),
            ),
        ],
      ),
    );
  }
}
