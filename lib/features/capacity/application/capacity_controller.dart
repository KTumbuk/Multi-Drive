import 'package:flutter/foundation.dart';

import '../../../core/errors/app_exceptions.dart';
import '../domain/capacity_api_client.dart';
import '../domain/capacity_models.dart';

/// UI state controller for the per-drive Storage Capacity Dashboard.
class CapacityController extends ChangeNotifier {
  CapacityController({
    required CapacityApiClient apiClient,
    required String? Function() accessTokenProvider,
  })  : _api = apiClient,
        _tokenProvider = accessTokenProvider;

  final CapacityApiClient _api;
  final String? Function() _tokenProvider;

  CapacityDashboardData? _dashboard;
  bool _isLoading = false;
  bool _isRefreshingAll = false;
  String? _refreshingDriveId;
  String? _errorMessage;
  bool _disposed = false;

  CapacityDashboardData? get dashboard => _dashboard;
  List<DriveCapacityItem> get drives =>
      _dashboard?.drives ?? const <DriveCapacityItem>[];
  CapacityInformationalSummary? get summary => _dashboard?.summary;
  bool get isLoading => _isLoading;
  bool get isRefreshingAll => _isRefreshingAll;
  String? get refreshingDriveId => _refreshingDriveId;
  String? get errorMessage => _errorMessage;

  void resetForLoggedOutUser() {
    _dashboard = null;
    _isLoading = false;
    _isRefreshingAll = false;
    _refreshingDriveId = null;
    _errorMessage = null;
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

  /// Loads cached per-drive capacity (avoids spamming provider APIs on navigation).
  Future<void> loadDashboard({bool refresh = false}) async {
    if (refresh) {
      _isRefreshingAll = true;
    } else {
      _isLoading = true;
    }
    _errorMessage = null;
    _safeNotify();
    try {
      _dashboard = await _api.getCapacityDashboard(
        accessToken: _requireToken(),
        refresh: refresh,
      );
    } on MultiDriveException catch (e) {
      _errorMessage = e.userMessage;
    } catch (_) {
      _errorMessage = 'Gagal memuat ringkasan kapasitas penyimpanan.';
    } finally {
      _isLoading = false;
      _isRefreshingAll = false;
      _safeNotify();
    }
  }

  /// Explicitly refreshes one drive's storage quota from its provider.
  Future<void> refreshSingleDrive(String driveId) async {
    if (_refreshingDriveId != null || _isRefreshingAll) return;
    _refreshingDriveId = driveId;
    _errorMessage = null;
    _safeNotify();
    try {
      await _api.refreshDriveCapacity(
        accessToken: _requireToken(),
        driveId: driveId,
      );
      _dashboard = await _api.getCapacityDashboard(
        accessToken: _requireToken(),
        refresh: false,
      );
    } on MultiDriveException catch (e) {
      _errorMessage = e.userMessage;
    } catch (_) {
      _errorMessage = 'Gagal menyegarkan kuota akun drive.';
    } finally {
      _refreshingDriveId = null;
      _safeNotify();
    }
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
