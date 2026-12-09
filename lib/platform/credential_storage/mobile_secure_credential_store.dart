import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/errors/app_exceptions.dart';
import 'credential_store.dart';

/// Secure credential store for Android/iOS backed by OS Keystore/Keychain
/// via `flutter_secure_storage`.
class MobileSecureCredentialStore implements CredentialStore {
  MobileSecureCredentialStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
            );

  final FlutterSecureStorage _storage;

  @override
  Future<void> write({
    required String key,
    required String secret,
    String? label,
  }) async {
    try {
      await _storage.write(key: key, value: secret);
    } catch (_) {
      throw const CredentialStorageException(
        'Gagal menyimpan sesi aman pada perangkat. Silakan coba lagi.',
        code: 'mobile_secure_write_failed',
      );
    }
  }

  @override
  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (_) {
      throw const CredentialStorageException(
        'Gagal membaca sesi aman dari perangkat.',
        code: 'mobile_secure_read_failed',
      );
    }
  }

  @override
  Future<void> delete(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (_) {
      throw const CredentialStorageException(
        'Gagal menghapus sesi aman dari perangkat.',
        code: 'mobile_secure_delete_failed',
      );
    }
  }
}
