/// Authenticated Multi Drive registered user profile (from PostgreSQL `users`).
///
/// Never holds plaintext passwords or `password_hash`.
final class AuthUser {
  const AuthUser({
    required this.userId,
    required this.nama,
    required this.email,
    required this.createdAt,
  });

  final String userId;
  final String nama;
  final String email;
  final DateTime createdAt;

  factory AuthUser.fromJson(Map<String, dynamic> json) {
    final userId = json['user_id']?.toString().trim() ?? '';
    final nama = json['nama']?.toString().trim() ?? '';
    final email = json['email']?.toString().trim() ?? '';
    final createdAtRaw = json['created_at']?.toString() ?? '';

    if (userId.isEmpty || nama.isEmpty || email.isEmpty) {
      throw const FormatException('Respons profil pengguna dari server tidak lengkap.');
    }

    final createdAt = DateTime.tryParse(createdAtRaw)?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

    return AuthUser(
      userId: userId,
      nama: nama,
      email: email,
      createdAt: createdAt,
    );
  }

  String get initials {
    final parts = nama
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) {
      return email.isNotEmpty ? email[0].toUpperCase() : '?';
    }
    if (parts.length == 1) {
      return parts.first.substring(0, 1).toUpperCase();
    }
    return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is AuthUser &&
            other.userId == userId &&
            other.nama == nama &&
            other.email == email &&
            other.createdAt == createdAt);
  }

  @override
  int get hashCode => Object.hash(userId, nama, email, createdAt);

  @override
  String toString() => 'AuthUser(userId: $userId, email: $email)';
}

/// Active authenticated session returned by the Multi Drive backend.
///
/// [accessToken] is an opaque high-entropy bearer token stored only in
/// Windows Credential Manager and in-memory while active — never logged or
/// written to SQLite.
final class AuthSession {
  const AuthSession({
    required this.accessToken,
    required this.expiresAt,
    required this.user,
  });

  final String accessToken;
  final DateTime expiresAt;
  final AuthUser user;

  bool isExpired({DateTime? now}) {
    final current = (now ?? DateTime.now()).toUtc();
    return !expiresAt.toUtc().isAfter(current);
  }

  @override
  String toString() =>
      'AuthSession(userId: ${user.userId}, expiresAt: ${expiresAt.toUtc().toIso8601String()})';
}

/// Persisted session credentials kept inside Windows Credential Manager.
final class StoredSessionCredential {
  const StoredSessionCredential({
    required this.accessToken,
    required this.expiresAt,
  });

  final String accessToken;
  final DateTime expiresAt;

  bool isExpired({DateTime? now}) {
    final current = (now ?? DateTime.now()).toUtc();
    return !expiresAt.toUtc().isAfter(current);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'access_token': accessToken,
        'expires_at': expiresAt.toUtc().toIso8601String(),
      };

  factory StoredSessionCredential.fromJson(Map<String, dynamic> json) {
    final token = json['access_token']?.toString().trim() ?? '';
    final expiresRaw = json['expires_at']?.toString() ?? '';
    final expiresAt = DateTime.tryParse(expiresRaw)?.toUtc();
    if (token.isEmpty || expiresAt == null) {
      throw const FormatException('Format kredensial sesi tersimpan tidak valid.');
    }
    return StoredSessionCredential(
      accessToken: token,
      expiresAt: expiresAt,
    );
  }

  @override
  String toString() =>
      'StoredSessionCredential(expiresAt: ${expiresAt.toUtc().toIso8601String()})';
}
