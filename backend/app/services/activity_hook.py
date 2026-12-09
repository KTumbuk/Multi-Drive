"""Activity history hook preparation for Milestone 6.

Milestone 5 prepares structured sharing event hooks without implementing the
full activity-history dashboard or inserting fake activity records.
"""

from __future__ import annotations

from enum import Enum
from typing import Protocol
from uuid import UUID

import psycopg


class SharingEventType(str, Enum):
    SHARE_CREATED = "share_created"
    COLLABORATOR_INVITED = "collaborator_invited"
    INVITATION_ACCEPTED = "invitation_accepted"
    INVITATION_REJECTED = "invitation_rejected"
    PERMISSION_UPDATED = "permission_updated"
    COLLABORATOR_REMOVED = "collaborator_removed"
    SHARE_REVOKED = "share_revoked"
    SHARING_STATUS_CHANGED = "sharing_status_changed"


class SharingActivityHook(Protocol):
    """Protocol that Milestone 6's ActivityService will implement to persist `activity_logs`."""

    def record_event(
        self,
        conn: psycopg.Connection,
        *,
        actor_user_id: UUID,
        item_id: UUID | None,
        event_type: SharingEventType,
        detail: str | None = None,
    ) -> None:
        """Records a sharing/collaboration event within the caller's transaction."""


class NoOpSharingActivityHook:
    """Default Milestone 5 hook: no-op so no fake activity records are created."""

    def record_event(
        self,
        conn: psycopg.Connection,
        *,
        actor_user_id: UUID,
        item_id: UUID | None,
        event_type: SharingEventType,
        detail: str | None = None,
    ) -> None:
        return None
