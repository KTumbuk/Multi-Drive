import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Resolves the Multi Drive backend API base URL without hardcoding credentials.
///
/// Precedence:
/// 1. `--dart-define=MULTIDRIVE_API_BASE_URL=http://...`
/// 2. Process environment variable `MULTIDRIVE_API_BASE_URL`
/// 3. Optional local config file (`config/backend_config.local.json` or user app-data)
/// 4. Default Ubuntu server endpoint (`https://pristine-manila-expire.ngrok-free.dev`)
final class BackendConfig {
  const BackendConfig({
    required this.baseUri,
    required this.source,
  });

  final Uri baseUri;
  final String source;
}

class BackendConfigLoader {
  const BackendConfigLoader();

  static const String defaultBaseUrl =
      'https://pristine-manila-expire.ngrok-free.dev';
  static const String _dartDefineBaseUrl =
      String.fromEnvironment('MULTIDRIVE_API_BASE_URL');

  Future<BackendConfig> load({
    String? userConfigPath,
    Map<String, String>? environment,
  }) async {
    final defined = _dartDefineBaseUrl.trim();
    if (defined.isNotEmpty) {
      return BackendConfig(
        baseUri: _parseBaseUri(defined),
        source: 'dart-define',
      );
    }

    final envMap = environment ?? Platform.environment;
    final fromEnv = envMap['MULTIDRIVE_API_BASE_URL']?.trim() ?? '';
    if (fromEnv.isNotEmpty) {
      return BackendConfig(
        baseUri: _parseBaseUri(fromEnv),
        source: 'environment',
      );
    }

    final candidatePaths = <String>[
      if (userConfigPath != null && userConfigPath.trim().isNotEmpty)
        userConfigPath,
      p.join(Directory.current.path, 'config', 'backend_config.local.json'),
    ];

    for (final path in candidatePaths) {
      final file = File(path);
      if (await file.exists()) {
        try {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map<String, dynamic>) {
            final url = decoded['api_base_url']?.toString().trim() ?? '';
            if (url.isNotEmpty) {
              return BackendConfig(
                baseUri: _parseBaseUri(url),
                source: path,
              );
            }
          }
        } catch (_) {
          // Fall through to default if local override file is malformed.
        }
      }
    }

    return BackendConfig(
      baseUri: _parseBaseUri(defaultBaseUrl),
      source: 'default',
    );
  }

  static Uri _parseBaseUri(String raw) {
    final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return Uri.parse(defaultBaseUrl);
    }
    return uri;
  }
}
