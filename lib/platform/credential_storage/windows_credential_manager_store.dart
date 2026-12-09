import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../core/errors/app_exceptions.dart';
import 'credential_store.dart';

// Win32 <wincred.h> constants.
const int _credTypeGeneric = 1;
const int _credPersistLocalMachine = 2;
const int _credMaxCredentialBlobSize = 5 * 512; // 2560 bytes per Win32 docs.
const int _errorNotFound = 1168; // ERROR_NOT_FOUND

final class _FileTime extends Struct {
  @Uint32()
  external int dwLowDateTime;

  @Uint32()
  external int dwHighDateTime;
}

/// Win32 `CREDENTIALW` structure from `<wincred.h>`.
///
/// Dart FFI aligns fields automatically to match native ABI padding on x64/arm64.
final class _CredentialW extends Struct {
  @Uint32()
  external int flags;

  @Uint32()
  external int type;

  external Pointer<Utf16> targetName;
  external Pointer<Utf16> comment;
  external _FileTime lastWritten;

  @Uint32()
  external int credentialBlobSize;

  external Pointer<Uint8> credentialBlob;

  @Uint32()
  external int persist;

  @Uint32()
  external int attributeCount;

  external Pointer<Void> attributes;
  external Pointer<Utf16> targetAlias;
  external Pointer<Utf16> userName;
}

typedef _CredWriteWNative = Int32 Function(
  Pointer<_CredentialW> credential,
  Uint32 flags,
);
typedef _CredWriteWDart = int Function(
  Pointer<_CredentialW> credential,
  int flags,
);

typedef _CredReadWNative = Int32 Function(
  Pointer<Utf16> targetName,
  Uint32 type,
  Uint32 flags,
  Pointer<Pointer<_CredentialW>> credential,
);
typedef _CredReadWDart = int Function(
  Pointer<Utf16> targetName,
  int type,
  int flags,
  Pointer<Pointer<_CredentialW>> credential,
);

typedef _CredDeleteWNative = Int32 Function(
  Pointer<Utf16> targetName,
  Uint32 type,
  Uint32 flags,
);
typedef _CredDeleteWDart = int Function(
  Pointer<Utf16> targetName,
  int type,
  int flags,
);

typedef _CredFreeNative = Void Function(Pointer<Void> buffer);
typedef _CredFreeDart = void Function(Pointer<Void> buffer);

typedef _GetLastErrorNative = Uint32 Function();
typedef _GetLastErrorDart = int Function();

/// Stores OAuth credentials directly in Windows Credential Manager via Win32
/// `advapi32.dll` (`CredWriteW`, `CredReadW`, `CredDeleteW`, `CredFree`).
///
/// Each connected account uses an independent Generic Credential target key
/// persisted at `CRED_PERSIST_LOCAL_MACHINE` (scoped to the current Windows
/// user profile on this computer, requiring no administrator privileges).
class WindowsCredentialManagerStore implements CredentialStore {
  WindowsCredentialManagerStore() {
    if (!Platform.isWindows) {
      throw UnsupportedError(
        'WindowsCredentialManagerStore hanya dapat digunakan pada Windows.',
      );
    }
    final advapi32 = DynamicLibrary.open('advapi32.dll');
    final kernel32 = DynamicLibrary.open('kernel32.dll');

    _credWriteW = advapi32
        .lookupFunction<_CredWriteWNative, _CredWriteWDart>('CredWriteW');
    _credReadW = advapi32
        .lookupFunction<_CredReadWNative, _CredReadWDart>('CredReadW');
    _credDeleteW = advapi32
        .lookupFunction<_CredDeleteWNative, _CredDeleteWDart>('CredDeleteW');
    _credFree =
        advapi32.lookupFunction<_CredFreeNative, _CredFreeDart>('CredFree');
    _getLastError = kernel32
        .lookupFunction<_GetLastErrorNative, _GetLastErrorDart>('GetLastError');
  }

  late final _CredWriteWDart _credWriteW;
  late final _CredReadWDart _credReadW;
  late final _CredDeleteWDart _credDeleteW;
  late final _CredFreeDart _credFree;
  late final _GetLastErrorDart _getLastError;

