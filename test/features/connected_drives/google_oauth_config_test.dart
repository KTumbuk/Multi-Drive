import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:multidrive/features/connected_drives/data/google/google_oauth_config.dart';
import 'package:path/path.dart' as p;

void main() {
  group('GoogleOAuthConfigLoader', () {
    test('loads Google Cloud Console installed JSON format', () async {
      final tempDir = await Directory.systemTemp.createTemp('multidrive_cfg_');
      addTearDown(() => tempDir.delete(recursive: true));

      final configFile = File(p.join(tempDir.path, 'google_oauth_client.json'));
      await configFile.writeAsString('''
{
  "installed": {
    "client_id": "1234567890-abc.apps.googleusercontent.com",
    "client_secret": "GOCSPX-test-secret-value"
  }
}
''');

      final result = await const GoogleOAuthConfigLoader().load(
        userConfigPath: configFile.path,
        workingDirectory: tempDir.path,
        environment: const <String, String>{},
        overrideDefineClientId: '',
        overrideDefineClientSecret: '',
      );

      expect(result.isConfigured, isTrue);
      expect(
        result.config!.clientId,
        equals('1234567890-abc.apps.googleusercontent.com'),
      );
      expect(result.config!.clientSecret, equals('GOCSPX-test-secret-value'));
      expect(
        result.config.toString(),
        isNot(contains('GOCSPX-test-secret-value')),
      );
    });

    test('rejects placeholder values as unconfigured', () async {
      final result = await const GoogleOAuthConfigLoader().load(
        environment: const <String, String>{
          'MULTIDRIVE_GOOGLE_CLIENT_ID':
              'YOUR_GOOGLE_DESKTOP_CLIENT_ID.apps.googleusercontent.com',
          'MULTIDRIVE_GOOGLE_CLIENT_SECRET': 'YOUR_GOOGLE_DESKTOP_CLIENT_SECRET',
        },
        overrideDefineClientId: '',
        overrideDefineClientSecret: '',
      );

      expect(result.isConfigured, isFalse);
      expect(result.issueMessage, contains('placeholder'));
    });

    test('prioritizes --dart-define over environment variables', () async {
      final result = await const GoogleOAuthConfigLoader().load(
        environment: const <String, String>{
          'MULTIDRIVE_GOOGLE_CLIENT_ID': 'env-client-id',
          'MULTIDRIVE_GOOGLE_CLIENT_SECRET': 'env-secret',
        },
        overrideDefineClientId: 'define-client-id',
        overrideDefineClientSecret: 'define-secret',
      );

      expect(result.isConfigured, isTrue);
      expect(result.config!.clientId, equals('define-client-id'));
      expect(result.config!.clientSecret, equals('define-secret'));
      expect(result.config!.sourceDescription, equals('--dart-define'));
    });
  });
}
