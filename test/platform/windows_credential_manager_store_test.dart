import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:multidrive/core/errors/app_exceptions.dart';
import 'package:multidrive/core/utils/security_token_generator.dart';
import 'package:multidrive/platform/credential_storage/windows_credential_manager_store.dart';

void main() {
  group(
    'WindowsCredentialManagerStore (real Win32 advapi32.dll)',
    () {
      test(
        'stores, isolates, reads, updates, and deletes independent credentials in Windows Credential Manager',
        () async {
          final store = WindowsCredentialManagerStore();
          final runId = SecurityTokenGenerator.generateUuidV4();
          final keyA = 'MultiDriveTest:oauth:google_drive:accA-$runId';
          final keyB = 'MultiDriveTest:oauth:google_drive:accB-$runId';

          addTearDown(() async {
            await store.delete(keyA);
            await store.delete(keyB);
          });

          const secretA =
              '{"at":"access-A-123","rt":"refresh-A-456","exp":"2026-11-24T00:00:00Z"}';
          const secretB =
              '{"at":"access-B-789","rt":"refresh-B-012","exp":"2026-11-24T01:00:00Z"}';

          await store.write(
            key: keyA,
            secret: secretA,
            label: 'personal@example.com',
          );
          await store.write(
            key: keyB,
            secret: secretB,
            label: 'work@example.com',
          );

          // Verify both entries exist independently through a fresh store instance.
          final secondInstance = WindowsCredentialManagerStore();
          expect(await secondInstance.read(keyA), equals(secretA));
          expect(await secondInstance.read(keyB), equals(secretB));

          // Confirm Windows Credential Manager itself lists both targets via cmdkey.
          final cmdkeyResult = await Process.run('cmdkey', const <String>['/list']);
          expect(cmdkeyResult.exitCode, equals(0));
          final cmdkeyOutput = cmdkeyResult.stdout as String;
          expect(cmdkeyOutput, contains(keyA));
          expect(cmdkeyOutput, contains(keyB));

          // Updating account A must not disturb account B.
          const updatedSecretA =
              '{"at":"access-A-updated","rt":"refresh-A-456","exp":"2026-11-24T02:00:00Z"}';
          await store.write(
            key: keyA,
            secret: updatedSecretA,
            label: 'personal@example.com',
          );
          expect(await store.read(keyA), equals(updatedSecretA));
          expect(await store.read(keyB), equals(secretB));

          // Deleting account A must remove only account A and preserve account B.
          await store.delete(keyA);
          expect(await store.read(keyA), isNull);
          expect(await store.read(keyB), equals(secretB));

          // Deleting an already-absent key is idempotent.
          await store.delete(keyA);
        },
      );

      test('rejects credential payloads exceeding Win32 2560-byte blob limit', () async {
        final store = WindowsCredentialManagerStore();
        final oversized = 'x' * 2600;
        await expectLater(
          store.write(
            key: 'MultiDriveTest:oversized',
            secret: oversized,
          ),
          throwsA(isA<CredentialStorageException>()),
        );
      });
    },
    skip: !Platform.isWindows,
  );
}
