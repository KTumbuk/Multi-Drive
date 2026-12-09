import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Metadata for a local file chosen by the user for upload.
final class PickedLocalFile {
  const PickedLocalFile({
    required this.path,
    required this.name,
    required this.sizeBytes,
  });

  final String path;
  final String name;
  final int sizeBytes;
}

/// Platform abstraction for native OS open/save file dialogs.
abstract interface class FileDialogService {
  Future<PickedLocalFile?> pickFileToUpload();

  Future<String?> pickSavePath({
    required String suggestedName,
    String? requiredExtension,
    String? typeLabel,
  });
}

/// Production Windows/desktop [FileDialogService] backed by `file_selector`.
class NativeFileDialogService implements FileDialogService {
  const NativeFileDialogService();

  @override
  Future<PickedLocalFile?> pickFileToUpload() async {
    final xFile = await openFile();
    if (xFile == null) {
      return null;
    }
    final file = File(xFile.path);
    final stat = await file.stat();
    return PickedLocalFile(
      path: xFile.path,
      name: xFile.name.isNotEmpty ? xFile.name : p.basename(xFile.path),
      sizeBytes: stat.size,
    );
  }

  @override
  Future<String?> pickSavePath({
    required String suggestedName,
    String? requiredExtension,
    String? typeLabel,
  }) async {
    final cleanExt = requiredExtension?.replaceFirst(RegExp(r'^\.'), '');

    // `getSaveLocation` is desktop-only; on mobile save directly into Downloads / app documents.
    if (Platform.isAndroid || Platform.isIOS) {
      Directory? targetDir;
      if (Platform.isAndroid) {
        final extDirs = await getExternalStorageDirectories(
          type: StorageDirectory.downloads,
        );
        if (extDirs != null && extDirs.isNotEmpty) {
          targetDir = extDirs.first;
        }
      }
      targetDir ??= await getApplicationDocumentsDirectory();
      if (!await targetDir.exists()) {
        await targetDir.create(recursive: true);
      }
      var filename = suggestedName;
      if (cleanExt != null &&
          cleanExt.isNotEmpty &&
          !filename.toLowerCase().endsWith('.${cleanExt.toLowerCase()}')) {
        filename = '$filename.$cleanExt';
      }
      return p.join(targetDir.path, filename);
    }

    final typeGroups = cleanExt != null && cleanExt.isNotEmpty
        ? <XTypeGroup>[
            XTypeGroup(
              label: typeLabel ?? cleanExt.toUpperCase(),
              extensions: <String>[cleanExt],
            ),
          ]
        : const <XTypeGroup>[];

    final location = await getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: typeGroups,
    );
    if (location == null || location.path.trim().isEmpty) {
      return null;
    }

    var savePath = location.path;
    if (cleanExt != null &&
        cleanExt.isNotEmpty &&
        !savePath.toLowerCase().endsWith('.${cleanExt.toLowerCase()}')) {
      savePath = '$savePath.$cleanExt';
    }
    return savePath;
  }
}
