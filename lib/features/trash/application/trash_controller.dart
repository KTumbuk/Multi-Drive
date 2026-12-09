import 'package:flutter/foundation.dart';

import '../../../core/errors/app_exceptions.dart';
import '../../connected_drives/application/drive_accounts_controller.dart';
import '../../connected_drives/domain/drive_account.dart';
import '../../file_explorer/domain/drive_file_item.dart';
import '../../file_explorer/domain/drive_file_query.dart';
import '../domain/trash_api_client.dart';

/// UI state controller for the "Sampah" (Trash) management screen.
class TrashController extends ChangeNotifier {
  TrashController({
    required TrashApiClient apiClient,
    required this.accountsController,
    required String? Function() accessTokenProvider,
    this.onItemRestored,
  })  : _api = apiClient,
        _tokenProvider = accessTokenProvider {
    accountsController.addListener(_onAccountsChanged);
  }

  final TrashApiClient _api;
  final DriveAccountsController accountsController;
  final String? Function() _tokenProvider;
  final VoidCallback? onItemRestored;

  List<DriveFileItem> _items = const <DriveFileItem>[];
  List<AccountListingFailure> _accountFailures =
      const <AccountListingFailure>[];
  Map<String, String> _nextPageTokensByDriveId = const <String, String>{};
  String? _selectedDriveId;
  String _searchQuery = '';
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _isMutating = false;
  bool _hasLoadedOnce = false;
  String? _errorMessage;
  UiFeedbackBanner? _feedbackBanner;
  bool _disposed = false;

  List<DriveFileItem> get items => _items;
  List<AccountListingFailure> get accountFailures => _accountFailures;
  String? get selectedDriveId => _selectedDriveId;
  String get searchQuery => _searchQuery;
  bool get isLoading => _isLoading;
  bool get isLoadingMore => _isLoadingMore;
  bool get isMutating => _isMutating;
  bool get hasMore => _nextPageTokensByDriveId.isNotEmpty;
  bool get hasLoadedOnce => _hasLoadedOnce;
  String? get errorMessage => _errorMessage;
  UiFeedbackBanner? get feedbackBanner => _feedbackBanner;
  List<DriveAccount> get accounts => accountsController.accounts;

  DriveAccount? get selectedAccount {
    final targetId = _selectedDriveId;
    if (targetId == null) return null;
    for (final acc in accountsController.accounts) {
      if (acc.driveId == targetId) return acc;
    }
    return null;
  }

  void _onAccountsChanged() {
    if (_selectedDriveId != null && selectedAccount == null) {
      _selectedDriveId = null;
    }
    _safeNotify();
  }

  String _requireToken() {
    final token = _tokenProvider();
    if (token == null || token.isEmpty) {
      throw const AuthSessionExpiredException(
        'Sesi masuk Anda belum tersedia atau telah berakhir.',
        code: 'missing_session',
      );
    }
    return token;
  }

  Future<void> ensureLoaded() async {
    if (_hasLoadedOnce || _isLoading) return;
    await loadTrash();
  }

  Future<void> loadTrash({bool resetPagination = true}) async {
    if (_isLoading) return;
    _isLoading = true;
    _errorMessage = null;
    if (resetPagination) {
      _nextPageTokensByDriveId = const <String, String>{};
    }
    _safeNotify();

    try {
      final result = await _api.listTrashedItems(
        accessToken: _requireToken(),
        driveId: _selectedDriveId,
        searchQuery: _searchQuery.trim().isEmpty ? null : _searchQuery.trim(),
      );
      _items = result.items;
      _accountFailures = result.accountFailures;
      _nextPageTokensByDriveId = result.nextPageTokensByDriveId;
      _hasLoadedOnce = true;
    } on MultiDriveException catch (e) {
      _errorMessage = e.userMessage;
    } catch (_) {
      _errorMessage = 'Terjadi kesalahan saat memuat daftar Sampah.';
    } finally {
      _isLoading = false;
      _safeNotify();
    }
  }

