/// Human-readable file size and MIME type helpers for Indonesian UI.
abstract final class FileFormatters {
  static const String googleFolderMimeType =
      'application/vnd.google-apps.folder';

  static String formatSize(int? bytes) {
    if (bytes == null || bytes < 0) {
      return '—';
    }
    if (bytes < 1024) {
      return '$bytes B';
    }
    const units = <String>['KB', 'MB', 'GB', 'TB'];
    var value = bytes / 1024.0;
    var unitIndex = 0;
    while (value >= 1024.0 && unitIndex < units.length - 1) {
      value /= 1024.0;
      unitIndex++;
    }
    final formatted = value >= 100
        ? value.toStringAsFixed(0)
        : value.toStringAsFixed(1);
    return '$formatted ${units[unitIndex]}';
  }

  static String friendlyTypeLabel(String mimeType) {
    final lower = mimeType.toLowerCase();
    if (lower == googleFolderMimeType) {
      return 'Folder';
    }
    if (lower == 'application/vnd.google-apps.document') {
      return 'Google Docs';
    }
    if (lower == 'application/vnd.google-apps.spreadsheet') {
      return 'Google Sheets';
    }
    if (lower == 'application/vnd.google-apps.presentation') {
      return 'Google Slides';
    }
    if (lower == 'application/vnd.google-apps.drawing') {
      return 'Google Drawings';
    }
    if (lower == 'application/vnd.google-apps.form') {
      return 'Google Forms';
    }
    if (lower == 'application/vnd.google-apps.shortcut') {
      return 'Pintasan Drive';
    }
    if (lower.startsWith('application/vnd.google-apps.')) {
      return 'Google Workspace';
    }
    if (lower == 'application/pdf') {
      return 'PDF';
    }
    if (lower.contains('wordprocessingml') || lower == 'application/msword') {
      return 'Dokumen Word';
    }
    if (lower.contains('spreadsheetml') || lower == 'application/vnd.ms-excel') {
      return 'Spreadsheet Excel';
    }
    if (lower.contains('presentationml') ||
        lower == 'application/vnd.ms-powerpoint') {
      return 'Presentasi PowerPoint';
    }
    if (lower.startsWith('image/')) {
      return 'Gambar';
    }
    if (lower.startsWith('video/')) {
      return 'Video';
    }
    if (lower.startsWith('audio/')) {
      return 'Audio';
    }
    if (lower.startsWith('text/')) {
      return 'Teks';
    }
    if (lower.contains('zip') ||
        lower.contains('rar') ||
        lower.contains('tar') ||
        lower.contains('7z') ||
        lower.contains('compressed')) {
      return 'Arsip';
    }
    return 'File';
  }

  /// Replaces characters disallowed in Windows filenames while keeping readable text.
  static String sanitizeWindowsFilename(String rawName) {
    final trimmed = rawName.trim();
    if (trimmed.isEmpty) {
      return 'file_unduhan';
    }
    final sanitized = trimmed
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\.+$'), '')
        .trim();
    return sanitized.isEmpty ? 'file_unduhan' : sanitized;
  }
}
