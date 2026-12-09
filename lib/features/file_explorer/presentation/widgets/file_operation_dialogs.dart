import 'package:material_ui/material_ui.dart';

import '../../../../core/errors/app_exceptions.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/file_formatters.dart';
import '../../../../core/widgets/prototype_widgets.dart';
import '../../../connected_drives/domain/drive_account.dart';
import '../../application/drive_file_service.dart';
import '../../application/file_explorer_controller.dart';
import '../../domain/drive_file_item.dart';

/// Explicit account picker shown when uploading or creating a folder from "Semua Akun" root.
class ChooseAccountDialog extends StatelessWidget {
  const ChooseAccountDialog({
    required this.title,
    required this.subtitle,
    required this.accounts,
    this.disableFullDrives = false,
    super.key,
  });

  final String title;
  final String subtitle;
  final List<DriveAccount> accounts;
  final bool disableFullDrives;

  static Future<DriveAccount?> show(
    BuildContext context, {
    required String title,
    required String subtitle,
    required List<DriveAccount> accounts,
    bool disableFullDrives = false,
  }) {
    return showDialog<DriveAccount>(
      context: context,
      builder: (context) => ChooseAccountDialog(
        title: title,
        subtitle: subtitle,
        accounts: accounts,
        disableFullDrives: disableFullDrives,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              subtitle,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            ...accounts.map((account) {
              final isDisabled = disableFullDrives && account.isStorageFull;
              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                decoration: BoxDecoration(
                  color:
                      isDisabled ? AppColors.mutedSurface : AppColors.surface,
                  borderRadius: BorderRadius.circular(AppRadii.card),
                  border: Border.all(
                    color: isDisabled ? AppColors.divider : AppColors.border,
                  ),
                ),
                child: Opacity(
                  opacity: isDisabled ? 0.55 : 1.0,
                  child: ListTile(
                    enabled: !isDisabled,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadii.card),
                    ),
                    leading: PrototypeProviderIconTile(
                      provider: account.provider,
                      size: 36,
                    ),
                    title: Text(
                      account.accountEmail,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: isDisabled
                            ? AppColors.textMuted
                            : AppColors.textPrimary,
                      ),
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          account.displayName != null &&
                                  account.displayName!.trim().isNotEmpty
                              ? '${account.provider.displayName} · ${account.displayName!}'
                              : account.provider.displayName,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppColors.textMuted,
                          ),
                        ),
                        if (account.kapasitasTotal != null &&
                            account.kapasitasTotal! > 0 &&
                            account.kapasitasTerpakai != null) ...[
                          const SizedBox(height: 6),
                          PrototypeQuotaBar(
                            fraction: (account.kapasitasTerpakai! /
                                    account.kapasitasTotal!)
                                .clamp(0.0, 1.0),
                            height: 4,
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '${FileFormatters.formatSize(account.kapasitasTerpakai)} / ${FileFormatters.formatSize(account.kapasitasTotal)}',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                    trailing: isDisabled
                        ? Text(
                            'Penuh',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textMuted,
                            ),
                          )
                        : null,
                    onTap: isDisabled
                        ? null
                        : () => Navigator.of(context).pop(account),
                  ),
                ),
              );
            }),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Batal'),
        ),
      ],
    );
  }
}

/// Dialog for creating a new folder with name validation.
class CreateFolderDialog extends StatefulWidget {
  const CreateFolderDialog({
    required this.destinationAccountEmail,
    required this.destinationLocationLabel,
    super.key,
  });

  final String destinationAccountEmail;
  final String destinationLocationLabel;

  static Future<String?> show(
    BuildContext context, {
    required String destinationAccountEmail,
    required String destinationLocationLabel,
  }) {
    return showDialog<String>(
      context: context,
      builder: (context) => CreateFolderDialog(
        destinationAccountEmail: destinationAccountEmail,
        destinationLocationLabel: destinationLocationLabel,
      ),
    );
  }

  @override
  State<CreateFolderDialog> createState() => _CreateFolderDialogState();
}

