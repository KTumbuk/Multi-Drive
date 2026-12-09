/// Client-side input validators with consistent Bahasa Indonesia error messages.
///
/// Mirrors server-side validation rules; the backend remains the security authority.
abstract final class AuthValidators {
  static final RegExp _emailRegex = RegExp(
    r'^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$',
  );
  static final RegExp _hasLetterRegex = RegExp(r'[A-Za-z]');
  static final RegExp _hasDigitRegex = RegExp(r'[0-9]');

  static String? validateNama(String? raw) {
    final value = (raw ?? '').trim();
    if (value.isEmpty) {
      return 'Nama lengkap wajib diisi.';
    }
    if (value.length < 2) {
      return 'Nama lengkap minimal 2 karakter.';
    }
    if (value.length > 120) {
      return 'Nama lengkap maksimal 120 karakter.';
    }
    return null;
  }

  static String? validateEmail(String? raw) {
    final value = (raw ?? '').trim();
    if (value.isEmpty) {
      return 'Email wajib diisi.';
    }
    if (value.length > 254 || !_emailRegex.hasMatch(value)) {
      return 'Masukkan alamat email yang valid.';
    }
    return null;
  }

  static String? validateLoginPassword(String? raw) {
    final value = raw ?? '';
    if (value.isEmpty) {
      return 'Kata sandi wajib diisi.';
    }
    return null;
  }

  static String? validateRegistrationPassword(String? raw) {
    final value = raw ?? '';
    if (value.isEmpty) {
      return 'Kata sandi wajib diisi.';
    }
    if (value.length < 8) {
      return 'Kata sandi minimal 8 karakter.';
    }
    if (value.length > 128) {
      return 'Kata sandi maksimal 128 karakter.';
    }
    if (!_hasLetterRegex.hasMatch(value) || !_hasDigitRegex.hasMatch(value)) {
      return 'Kata sandi harus mengandung minimal satu huruf dan satu angka.';
    }
    return null;
  }

  static String? validateKonfirmasiPassword(
    String? raw, {
    required String password,
  }) {
    final value = raw ?? '';
    if (value.isEmpty) {
      return 'Konfirmasi kata sandi wajib diisi.';
    }
    if (value != password) {
      return 'Konfirmasi kata sandi tidak cocok.';
    }
    return null;
  }
}
