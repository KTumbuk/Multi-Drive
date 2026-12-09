import 'sharing_models.dart';

/// Contract for Multi Drive backend sharing, invitation, and access-control APIs.
abstract interface class SharingApiClient {
  Future<ItemShareStatus> getItemShareStatus({
    required String accessToken,
    required String itemId,
  });

  Future<ItemShareStatus> updateItemSharingStatus({
    required String accessToken,
    required String itemId,
    required bool isPrivate,
  });

  Future<ItemShareSummary> createShare({
    required String accessToken,
    required String itemId,
    String? recipientEmail,
    List<SharePermission> permissions = const <SharePermission>[
      SharePermission.view,
    ],
  });

  Future<String> revokeShare({
    required String accessToken,
    required String shareId,
  });

  Future<ShareMemberInfo> inviteMember({
    required String accessToken,
    required String shareId,
    required String email,
    List<SharePermission> permissions = const <SharePermission>[
      SharePermission.view,
    ],
  });

  Future<ShareMemberInfo> updateMemberPermissions({
    required String accessToken,
    required String shareId,
    required String memberId,
    required List<SharePermission> permissions,
  });

  Future<String> removeMember({
    required String accessToken,
    required String shareId,
    required String memberId,
  });

  Future<List<ReceivedInvitation>> listInvitations({
    required String accessToken,
    InvitationStatus? status,
  });

  Future<ReceivedInvitation> acceptInvitation({
    required String accessToken,
    required String memberId,
  });

  Future<ReceivedInvitation> rejectInvitation({
    required String accessToken,
    required String memberId,
  });

  Future<List<SharedWithMeItem>> listSharedWithMe({
    required String accessToken,
  });
}