class _CreateFolderDialogState extends State<CreateFolderDialog> {
  final TextEditingController _nameController = TextEditingController();
  String? _validationError;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      final valid = DriveFileService.validateItemName(
        _nameController.text,
        itemLabel: 'folder',
      );
      Navigator.of(context).pop(valid);
    } on InvalidOperationException catch (e) {
      setState(() {
        _validationError = e.userMessage;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Folder Baru'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Akun: ${widget.destinationAccountEmail}\n'
              'Lokasi: ${widget.destinationLocationLabel}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _nameController,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Nama folder',
                errorText: _validationError,
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) {
                if (_validationError != null) {
                  setState(() => _validationError = null);
                }
              },
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Batal'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Buat Folder'),
        ),
      ],
    );
  }
}

/// Dialog for renaming a Google Drive file or folder.
class RenameItemDialog extends StatefulWidget {
  const RenameItemDialog({
    required this.item,
    super.key,
  });

  final DriveFileItem item;

  static Future<String?> show(BuildContext context, DriveFileItem item) {
    return showDialog<String>(
      context: context,
      builder: (context) => RenameItemDialog(item: item),
    );
  }

  @override
  State<RenameItemDialog> createState() => _RenameItemDialogState();
}

class _RenameItemDialogState extends State<RenameItemDialog> {
  late final TextEditingController _nameController;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.item.name);
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      final valid = DriveFileService.validateItemName(
        _nameController.text,
        itemLabel: widget.item.isFolder ? 'folder' : 'file',
      );
      if (valid == widget.item.name) {
        setState(() {
          _validationError = 'Nama baru harus berbeda dari nama saat ini.';
        });
        return;
      }
      Navigator.of(context).pop(valid);
    } on InvalidOperationException catch (e) {
      setState(() {
        _validationError = e.userMessage;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.item.isFolder ? 'Ubah Nama Folder' : 'Ubah Nama File'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Akun: ${widget.item.accountEmail}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _nameController,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Nama baru',
                errorText: _validationError,
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) {
                if (_validationError != null) {
                  setState(() => _validationError = null);
                }
              },
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Batal'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Simpan Nama'),
        ),
      ],
    );
  }
}

/// Dialog letting the user choose the export format for native Google Workspace files.
class ExportFormatDialog extends StatelessWidget {
  const ExportFormatDialog({
    required this.item,
    super.key,
  });

  final DriveFileItem item;

  static Future<GoogleWorkspaceExportFormat?> show(
    BuildContext context,
    DriveFileItem item,
  ) {
    return showDialog<GoogleWorkspaceExportFormat>(
      context: context,
      builder: (context) => ExportFormatDialog(item: item),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Pilih Format Ekspor'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '"${item.name}" adalah dokumen ${item.typeLabel}. '
              'Pilih format file untuk diekspor dan diunduh:',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            for (final format in item.exportFormats)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                leading: const Icon(Icons.file_download_outlined),
                title: Text(format.label),
                onTap: () => Navigator.of(context).pop(format),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Batal'),
        ),
      ],
    );
  }
}

/// Destination selected from [MoveItemDialog].
final class MoveDestinationSelection {
  const MoveDestinationSelection({
    required this.folderId,
    required this.folderLabel,
  });

  final String folderId;
  final String folderLabel;
}

/// Same-account destination folder browser for moving a file or folder.
class MoveItemDialog extends StatefulWidget {
  const MoveItemDialog({
    required this.item,
    required this.controller,
    super.key,
  });

  final DriveFileItem item;
  final FileExplorerController controller;

  static Future<MoveDestinationSelection?> show(
    BuildContext context, {
    required DriveFileItem item,
    required FileExplorerController controller,
  }) {
    return showDialog<MoveDestinationSelection>(
      context: context,
      builder: (context) => MoveItemDialog(
        item: item,
        controller: controller,
      ),
    );
  }

  @override
  State<MoveItemDialog> createState() => _MoveItemDialogState();
}

final class _MovePathNode {
  const _MovePathNode({required this.id, required this.label});

  final String id;
  final String label;
}

