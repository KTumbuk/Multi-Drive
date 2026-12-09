import 'package:flutter/foundation.dart';

import '../../../core/errors/app_exceptions.dart';
import '../domain/activity_api_client.dart';
import '../domain/activity_models.dart';

/// UI state controller for "Riwayat Aktivitas" with filtering & pagination.
class ActivityController extends ChangeNotifier {
  ActivityController({
    required ActivityApiClient apiClient,
    required String? Function() accessTokenProvider,
    this.pageSize = 25,
  })  : _api = apiClient,
        _tokenProvider = accessTokenProvider;

  final ActivityApiClient _api;
  final String? Function() _tokenProvider;
  final int pageSize;

  List<ActivityLogItem> _items = const <ActivityLogItem>[];
  int _total = 0;
  bool _hasMore = false;
  bool _isLoading = false;
  bool _isLoadingMore = false;
  String? _errorMessage;

  String? _selectedCategory; // null | 'drive' | 'file' | 'sharing'
  ActivityDateRangeFilter _dateFilter = ActivityDateRangeFilter.all;
  bool _disposed = false;

  List<ActivityLogItem> get items => _items;
  int get total => _total;
  bool get hasMore => _hasMore;
  bool get isLoading => _isLoading;
  bool get isLoadingMore => _isLoadingMore;
  String? get errorMessage => _errorMessage;
  String? get selectedCategory => _selectedCategory;
  ActivityDateRangeFilter get dateFilter => _dateFilter;

  void resetForLoggedOutUser() {
    _items = const <ActivityLogItem>[];
    _total = 0;
    _hasMore = false;
    _isLoading = false;
    _isLoadingMore = false;
    _errorMessage = null;
    _selectedCategory = null;
    _dateFilter = ActivityDateRangeFilter.all;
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

  DateTime? _computeDateFrom() {
    final window = _dateFilter.window;
    if (window == null) return null;
    return DateTime.now().toUtc().subtract(window);
  }

  Future<void> loadActivities() async {
    _isLoading = true;
    _errorMessage = null;
    _safeNotify();
    try {
      final page = await _api.listActivities(
        accessToken: _requireToken(),
        limit: pageSize,
        offset: 0,
        category: _selectedCategory,
        dateFrom: _computeDateFrom(),
      );
      _items = page.items;
      _total = page.total;
      _hasMore = page.hasMore;
    } on MultiDriveException catch (e) {
      _errorMessage = e.userMessage;
    } catch (_) {
      _errorMessage = 'Gagal memuat riwayat aktivitas.';
    } finally {
      _isLoading = false;
      _safeNotify();
    }
  }

  Future<void> loadMore() async {
    if (_isLoading || _isLoadingMore || !_hasMore) return;
    _isLoadingMore = true;
    _errorMessage = null;
    _safeNotify();
    try {
      final page = await _api.listActivities(
        accessToken: _requireToken(),
        limit: pageSize,
        offset: _items.length,
        category: _selectedCategory,
        dateFrom: _computeDateFrom(),
      );
      _items = <ActivityLogItem>[..._items, ...page.items];
      _total = page.total;
      _hasMore = page.hasMore;
    } on MultiDriveException catch (e) {
      _errorMessage = e.userMessage;
    } catch (_) {
      _errorMessage = 'Gagal memuat halaman aktivitas berikutnya.';
    } finally {
      _isLoadingMore = false;
      _safeNotify();
    }
  }

  Future<void> setCategoryFilter(String? category) async {
    if (_selectedCategory == category) return;
    _selectedCategory = category;
    await loadActivities();
  }

  Future<void> setDateFilter(ActivityDateRangeFilter filter) async {
    if (_dateFilter == filter) return;
    _dateFilter = filter;
    await loadActivities();
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