  Future<void> loadMore() async {
    if (_isLoading || _isLoadingMore || _nextPageTokensByDriveId.isEmpty) {
      return;
    }
    _isLoadingMore = true;
    _safeNotify();

    try {
      final result = await _api.listTrashedItems(
        accessToken: _requireToken(),
        driveId: _selectedDriveId,
        searchQuery: _searchQuery.trim().isEmpty ? null : _searchQuery.trim(),
        pageTokensByDriveId: _nextPageTokensByDriveId,
      );
      final existingIds = _items.map((e) => e.compositeId).toSet();
      final appended = <DriveFileItem>[
        ..._items,
        ...result.items.where((e) => !existingIds.contains(e.compositeId)),
      ];
      _items = appended;
      _accountFailures = result.accountFailures;
      _nextPageTokensByDriveId = result.nextPageTokensByDriveId;
    } on MultiDriveException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
    } catch (_) {
      _feedbackBanner = const UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: 'Gagal memuat item Sampah berikutnya.',
      );
    } finally {
      _isLoadingMore = false;
      _safeNotify();
    }
  }

  Future<void> selectAccountFilter(String? driveId) async {
    if (_selectedDriveId == driveId) return;
    _selectedDriveId = driveId;
    await loadTrash(resetPagination: true);
  }

  Future<void> search(String query) async {
    _searchQuery = query.trim();
    await loadTrash(resetPagination: true);
  }

  Future<void> clearSearch() async {
    if (_searchQuery.isEmpty) return;
    _searchQuery = '';
    await loadTrash(resetPagination: true);
  }

  Future<bool> restoreItem(DriveFileItem item) async {
    final itemId = item.itemId;
    if (_isMutating || itemId == null || itemId.isEmpty) return false;
    _isMutating = true;
    _safeNotify();

    try {
      await _api.restoreItem(
        accessToken: _requireToken(),
        itemId: itemId,
      );
      _items = _items
          .where((e) => e.compositeId != item.compositeId)
          .toList(growable: false);
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.success,
        message:
            '${item.isFolder ? 'Folder' : 'File'} "${item.name}" berhasil dipulihkan dari Sampah.',
      );
      onItemRestored?.call();
      return true;
    } on MultiDriveException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
      return false;
    } catch (_) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: 'Gagal memulihkan "${item.name}" dari Sampah.',
      );
      return false;
    } finally {
      _isMutating = false;
      _safeNotify();
    }
  }

  Future<bool> deleteItemPermanently(DriveFileItem item) async {
    final itemId = item.itemId;
    if (_isMutating || itemId == null || itemId.isEmpty) return false;
    _isMutating = true;
    _safeNotify();

    try {
      final msg = await _api.deleteItemPermanently(
        accessToken: _requireToken(),
        itemId: itemId,
      );
      _items = _items
          .where((e) => e.compositeId != item.compositeId)
          .toList(growable: false);
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.success,
        message: msg,
      );
      return true;
    } on MultiDriveException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
      return false;
    } catch (_) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: 'Gagal menghapus permanen "${item.name}".',
      );
      return false;
    } finally {
      _isMutating = false;
      _safeNotify();
    }
  }

  Future<bool> emptyTrash({String? driveId}) async {
    if (_isMutating) return false;
    _isMutating = true;
    _safeNotify();

    final targetDriveId = driveId ?? _selectedDriveId;
    try {
      final msg = await _api.emptyTrash(
        accessToken: _requireToken(),
        driveId: targetDriveId,
      );
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.success,
        message: msg,
      );
      _isMutating = false;
      await loadTrash(resetPagination: true);
      return true;
    } on MultiDriveException catch (e) {
      _feedbackBanner = UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: e.userMessage,
      );
      return false;
    } catch (_) {
      _feedbackBanner = const UiFeedbackBanner(
        kind: FeedbackBannerKind.error,
        message: 'Gagal mengosongkan Sampah.',
      );
      return false;
    } finally {
      _isMutating = false;
      _safeNotify();
    }
  }

  void dismissFeedbackBanner() {
    if (_feedbackBanner != null) {
      _feedbackBanner = null;
      _safeNotify();
    }
  }

  void resetForLoggedOutUser() {
    _items = const <DriveFileItem>[];
    _accountFailures = const <AccountListingFailure>[];
    _nextPageTokensByDriveId = const <String, String>{};
    _selectedDriveId = null;
    _searchQuery = '';
    _isLoading = false;
    _isLoadingMore = false;
    _isMutating = false;
    _hasLoadedOnce = false;
    _errorMessage = null;
    _feedbackBanner = null;
    _safeNotify();
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    accountsController.removeListener(_onAccountsChanged);
    super.dispose();
  }
}
