import 'package:material_ui/material_ui.dart';

/// Design tokens extracted from the Multi-Drive Windows prototype,
/// supporting both Light and Dark themes.
abstract final class AppColors {
  static bool _isDark = false;

  static bool get isDark => _isDark;

  static void setDarkMode(bool value) {
    _isDark = value;
  }

  // Surfaces
  static Color get canvasBg =>
      _isDark ? const Color(0xFF0B1120) : const Color(0xFFF6F8FC);
  static Color get surface =>
      _isDark ? const Color(0xFF111827) : const Color(0xFFFFFFFF);
  static Color get subtleSurface =>
      _isDark ? const Color(0xFF162032) : const Color(0xFFF8FAFC);
  static Color get mutedSurface =>
      _isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9);

  // Text
  static Color get textPrimary =>
      _isDark ? const Color(0xFFF8FAFC) : const Color(0xFF0F172A);
  static Color get textSecondary =>
      _isDark ? const Color(0xFFE2E8F0) : const Color(0xFF334155);
  static Color get textBody =>
      _isDark ? const Color(0xFFCBD5E1) : const Color(0xFF475569);
  static Color get textMuted =>
      _isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

  // Borders
  static Color get border =>
      _isDark ? const Color(0xFF334155) : const Color(0xFFCBD5E1);
  static Color get divider =>
      _isDark ? const Color(0xFF1E293B) : const Color(0xFFE2E8F0);
  static Color get softBlueBorder =>
      _isDark ? const Color(0xFF1E3A8A) : const Color(0xFFBFDBFE);
  static Color get pillBlueBorder =>
      _isDark ? const Color(0xFF2563EB) : const Color(0xFF93C5FD);

  // Primary accent
  static Color get primary =>
      _isDark ? const Color(0xFF3B82F6) : const Color(0xFF2563EB);
  static Color get primaryHover =>
      _isDark ? const Color(0xFF60A5FA) : const Color(0xFF1D4ED8);
  static Color get primaryLight =>
      _isDark ? const Color(0xFF172554) : const Color(0xFFDBEAFE);
  static Color get primarySoftTint =>
      _isDark ? const Color(0xFF13203B) : const Color(0xFFEFF6FF);
  static Color get avatarBg =>
      _isDark ? const Color(0xFF1E293B) : const Color(0xFFE0E7FF);

  // Semantic: Success
  static Color get success =>
      _isDark ? const Color(0xFF22C55E) : const Color(0xFF16A34A);
  static Color get successDark =>
      _isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D);
  static Color get successBg =>
      _isDark ? const Color(0xFF052E16) : const Color(0xFFDCFCE7);
  static Color get successBorder =>
      _isDark ? const Color(0xFF166534) : const Color(0xFF86EFAC);

  // Semantic: Warning / High Quota / Folder
  static Color get warning =>
      _isDark ? const Color(0xFFF59E0B) : const Color(0xFFD97706);
  static Color get warningText =>
      _isDark ? const Color(0xFFFCD34D) : const Color(0xFF92400E);
  static Color get warningBg =>
      _isDark ? const Color(0xFF2E1D07) : const Color(0xFFFEF3C7);
  static Color get warningBorder =>
      _isDark ? const Color(0xFF92400E) : const Color(0xFFFCD34D);

  // Semantic: Danger / Error
  static Color get danger => const Color(0xFFDC2626);
  static Color get dangerDark =>
      _isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);
  static Color get dangerBg =>
      _isDark ? const Color(0xFF2A0E12) : const Color(0xFFFEF2F2);
  static Color get dangerSoftBg =>
      _isDark ? const Color(0xFF3B1218) : const Color(0xFFFEE2E2);
  static Color get dangerBorder =>
      _isDark ? const Color(0xFF7F1D1D) : const Color(0xFFFECACA);
  static Color get dangerStrongBorder =>
      _isDark ? const Color(0xFFB91C1C) : const Color(0xFFFCA5A5);

  // Shadow
  static Color get cardShadow =>
      _isDark ? const Color(0x33000000) : const Color(0x0F0F172A);
}

/// Shared border radii matching the prototype.
abstract final class AppRadii {
  static const double modal = 12;
  static const double card = 8;
  static const double buttonPrimary = 8;
  static const double control = 6;
  static const double progress = 3;
  static const double pill = 999;
}

/// Shared spacing constants matching the prototype.
abstract final class AppSpacing {
  static const double pagePadding = 24;
  static const double cardPadding = 16;
  static const double gap = 16;
  static const double compactGap = 10;
  static const double sidebarWidth = 232;
  static const double drawerWidth = 370;
  static const double statusBarHeight = 26;
}

