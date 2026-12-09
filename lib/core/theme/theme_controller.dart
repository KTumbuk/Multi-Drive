import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// Persists and notifies listeners of the user's selected [ThemeMode]
/// (`Terang`, `Gelap`, or `Ikuti Sistem`).
class ThemeController extends ChangeNotifier {
  ThemeController({
    ThemeMode initialMode = ThemeMode.system,
    this.storagePath,
  }) : _themeMode = initialMode;

  final String? storagePath;
  ThemeMode _themeMode;
  bool _disposed = false;

  ThemeMode get themeMode => _themeMode;

  Future<void> loadSavedTheme() async {
    final path = storagePath;
    if (path == null || path.trim().isEmpty) return;

    try {
      final file = File(path);
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        final raw = decoded['theme_mode']?.toString().trim().toLowerCase();
        final loaded = switch (raw) {
          'dark' => ThemeMode.dark,
          'system' => ThemeMode.system,
          'light' => ThemeMode.light,
          _ => null,
        };
        if (loaded != null && loaded != _themeMode) {
          _themeMode = loaded;
          _safeNotify();
        }
      }
    } catch (_) {
      // Ignore missing/corrupted local preference and keep default.
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    _safeNotify();

    final path = storagePath;
    if (path == null || path.trim().isEmpty) return;

    try {
      final file = File(path);
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      final serialized = switch (mode) {
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
        ThemeMode.light => 'light',
      };
      await file.writeAsString(jsonEncode(<String, String>{
        'theme_mode': serialized,
      }));
    } catch (_) {
      // Best-effort persistence; theme change still applies in memory.
    }
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Inherited scope exposing [ThemeController] to [PrototypePageHeader] and children.
class ThemeControllerScope extends InheritedNotifier<ThemeController> {
  const ThemeControllerScope({
    required ThemeController controller,
    required super.child,
    super.key,
  }) : super(notifier: controller);

  static ThemeController? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<ThemeControllerScope>()
        ?.notifier;
  }

  static ThemeController of(BuildContext context) {
    final controller = maybeOf(context);
    assert(controller != null, 'No ThemeControllerScope found in context.');
    return controller!;
  }
}
