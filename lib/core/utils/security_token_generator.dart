import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Cryptographic random helpers for internal IDs, OAuth state, and PKCE S256.
abstract final class SecurityTokenGenerator {
  static final Random _secureRandom = Random.secure();

  /// Generates a random RFC 4122 version 4 UUID using OS CSPRNG.
  static String generateUuidV4() {
    final bytes = _randomBytes(16);
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;

    final hex = StringBuffer();
    for (var i = 0; i < bytes.length; i++) {
      if (i == 4 || i == 6 || i == 8 || i == 10) {
        hex.write('-');
      }
      hex.write(bytes[i].toRadixString(16).padLeft(2, '0'));
    }
    return hex.toString();
  }

  /// Generates a URL-safe high-entropy random string (unpadded base64url).
  ///
  /// 32 random bytes yields 43 base64url characters, meeting RFC 7636 PKCE
  /// verifier length requirements (43..128 chars) and OAuth CSRF state entropy.
  static String generateUrlSafeToken({int byteLength = 32}) {
    if (byteLength < 16) {
      throw ArgumentError.value(byteLength, 'byteLength', 'Must be >= 16 bytes');
    }
    return _base64UrlNoPadding(_randomBytes(byteLength));
  }

  /// Computes RFC 7636 PKCE S256 code challenge from [codeVerifier].
  static String derivePkceS256Challenge(String codeVerifier) {
    final digest = sha256.convert(ascii.encode(codeVerifier));
    return _base64UrlNoPadding(Uint8List.fromList(digest.bytes));
  }

  /// Constant-time string comparison to avoid timing leaks on OAuth state checks.
  static bool constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    if (aBytes.length != bBytes.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < aBytes.length; i++) {
      diff |= aBytes[i] ^ bBytes[i];
    }
    return diff == 0;
  }

  static Uint8List _randomBytes(int count) {
    final bytes = Uint8List(count);
    for (var i = 0; i < count; i++) {
      bytes[i] = _secureRandom.nextInt(256);
    }
    return bytes;
  }

  static String _base64UrlNoPadding(Uint8List bytes) {
    return base64Url.encode(bytes).replaceAll('=', '');
  }
}
