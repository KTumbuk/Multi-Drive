import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Non-committed Google OAuth 2.0 Desktop client configuration.
///
/// Google Desktop OAuth clients use a `client_id` and `client_secret` supplied
/// locally by the developer (never committed to Git).
final class GoogleOAuthConfig {
  GoogleOAuthConfig({
    required this.clientId,
    required this.clientSecret,
    required this.sourceDescription,
    Uri? authorizationEndpoint,
    Uri? tokenEndpoint,
    Uri? revocationEndpoint,
    Uri? userInfoEndpoint,
    Uri? driveAboutEndpoint,
  })  : authorizationEndpoint =
            authorizationEndpoint ?? defaultAuthorizationEndpoint,
        tokenEndpoint = tokenEndpoint ?? defaultTokenEndpoint,
        revocationEndpoint = revocationEndpoint ?? defaultRevocationEndpoint,
        userInfoEndpoint = userInfoEndpoint ?? defaultUserInfoEndpoint,
        driveAboutEndpoint = driveAboutEndpoint ?? defaultDriveAboutEndpoint;

  static final Uri defaultAuthorizationEndpoint =
      Uri.parse('https://accounts.google.com/o/oauth2/v2/auth');
  static final Uri defaultTokenEndpoint =
      Uri.parse('https://oauth2.googleapis.com/token');
  static final Uri defaultRevocationEndpoint =
      Uri.parse('https://oauth2.googleapis.com/revoke');
  static final Uri defaultUserInfoEndpoint =
      Uri.parse('https://openidconnect.googleapis.com/v1/userinfo');
  static final Uri defaultDriveAboutEndpoint =
      Uri.parse('https://www.googleapis.com/drive/v3/about');

  final String clientId;
  final String clientSecret;
  final String sourceDescription;
  final Uri authorizationEndpoint;
  final Uri tokenEndpoint;
  final Uri revocationEndpoint;
  final Uri userInfoEndpoint;
  final Uri driveAboutEndpoint;

  /// Redacts client secret so logs or exception summaries never leak it.
  @override
  String toString() =>
      'GoogleOAuthConfig(source: $sourceDescription, clientIdConfigured: ${clientId.isNotEmpty}, '
      'clientSecretConfigured: ${clientSecret.isNotEmpty})';
}

/// Outcome of loading local Google OAuth configuration.
final class GoogleOAuthConfigLoadResult {
  const GoogleOAuthConfigLoadResult._({
    this.config,
    this.issueMessage,
  });

  const GoogleOAuthConfigLoadResult.loaded(GoogleOAuthConfig config)
      : this._(config: config);

  const GoogleOAuthConfigLoadResult.missing(String issueMessage)
      : this._(issueMessage: issueMessage);

  final GoogleOAuthConfig? config;
  final String? issueMessage;

  bool get isConfigured => config != null;
}

/// Resolves Google OAuth Desktop credentials from local, untracked sources.
///
/// Lookup priority:
/// 1. `--dart-define=GOOGLE_CLIENT_ID=...` and `--dart-define=GOOGLE_CLIENT_SECRET=...`
/// 2. Environment variables `MULTIDRIVE_GOOGLE_CLIENT_ID` and `MULTIDRIVE_GOOGLE_CLIENT_SECRET`
/// 3. JSON file pointed to by `MULTIDRIVE_GOOGLE_OAUTH_CONFIG`
/// 4. Per-user JSON file `%LOCALAPPDATA%\MultiDrive\google_oauth_client.json`
/// 5. Workspace-local untracked file `config/google_oauth_client.local.json`
class GoogleOAuthConfigLoader {
  const GoogleOAuthConfigLoader();

  static const String _dartDefineClientId =
      String.fromEnvironment('GOOGLE_CLIENT_ID');
  static const String _dartDefineClientSecret =
      String.fromEnvironment('GOOGLE_CLIENT_SECRET');

