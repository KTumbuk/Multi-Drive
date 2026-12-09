import 'package:flutter/foundation.dart';

import '../../../core/errors/app_exceptions.dart';
import '../../../platform/credential_storage/credential_store.dart';
import '../domain/guest_link_api_client.dart';
import '../domain/guest_link_models.dart';

/// State controller for Owner Guest download links ("Tautan Guest").
class GuestLinksController extends ChangeNotifier {
  GuestLinksController({
    required GuestLinkApiClient apiClient,
    required String? Function() accessTokenProvider,
    Future<void> Function()? onSessionExpired,
    this.credentialStore,
  })  : _client = apiClient,
        _tokenProvider = accessTokenProvider,
        _sessionExpired = onSessionExpired;

  final GuestLinkApiClient _client;
  final String? Function() _tokenProvider;
  final Future<void> Function()? _sessionExpired;
  final CredentialStore? credentialStore;

  List<GuestLinkSummary> _links = const <GuestLinkSummary>[];
  final Map<String, String> _publicUrlsByLinkId = <String, String>{};
  bool _isLoading = false;
  bool _isSubmitting = false;
  String? _errorMessage;

  List<GuestLinkSummary> get links => _links;
  bool get isLoading => _isLoading;
  bool get isSubmitting => _isSubmitting;
  String? get errorMessage => _errorMessage;

  static String _storageKey(String linkId) => 'MultiDrive:guest_link:$linkId';

  String? publicUrlFor(GuestLinkSummary link) {
    if (link is CreatedGuestLink && link.publicUrl.isNotEmpty) {
      return link.publicUrl;
    }
    return _publicUrlsByLinkId[link.linkId];
  }

  int get activeCount =>
      _links.where((l) => l.status == GuestLinkStatus.active).length;
  int get exhaustedCount =>
      _links.where((l) => l.status == GuestLinkStatus.exhausted).length;
  int get revokedCount =>
      _links.where((l) => l.status == GuestLinkStatus.revoked).length;

  void resetForLoggedOutUser() {
    _links = const <GuestLinkSummary>[];
    _publicUrlsByLinkId.clear();
    _isLoading = false;
    _isSubmitting = false;
    _errorMessage = null;
    notifyListeners();
  }

  Future<void> loadLinks() async {
    final token = _tokenProvider();
    if (token == null || token.isEmpty) {
      return;
    }
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      _links = await _client.listGuestLinks(accessToken: token);
      for (final link in _links) {
        if (link is CreatedGuestLink && link.publicUrl.isNotEmpty) {
          _publicUrlsByLinkId[link.linkId] = link.publicUrl;
        } else if (link.isActive &&
            !_publicUrlsByLinkId.containsKey(link.linkId) &&
            credentialStore != null) {
          try {
            final storedUrl = await credentialStore!.read(
              _storageKey(link.linkId),
            );
            if (storedUrl != null && storedUrl.isNotEmpty) {
              _publicUrlsByLinkId[link.linkId] = storedUrl;
            }
          } catch (_) {}
        }
      }
    } on AuthSessionExpiredException {
      await _sessionExpired?.call();
    } catch (e) {
      _errorMessage = _readableError(e);
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<CreatedGuestLink> createGuestLink({
    required String itemId,
    required int maxClaims,
  }) async {
    final token = _requireToken();
    _isSubmitting = true;
    notifyListeners();

    try {
      final created = await _client.createGuestLink(
        accessToken: token,
        itemId: itemId,
        maxClaims: maxClaims,
      );
      _publicUrlsByLinkId[created.linkId] = created.publicUrl;
      if (credentialStore != null) {
        try {
          await credentialStore!.write(
            key: _storageKey(created.linkId),
            secret: created.publicUrl,
            label: created.namaItem,
          );
        } catch (_) {}
      }
      _links = <GuestLinkSummary>[created, ..._links];
      return created;
    } on AuthSessionExpiredException {
      await _sessionExpired?.call();
      rethrow;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  Future<GuestClaimLogPage> loadLinkLogs(String linkId) async {
    final token = _requireToken();
    try {
      return await _client.listLinkLogs(
        accessToken: token,
        linkId: linkId,
        limit: 50,
        offset: 0,
      );
    } on AuthSessionExpiredException {
      await _sessionExpired?.call();
      rethrow;
    }
  }

  Future<void> revokeLink(String linkId) async {
    final token = _requireToken();
    _isSubmitting = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final updated = await _client.revokeGuestLink(
        accessToken: token,
        linkId: linkId,
      );
      _publicUrlsByLinkId.remove(linkId);
      if (credentialStore != null) {
        try {
          await credentialStore!.delete(_storageKey(linkId));
        } catch (_) {}
      }
      _links = _links
          .map((item) => item.linkId == linkId ? updated : item)
          .toList(growable: false);
    } on AuthSessionExpiredException {
      await _sessionExpired?.call();
      rethrow;
    } catch (e) {
      _errorMessage = _readableError(e);
      rethrow;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  String _requireToken() {
    final token = _tokenProvider();
    if (token == null || token.isEmpty) {
      throw const AuthSessionExpiredException(
        'Sesi login Anda telah berakhir. Silakan masuk kembali.',
      );
    }
    return token;
  }

  String _readableError(Object error) {
    if (error is MultiDriveException) {
      return error.userMessage;
    }
    return error.toString();
  }
}
