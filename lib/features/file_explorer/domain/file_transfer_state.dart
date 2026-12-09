import 'package:flutter/foundation.dart';

/// Callback receiving transferred bytes and optional total byte size.
typedef TransferProgressCallback = void Function(
  int transferredBytes,
  int? totalBytes,
);

/// Cooperative cancellation token for active uploads and downloads.
class TransferCancelToken {
  bool _isCancelled = false;
  final List<VoidCallback> _listeners = <VoidCallback>[];

  bool get isCancelled => _isCancelled;

  void addListener(VoidCallback listener) {
    if (_isCancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void cancel() {
    if (_isCancelled) {
      return;
    }
    _isCancelled = true;
    for (final listener in List<VoidCallback>.of(_listeners)) {
      listener();
    }
    _listeners.clear();
  }
}

enum FileTransferKind {
  upload('Mengunggah'),
  download('Mengunduh'),
  export('Mengekspor');

  const FileTransferKind(this.verbLabel);

  final String verbLabel;
}

/// Live UI progress snapshot for an ongoing upload, download, or export.
final class ActiveFileTransfer {
  const ActiveFileTransfer({
    required this.id,
    required this.kind,
    required this.fileName,
    required this.accountEmail,
    required this.transferredBytes,
    this.totalBytes,
    required this.cancelToken,
  });

  final String id;
  final FileTransferKind kind;
  final String fileName;
  final String accountEmail;
  final int transferredBytes;
  final int? totalBytes;
  final TransferCancelToken cancelToken;

  double? get fraction {
    final total = totalBytes;
    if (total == null || total <= 0) {
      return null;
    }
    return (transferredBytes / total).clamp(0.0, 1.0);
  }

  ActiveFileTransfer copyWith({
    int? transferredBytes,
    int? totalBytes,
  }) {
    return ActiveFileTransfer(
      id: id,
      kind: kind,
      fileName: fileName,
      accountEmail: accountEmail,
      transferredBytes: transferredBytes ?? this.transferredBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      cancelToken: cancelToken,
    );
  }
}