  Future<GoogleOAuthConfigLoadResult> load({
    String? userConfigPath,
    String? workingDirectory,
    Map<String, String>? environment,
    String? overrideDefineClientId,
    String? overrideDefineClientSecret,
  }) async {
    final env = environment ?? Platform.environment;
    final defineId = (overrideDefineClientId ?? _dartDefineClientId).trim();
    final defineSecret =
        (overrideDefineClientSecret ?? _dartDefineClientSecret).trim();

    if (defineId.isNotEmpty || defineSecret.isNotEmpty) {
      return _validatePair(
        clientId: defineId,
        clientSecret: defineSecret,
        sourceDescription: '--dart-define',
      );
    }

    final envId = (env['MULTIDRIVE_GOOGLE_CLIENT_ID'] ?? '').trim();
    final envSecret = (env['MULTIDRIVE_GOOGLE_CLIENT_SECRET'] ?? '').trim();
    if (envId.isNotEmpty || envSecret.isNotEmpty) {
      return _validatePair(
        clientId: envId,
        clientSecret: envSecret,
        sourceDescription: 'variabel lingkungan',
      );
    }

    final candidatePaths = <String>[
      if ((env['MULTIDRIVE_GOOGLE_OAUTH_CONFIG'] ?? '').trim().isNotEmpty)
        env['MULTIDRIVE_GOOGLE_OAUTH_CONFIG']!.trim(),
      if (userConfigPath != null && userConfigPath.trim().isNotEmpty)
        userConfigPath.trim(),
      p.join(
        workingDirectory ?? Directory.current.path,
        'config',
        'google_oauth_client.local.json',
      ),
    ];

    for (final candidatePath in candidatePaths) {
      final file = File(candidatePath);
      if (!await file.exists()) {
        continue;
      }
      return _parseJsonFile(file);
    }

    return const GoogleOAuthConfigLoadResult.missing(
      'Konfigurasi Google OAuth Desktop belum ditemukan. '
      'Simpan file JSON kredensial Google Cloud (Desktop app) ke '
      'config/google_oauth_client.local.json atau %LOCALAPPDATA%\\MultiDrive\\google_oauth_client.json, '
      'atau jalankan dengan --dart-define=GOOGLE_CLIENT_ID=... dan --dart-define=GOOGLE_CLIENT_SECRET=....',
    );
  }

  Future<GoogleOAuthConfigLoadResult> _parseJsonFile(File file) async {
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) {
        return GoogleOAuthConfigLoadResult.missing(
          'File konfigurasi Google OAuth (${p.basename(file.path)}) bukan objek JSON yang valid.',
        );
      }

      // Support both Google Cloud Console's {"installed": {...}} format and flat JSON.
      final section = decoded['installed'] is Map<String, Object?>
          ? decoded['installed']! as Map<String, Object?>
          : decoded;

      final clientId = (section['client_id'] as String? ?? '').trim();
      final clientSecret = (section['client_secret'] as String? ?? '').trim();

      return _validatePair(
        clientId: clientId,
        clientSecret: clientSecret,
        sourceDescription: p.basename(file.path),
      );
    } catch (_) {
      return GoogleOAuthConfigLoadResult.missing(
        'Gagal membaca file konfigurasi Google OAuth (${p.basename(file.path)}). '
        'Pastikan format JSON sesuai contoh di config/google_oauth_client.example.json.',
      );
    }
  }

  GoogleOAuthConfigLoadResult _validatePair({
    required String clientId,
    required String clientSecret,
    required String sourceDescription,
  }) {
    if (clientId.isEmpty || _looksLikePlaceholder(clientId)) {
      return GoogleOAuthConfigLoadResult.missing(
        'Google OAuth client_id dari $sourceDescription kosong atau masih berupa placeholder. '
        'Gunakan OAuth Client ID bertipe Desktop app dari Google Cloud Console.',
      );
    }
    if (clientSecret.isEmpty || _looksLikePlaceholder(clientSecret)) {
      return GoogleOAuthConfigLoadResult.missing(
        'Google OAuth client_secret dari $sourceDescription kosong atau masih berupa placeholder. '
        'Klien Google OAuth Desktop memerlukan client_id dan client_secret.',
      );
    }
    return GoogleOAuthConfigLoadResult.loaded(
      GoogleOAuthConfig(
        clientId: clientId,
        clientSecret: clientSecret,
        sourceDescription: sourceDescription,
      ),
    );
  }

  bool _looksLikePlaceholder(String value) {
    final upper = value.toUpperCase();
    return upper.startsWith('YOUR_') ||
        upper.startsWith('REPLACE_') ||
        upper.contains('CHANGE_ME') ||
        (value.startsWith('<') && value.endsWith('>'));
  }
}
