import 'guest_link_models.dart';

/// Contract for Owner Guest download link management against the Multi Drive backend.
abstract class GuestLinkApiClient {
  Future<CreatedGuestLink> createGuestLink({
    required String accessToken,
    required String itemId,
    required int maxClaims,
  });

  Future<List<GuestLinkSummary>> listGuestLinks({
    required String accessToken,
    String? itemId,
  });

  Future<GuestClaimLogPage> listLinkLogs({
    required String accessToken,
    required String linkId,
    int limit = 25,
    int offset = 0,
  });

  Future<GuestLinkSummary> revokeGuestLink({
    required String accessToken,
    required String linkId,
  });
}
