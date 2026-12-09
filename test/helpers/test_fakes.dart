import 'dart:async';

import 'package:multidrive/core/errors/app_exceptions.dart';
import 'package:multidrive/features/connected_drives/domain/drive_account.dart';
import 'package:multidrive/features/connected_drives/domain/drive_account_repository.dart';
import 'package:multidrive/features/connected_drives/domain/drive_provider_client.dart';
import 'package:multidrive/features/connected_drives/domain/oauth_credentials.dart';
import 'package:multidrive/platform/credential_storage/credential_store.dart';

/// Test-only in-memory [DriveAccountRepository] safe inside Flutter's FakeAsync widget tests.
class InMemoryDriveAccountRepository implements DriveAccountRepository {
  final Map<String, DriveAccount> _records = <String, DriveAccount>{};
  bool failNextInsert = false;

  @override
  Future<List<DriveAccount>> listAll() async {
    final list = _records.values.toList()
      ..sort((a, b) => a.connectedAt.compareTo(b.connectedAt));
    return list;
  }

  @override
  Future<DriveAccount?> findById(String driveId) async => _records[driveId];

  @override
  Future<DriveAccount?> findByProviderAccount({
    required DriveProvider provider,
    required String providerAccountId,
  }) async {
    for (final account in _records.values) {
      if (account.provider == provider &&
          account.providerAccountId == providerAccountId) {
        return account;
      }
    }
    return null;
  }

  @override
  Future<void> insert(DriveAccount account) async {
    if (failNextInsert) {
      failNextInsert = false;
      throw const LocalStorageException(
        'Simulasi kegagalan penyimpanan SQLite.',
        code: 'simulated_insert_failure',
      );
    }
    _records[account.driveId] = account;
  }

  @override
  Future<void> update(DriveAccount account) async {
    _records[account.driveId] = account;
  }

  @override
  Future<void> deleteById(String driveId) async {
    _records.remove(driveId);
  }
}

/// Test-only in-memory [CredentialStore]. Never used in production.
class InMemoryCredentialStore implements CredentialStore {
  final Map<String, String> values = <String, String>{};
  final Map<String, String?> labels = <String, String?>{};
  bool failNextWrite = false;

  @override
  Future<void> write({
    required String key,
    required String secret,
    String? label,
  }) async {
    if (failNextWrite) {
      failNextWrite = false;
      throw Exception('Simulated credential write failure');
    }
    values[key] = secret;
    labels[key] = label;
  }

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> delete(String key) async {
    values.remove(key);
    labels.remove(key);
  }
}

/// Controllable fake [DriveProviderClient] for deterministic automated tests.
class FakeGoogleDriveProviderClient implements DriveProviderClient {
  FakeGoogleDriveProviderClient({
    this.configured = true,
    this.issueMessage,
  });

  bool configured;
  String? issueMessage;
  bool Function(List<String> grantedScopes)? onHasRequiredScopes;

  Future<ProviderAuthorizationResult> Function({
    String? loginHint,
    void Function(AuthCancellationHandle handle)? onCancelHandleReady,
  })? onAuthorize;

  Future<OAuthCredentials> Function({
    required String refreshToken,
    List<String> previousScopes,
  })? onRefresh;

  Future<ProviderAccountIdentity> Function(String accessToken)? onVerify;

  final List<String> revokedTokens = <String>[];

  @override
  DriveProvider get provider => DriveProvider.googleDrive;

  @override
  bool get isConfigured => configured;

  @override
  String? get configurationIssueMessage => issueMessage;

  @override
  bool hasRequiredScopes(List<String> grantedScopes) {
    final checker = onHasRequiredScopes;
    if (checker != null) {
      return checker(grantedScopes);
    }
    return true;
  }

  @override
  Future<ProviderAuthorizationResult> authorize({
    String? loginHint,
    void Function(AuthCancellationHandle handle)? onCancelHandleReady,
  }) {
    final handler = onAuthorize;
    if (handler == null) {
      throw StateError('FakeGoogleDriveProviderClient.onAuthorize not set');
    }
    return handler(
      loginHint: loginHint,
      onCancelHandleReady: onCancelHandleReady,
    );
  }

  @override
  Future<OAuthCredentials> refreshCredentials({
    required String refreshToken,
    List<String> previousScopes = const <String>[],
  }) {
    final handler = onRefresh;
    if (handler == null) {
      throw StateError('FakeGoogleDriveProviderClient.onRefresh not set');
    }
    return handler(
      refreshToken: refreshToken,
      previousScopes: previousScopes,
    );
  }

  @override
  Future<ProviderAccountIdentity> verifyAccessToken(String accessToken) {
    final handler = onVerify;
    if (handler == null) {
      throw StateError('FakeGoogleDriveProviderClient.onVerify not set');
    }
    return handler(accessToken);
  }

  @override
  Future<void> revokeTokenBestEffort(String token) async {
    revokedTokens.add(token);
  }
}

final class TestCancelHandle implements AuthCancellationHandle {
  TestCancelHandle(this._onCancel);

  final Future<void> Function() _onCancel;

  @override
  Future<void> cancel() => _onCancel();
}
