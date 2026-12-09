import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Resolves per-user writable application directories without admin privileges.
class AppStoragePaths {
  const AppStoragePaths();

  static const String appFolderName = 'MultiDrive';
  static const String oauthConfigFileName = 'google_oauth_client.json';
  static const String backendConfigFileName = 'backend_config.local.json';
  static const String themeConfigFileName = 'theme_preference.json';

  /// Returns the writable per-user directory for Multi Drive local config files.
  Future<Directory> getAppDataDirectory() async {
    Directory directory;
    if (Platform.isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA'];
      if (localAppData != null && localAppData.trim().isNotEmpty) {
        directory = Directory(p.join(localAppData, appFolderName));
      } else {
        directory = await getApplicationSupportDirectory();
      }
    } else {
      directory = await getApplicationSupportDirectory();
    }
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return directory;
  }

  /// Full path to an optional per-user local Google OAuth client config file.
  Future<String> getUserOAuthConfigPath() async {
    final dir = await getAppDataDirectory();
    return p.join(dir.path, oauthConfigFileName);
  }

  /// Full path to an optional per-user backend API base URL override file.
  Future<String> getUserBackendConfigPath() async {
    final dir = await getAppDataDirectory();
    return p.join(dir.path, backendConfigFileName);
  }

  /// Full path to the persisted theme mode preference file.
  Future<String> getUserThemeConfigPath() async {
    final dir = await getAppDataDirectory();
    return p.join(dir.path, themeConfigFileName);
  }
}