  @override
  Future<void> write({
    required String key,
    required String secret,
    String? label,
  }) async {
    _validateKey(key);
    final secretBytes = Uint8List.fromList(utf8.encode(secret));
    if (secretBytes.length > _credMaxCredentialBlobSize) {
      throw const CredentialStorageException(
        'Ukuran kredensial OAuth melebihi batas Windows Credential Manager (2560 byte).',
        code: 'credential_blob_too_large',
      );
    }

    final targetNamePtr = key.toNativeUtf16(allocator: calloc);
    final commentPtr =
        'Multi Drive Google OAuth token'.toNativeUtf16(allocator: calloc);
    final userNamePtr =
        (label != null && label.trim().isNotEmpty ? label.trim() : 'MultiDrive')
            .toNativeUtf16(allocator: calloc);
    final blobPtr = calloc<Uint8>(secretBytes.isEmpty ? 1 : secretBytes.length);
    final credentialPtr = calloc<_CredentialW>();

    try {
      final blobView = blobPtr.asTypedList(secretBytes.length);
      blobView.setAll(0, secretBytes);

      final cred = credentialPtr.ref;
      cred.flags = 0;
      cred.type = _credTypeGeneric;
      cred.targetName = targetNamePtr;
      cred.comment = commentPtr;
      cred.credentialBlobSize = secretBytes.length;
      cred.credentialBlob = blobPtr;
      cred.persist = _credPersistLocalMachine;
      cred.attributeCount = 0;
      cred.attributes = nullptr;
      cred.targetAlias = nullptr;
      cred.userName = userNamePtr;

      final ok = _credWriteW(credentialPtr, 0);
      if (ok == 0) {
        final winError = _getLastError();
        throw CredentialStorageException(
          'Gagal menyimpan kredensial ke Windows Credential Manager (kode Win32: $winError).',
          code: 'win32_$winError',
        );
      }
    } finally {
      // Wipe native secret buffer before freeing memory.
      for (var i = 0; i < secretBytes.length; i++) {
        blobPtr[i] = 0;
      }
      calloc.free(targetNamePtr);
      calloc.free(commentPtr);
      calloc.free(userNamePtr);
      calloc.free(blobPtr);
      calloc.free(credentialPtr);
    }
  }

  @override
  Future<String?> read(String key) async {
    _validateKey(key);

    final targetNamePtr = key.toNativeUtf16(allocator: calloc);
    final outCredentialPtr = calloc<Pointer<_CredentialW>>();
    outCredentialPtr.value = nullptr;

    try {
      final ok = _credReadW(targetNamePtr, _credTypeGeneric, 0, outCredentialPtr);
      if (ok == 0) {
        final winError = _getLastError();
        if (winError == _errorNotFound) {
          return null;
        }
        throw CredentialStorageException(
          'Gagal membaca kredensial dari Windows Credential Manager (kode Win32: $winError).',
          code: 'win32_$winError',
        );
      }

      final credPtr = outCredentialPtr.value;
      if (credPtr == nullptr) {
        return null;
      }
      try {
        final cred = credPtr.ref;
        final length = cred.credentialBlobSize;
        if (length == 0 || cred.credentialBlob == nullptr) {
          return '';
        }
        final copy = Uint8List.fromList(cred.credentialBlob.asTypedList(length));
        return utf8.decode(copy);
      } finally {
        _credFree(credPtr.cast<Void>());
      }
    } finally {
      calloc.free(targetNamePtr);
      calloc.free(outCredentialPtr);
    }
  }

  @override
  Future<void> delete(String key) async {
    _validateKey(key);

    final targetNamePtr = key.toNativeUtf16(allocator: calloc);
    try {
      final ok = _credDeleteW(targetNamePtr, _credTypeGeneric, 0);
      if (ok == 0) {
        final winError = _getLastError();
        if (winError == _errorNotFound) {
          return;
        }
        throw CredentialStorageException(
          'Gagal menghapus kredensial dari Windows Credential Manager (kode Win32: $winError).',
          code: 'win32_$winError',
        );
      }
    } finally {
      calloc.free(targetNamePtr);
    }
  }

  void _validateKey(String key) {
    if (key.trim().isEmpty) {
      throw const CredentialStorageException(
        'Referensi kredensial tidak valid.',
        code: 'empty_credential_key',
      );
    }
  }
}
