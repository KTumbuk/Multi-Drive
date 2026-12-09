import 'dart:convert';

/// Sensitive OAuth token bundle stored exclusively in OS secure credential storage.
///
/// Never write this object to SQLite, logs, or plaintext files.
final class OAuthCredentials {
  const OAuthCredentials({
    required this.accessToken,
    required this.expiresAt,
    this.refreshToken,
    this.tokenType = 'Bearer',
    this.scopes = const <String>[],
  });

  final String accessToken;
  final String? refreshToken;
  final DateTime expiresAt;
  final String tokenType;
  final List<String> scopes;

  bool get hasRefreshToken =>
      refreshToken != null && refreshToken!.trim().isNotEmpty;

  /// Returns true when the access token has expired or is within [leeway].
  bool isExpired({
    DateTime? now,
    Duration leeway = const Duration(minutes: 2),
  }) {
    final current = (now ?? DateTime.now().toUtc()).toUtc();
    return !expiresAt.toUtc().isAfter(current.add(leeway));
  }

  OAuthCredentials copyWith({
    String? accessToken,
    String? refreshToken,
    DateTime? expiresAt,
    String? tokenType,
    List<String>? scopes,
  }) {
    return OAuthCredentials(
      accessToken: accessToken ?? this.accessToken,
      refreshToken: refreshToken ?? this.refreshToken,
      expiresAt: expiresAt ?? this.expiresAt,
      tokenType: tokenType ?? this.tokenType,
      scopes: scopes ?? this.scopes,
    );
  }

  /// Compact JSON representation kept well under the 2560-byte Win32 credential limit.
  String toJsonString() {
    return jsonEncode(<String, Object?>{
      'at': accessToken,
      if (refreshToken != null && refreshToken!.isNotEmpty) 'rt': refreshToken,
      'exp': expiresAt.toUtc().toIso8601String(),
      'tt': tokenType,
      'sc': scopes,
    });
  }

  static OAuthCredentials fromJsonString(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('Format kredensial OAuth tidak valid.');
    }
    final accessToken = decoded['at'];
    final expiresAtRaw = decoded['exp'];
    if (accessToken is! String ||
        accessToken.isEmpty ||
        expiresAtRaw is! String) {
      throw const FormatException('Field wajib kredensial OAuth tidak lengkap.');
    }
    final refreshToken = decoded['rt'] is String ? decoded['rt'] as String : null;
    final tokenType =
        decoded['tt'] is String && (decoded['tt'] as String).isNotEmpty
            ? decoded['tt'] as String
            : 'Bearer';
    final rawScopes = decoded['sc'];
    final scopes = rawScopes is List
        ? rawScopes.whereType<String>().toList(growable: false)
        : const <String>[];

    return OAuthCredentials(
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAt: DateTime.parse(expiresAtRaw).toUtc(),
      tokenType: tokenType,
      scopes: scopes,
    );
  }

  /// Redacts tokens so accidental string interpolation never leaks secrets.
  @override
  String toString() =>
      'OAuthCredentials(tokenType: $tokenType, expiresAt: ${expiresAt.toUtc().toIso8601String()}, '
      'hasRefreshToken: $hasRefreshToken, scopesCount: ${scopes.length})';
}