class _MoveItemDialogState extends State<MoveItemDialog> {
  final List<_MovePathNode> _path = <_MovePathNode>[
    const _MovePathNode(id: 'root', label: 'Drive Saya (Root)'),
  ];
  List<DriveFileItem> _folders = const <DriveFileItem>[];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadCurrentLevel();
  }

  _MovePathNode get _currentNode => _path.last;

  bool get _isAlreadyInCurrentFolder {
    if (widget.item.parents.isEmpty) {
      return false;
    }
    return widget.item.parents.length == 1 &&
        widget.item.parents.first == _currentNode.id;
  }

  Future<void> _loadCurrentLevel() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final folders = await widget.controller.listFoldersInAccount(
        driveId: widget.item.driveId,
        parentFolderId: _currentNode.id == 'root' ? null : _currentNode.id,
      );
      if (!mounted) return;
      setState(() {
        _folders = folders;
        _isLoading = false;
      });
    } on MultiDriveException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.userMessage;
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Gagal memuat daftar folder tujuan.';
        _isLoading = false;
      });
    }
  }

  void _enterFolder(DriveFileItem folder) {
    // Disallow descending into the folder being moved (prevents self/descendant cycles).
    if (widget.item.isFolder && folder.fileId == widget.item.fileId) {
      return;
    }
    _path.add(_MovePathNode(id: folder.fileId, label: folder.name));
    _loadCurrentLevel();
  }

  void _goUp() {
    if (_path.length <= 1) return;
    _path.removeLast();
    _loadCurrentLevel();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return AlertDialog(
      title: const Text('Pindahkan Item'),
      content: SizedBox(
        width: 480,
        height: 360,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Memindahkan "${widget.item.name}"',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Akun: ${widget.item.accountEmail} (hanya folder dalam akun yang sama)',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                if (_path.length > 1) ...[
                  IconButton(
                    tooltip: 'Kembali ke folder induk',
                    onPressed: _isLoading ? null : _goUp,
                    icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                  ),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Text(
                    _path.map((n) => n.label).join(' / '),
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: colorScheme.primary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: colorScheme.outlineVariant),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: _buildFolderList(context),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Batal'),
        ),
        FilledButton(
          onPressed: _isLoading || _isAlreadyInCurrentFolder
              ? null
              : () => Navigator.of(context).pop(
                    MoveDestinationSelection(
                      folderId: _currentNode.id,
                      folderLabel: _currentNode.label,
                    ),
                  ),
          child: const Text('Pindahkan ke Sini'),
        ),
      ],
    );
  }

  Widget _buildFolderList(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: _loadCurrentLevel,
                child: const Text('Coba Lagi'),
              ),
            ],
          ),
        ),
      );
    }
    if (_folders.isEmpty) {
      return const Center(
        child: Text('Tidak ada subfolder di lokasi ini.'),
      );
    }

    return ListView.separated(
      itemCount: _folders.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final folder = _folders[index];
        final isSelf =
            widget.item.isFolder && folder.fileId == widget.item.fileId;
        return ListTile(
          enabled: !isSelf,
          leading: Icon(
            Icons.folder_rounded,
            color: isSelf
                ? Theme.of(context).disabledColor
                : const Color(0xFFB45309),
          ),
          title: Text(folder.name),
          subtitle: isSelf
              ? const Text('Tidak dapat dipindahkan ke folder ini sendiri')
              : null,
          trailing: isSelf ? null : const Icon(Icons.chevron_right_rounded),
          onTap: isSelf ? null : () => _enterFolder(folder),
        );
      },
    );
  }
}

/// Confirmation dialog before moving a file or folder to Google Drive Trash.
class TrashItemDialog extends StatelessWidget {
  const TrashItemDialog({
    required this.item,
    super.key,
  });

  final DriveFileItem item;

  static Future<bool> show(BuildContext context, DriveFileItem item) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => TrashItemDialog(item: item),
    );
    return result ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final kindLabel = item.isFolder ? 'folder' : 'file';

    return AlertDialog(
      icon: Icon(
        Icons.delete_outline_rounded,
        color: colorScheme.error,
        size: 30,
      ),
      title: Text('Pindahkan ${item.isFolder ? 'Folder' : 'File'} ke Sampah?'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    style: textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Akun: ${item.accountEmail}',
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Item $kindLabel ini akan dipindahkan ke Sampah (Trash) di Google Drive '
              'dan tidak dihapus permanen. Anda masih dapat memulihkannya dari '
              'halaman Sampah Google Drive.',
              style: textTheme.bodyMedium,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Batal'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: colorScheme.error,
            foregroundColor: colorScheme.onError,
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Pindahkan ke Sampah'),
        ),
      ],
    );
  }
}
