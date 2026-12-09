import 'drive_account.dart';

/// Persistence contract for non-sensitive connected drive account metadata.
abstract interface class DriveAccountRepository {
  Future<List<DriveAccount>> listAll();

  Future<DriveAccount?> findById(String driveId);

  Future<DriveAccount?> findByProviderAccount({
    required DriveProvider provider,
    required String providerAccountId,
  });

  Future<void> insert(DriveAccount account);

  Future<void> update(DriveAccount account);

  Future<void> deleteById(String driveId);
}