/// Application-wide Material 3 theme aligned to the Multi-Drive prototype.
abstract final class AppTheme {
  static final ThemeData _lightTheme = _buildTheme(isDark: false);
  static final ThemeData _darkTheme = _buildTheme(isDark: true);

  static ThemeData lightTheme() => _lightTheme;

  static ThemeData darkTheme() => _darkTheme;

  static ThemeData _buildTheme({required bool isDark}) {
    final canvasBg =
        isDark ? const Color(0xFF0B1120) : const Color(0xFFF6F8FC);
    final surface =
        isDark ? const Color(0xFF111827) : const Color(0xFFFFFFFF);
    final textPrimary =
        isDark ? const Color(0xFFF8FAFC) : const Color(0xFF0F172A);
    final textSecondary =
        isDark ? const Color(0xFFE2E8F0) : const Color(0xFF334155);
    final textBody =
        isDark ? const Color(0xFFCBD5E1) : const Color(0xFF475569);
    final textMuted =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final border =
        isDark ? const Color(0xFF334155) : const Color(0xFFCBD5E1);
    final divider =
        isDark ? const Color(0xFF1E293B) : const Color(0xFFE2E8F0);
    final primary =
        isDark ? const Color(0xFF3B82F6) : const Color(0xFF2563EB);
    final primaryHover =
        isDark ? const Color(0xFF60A5FA) : const Color(0xFF1D4ED8);
    final primaryLight =
        isDark ? const Color(0xFF172554) : const Color(0xFFDBEAFE);
    const danger = Color(0xFFDC2626);
    final dangerDark =
        isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);
    final dangerSoftBg =
        isDark ? const Color(0xFF3B1218) : const Color(0xFFFEE2E2);

    final colorScheme = ColorScheme.fromSeed(
      seedColor: primary,
      primary: primary,
      onPrimary: Colors.white,
      primaryContainer: primaryLight,
      onPrimaryContainer: primaryHover,
      secondaryContainer: primaryLight,
      onSecondaryContainer: primaryHover,
      surface: surface,
      onSurface: textPrimary,
      onSurfaceVariant: textMuted,
      outline: border,
      outlineVariant: divider,
      error: danger,
      onError: Colors.white,
      errorContainer: dangerSoftBg,
      onErrorContainer: dangerDark,
      brightness: isDark ? Brightness.dark : Brightness.light,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: isDark ? Brightness.dark : Brightness.light,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: canvasBg,
      visualDensity: VisualDensity.standard,
      fontFamily: 'Segoe UI',
      textTheme: TextTheme(
        headlineSmall: TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w600,
          color: textPrimary,
          letterSpacing: -0.2,
        ),
        titleLarge: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: textPrimary,
        ),
        titleMedium: TextStyle(
          fontSize: 14.5,
          fontWeight: FontWeight.w600,
          color: textPrimary,
        ),
        titleSmall: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: textPrimary,
        ),
        bodyMedium: TextStyle(
          fontSize: 13,
          color: textBody,
        ),
        bodySmall: TextStyle(
          fontSize: 12,
          color: textMuted,
        ),
        labelLarge: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
        labelMedium: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
        labelSmall: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primary,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.buttonPrimary),
          ),
          textStyle: const TextStyle(
            fontFamily: 'Segoe UI',
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: textPrimary,
          backgroundColor: surface,
          side: BorderSide(color: border),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.control),
          ),
          textStyle: const TextStyle(
            fontFamily: 'Segoe UI',
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: primary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.control),
          ),
          textStyle: const TextStyle(
            fontFamily: 'Segoe UI',
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        hintStyle: TextStyle(
          fontSize: 13,
          color: textMuted,
        ),
        labelStyle: TextStyle(
          fontSize: 13,
          color: textSecondary,
          fontWeight: FontWeight.w500,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.control),
          borderSide: BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.control),
          borderSide: BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.control),
          borderSide: BorderSide(color: primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.control),
          borderSide: const BorderSide(color: danger, width: 1.4),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.control),
          borderSide: const BorderSide(color: danger, width: 1.5),
        ),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.card),
          side: BorderSide(color: border),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.modal),
          side: BorderSide(color: divider),
        ),
        titleTextStyle: TextStyle(
          fontFamily: 'Segoe UI',
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: textPrimary,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.card),
          side: BorderSide(color: border),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: divider,
        thickness: 1,
        space: 1,
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(4),
        ),
        side: BorderSide(color: border, width: 1.4),
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return primary;
          }
          return null;
        }),
      ),
    );
  }
}
