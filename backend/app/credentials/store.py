"""Protected server-side provider credential storage abstraction (AES-256-GCM).

Design guarantees:
- Plaintext OAuth access tokens and refresh tokens are NEVER stored in PostgreSQL.
- Encryption master key lives outside PostgreSQL and outside Git (e.g.
  `/etc/multidrive/credential_master.key` with mode 0600).
- Each connected `drive_accounts` row owns an independent encrypted credential
  file keyed by an opaque non-secret `credential_ref`.
- AEAD associated data binds every ciphertext to its exact `credential_ref`,
  preventing cross-account ciphertext swapping.
- Atomic file replacement (`os.replace`) ensures reauthorization updates never
  corrupt previously valid credentials if interrupted.
- Designed behind `ProviderCredentialStore` so a future encrypted `rclone`
  credential adapter can plug in without changing API contracts or ERD tables.
"""

from __future__ import annotations

import base64
import json
import os
import re
import secrets
import threading
from abc import ABC, abstractmethod
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from uuid import UUID

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

_CREDENTIAL_REF_RE = re.compile(r"^[A-Za-z0-9._:-]{8,128}$")
_TOKEN_VERSION_PREFIX = "v1:"
_NONCE_BYTES = 12
_KEY_BYTES = 32


class CredentialStoreError(RuntimeError):
    """Raised when reading, encrypting, decrypting, or persisting secrets fails."""


@dataclass(frozen=True)
class ProviderOAuthCredentials:
    """Provider OAuth token bundle stored strictly on the backend."""

    provider: str
    remote_account_id: str
    access_token: str
    refresh_token: str | None
    expires_at: datetime
    token_type: str = "Bearer"
    scopes: tuple[str, ...] = ()
    updated_at: datetime | None = None
    provider_metadata: dict[str, str] = field(default_factory=dict)

    @property
    def has_refresh_token(self) -> bool:
        return bool(self.refresh_token and self.refresh_token.strip())

    def is_expired(self, *, now: datetime | None = None, skew_seconds: int = 90) -> bool:
        current = now or datetime.now(timezone.utc)
        return self.expires_at.timestamp() <= (current.timestamp() + skew_seconds)

    def to_payload(self) -> dict:
        return {
            "provider": self.provider,
            "remote_account_id": self.remote_account_id,
            "access_token": self.access_token,
            "refresh_token": self.refresh_token,
            "expires_at": self.expires_at.astimezone(timezone.utc).isoformat(),
            "token_type": self.token_type,
            "scopes": list(self.scopes),
            "updated_at": (
                (self.updated_at or datetime.now(timezone.utc))
                .astimezone(timezone.utc)
                .isoformat()
            ),
            "provider_metadata": dict(self.provider_metadata),
        }

    @classmethod
    def from_payload(cls, data: dict) -> "ProviderOAuthCredentials":
        if not isinstance(data, dict):
            raise CredentialStoreError("Encrypted credential payload is malformed.")
        access_token = str(data.get("access_token") or "").strip()
        provider = str(data.get("provider") or "").strip()
        remote_account_id = str(data.get("remote_account_id") or "").strip()
        expires_raw = str(data.get("expires_at") or "").strip()
        if not access_token or not provider or not remote_account_id or not expires_raw:
            raise CredentialStoreError("Stored credential payload is missing required fields.")
        expires_at = datetime.fromisoformat(expires_raw)
        if expires_at.tzinfo is None:
            expires_at = expires_at.replace(tzinfo=timezone.utc)
        updated_raw = data.get("updated_at")
        updated_at: datetime | None = None
        if isinstance(updated_raw, str) and updated_raw.strip():
            updated_at = datetime.fromisoformat(updated_raw.strip())
            if updated_at.tzinfo is None:
                updated_at = updated_at.replace(tzinfo=timezone.utc)
        refresh_raw = data.get("refresh_token")
        refresh_token = (
            refresh_raw.strip()
            if isinstance(refresh_raw, str) and refresh_raw.strip()
            else None
        )
        scopes_raw = data.get("scopes") or []
        scopes = tuple(str(s).strip() for s in scopes_raw if str(s).strip())
        token_type = str(data.get("token_type") or "Bearer").strip() or "Bearer"
        meta_raw = data.get("provider_metadata") or {}
        provider_metadata = (
            {
                str(k).strip(): str(v).strip()
                for k, v in meta_raw.items()
                if str(k).strip() and v is not None
            }
            if isinstance(meta_raw, dict)
            else {}
        )
        return cls(
            provider=provider,
            remote_account_id=remote_account_id,
            access_token=access_token,
            refresh_token=refresh_token,
            expires_at=expires_at.astimezone(timezone.utc),
            token_type=token_type,
            scopes=scopes,
            updated_at=updated_at,
            provider_metadata=provider_metadata,
        )

    def __repr__(self) -> str:
        # Never expose access_token or refresh_token in logs or tracebacks.
        return (
            f"ProviderOAuthCredentials(provider={self.provider!r}, "
            f"remote_account_id={self.remote_account_id!r}, "
            f"has_refresh_token={self.has_refresh_token}, "
            f"expires_at={self.expires_at.isoformat()!r})"
        )


def build_credential_ref(provider: str, drive_id: UUID) -> str:
    """Builds a deterministic, non-secret, filesystem-safe credential reference."""
    normalized = re.sub(r"[^a-z0-9_]", "_", provider.strip().lower())
    return f"cred_{normalized}_{drive_id.hex}"


def validate_credential_ref(credential_ref: str) -> str:
    cleaned = credential_ref.strip()
    if not _CREDENTIAL_REF_RE.match(cleaned) or ".." in cleaned:
        raise CredentialStoreError("Invalid credential reference format.")
    return cleaned


def load_master_key_from_file(key_file: str | Path) -> bytes:
    """Loads a 32-byte AES-256 master key from a protected file outside PostgreSQL & Git."""
    path = Path(key_file)
    if not path.is_file():
        raise CredentialStoreError(
            f"Credential master key file not found at {path}. "
            "Create a 32-byte key with mode 0600 before starting the backend."
        )
    try:
        raw = path.read_bytes()
    except OSError as exc:
        raise CredentialStoreError(
            f"Failed to read credential master key file ({type(exc).__name__})."
        ) from None

    if len(raw) == _KEY_BYTES:
        return raw

    text = raw.decode("utf-8", errors="ignore").strip()
    # Accept standard/urlsafe base64 or hex encoding of 32 bytes.
    for decoder in (
        lambda s: base64.urlsafe_b64decode(s + "=" * (-len(s) % 4)),
        lambda s: bytes.fromhex(s),
    ):
        try:
            decoded = decoder(text)
            if len(decoded) == _KEY_BYTES:
                return decoded
        except Exception:
            continue

    raise CredentialStoreError(
        "Credential master key file must contain 32 raw bytes, base64url-encoded "
        "32 bytes, or 64 hex characters."
    )


class SecretBox:
    """Authenticated AES-256-GCM encryption helper for server-side secrets."""

    def __init__(self, master_key: bytes) -> None:
        if len(master_key) != _KEY_BYTES:
            raise CredentialStoreError("AES-256-GCM master key must be exactly 32 bytes.")
        self._aead = AESGCM(master_key)

    def encrypt_bytes(self, plaintext: bytes, *, aad: bytes) -> str:
        nonce = os.urandom(_NONCE_BYTES)
        ciphertext = self._aead.encrypt(nonce, plaintext, aad)
        encoded = base64.urlsafe_b64encode(nonce + ciphertext).decode("ascii")
        return f"{_TOKEN_VERSION_PREFIX}{encoded}"

    def decrypt_bytes(self, sealed: str, *, aad: bytes) -> bytes:
        if not sealed.startswith(_TOKEN_VERSION_PREFIX):
            raise CredentialStoreError("Unsupported encrypted secret format.")
        body = sealed[len(_TOKEN_VERSION_PREFIX) :]
        try:
            raw = base64.urlsafe_b64decode(body.encode("ascii"))
        except Exception:
            raise CredentialStoreError("Encrypted secret encoding is invalid.") from None
        if len(raw) <= _NONCE_BYTES:
            raise CredentialStoreError("Encrypted secret payload is truncated.")
        nonce = raw[:_NONCE_BYTES]
        ciphertext = raw[_NONCE_BYTES:]
        try:
            return self._aead.decrypt(nonce, ciphertext, aad)
        except InvalidTag:
            raise CredentialStoreError(
                "Encrypted secret failed integrity verification."
            ) from None

    def encrypt_text(self, plaintext: str, *, aad: str) -> str:
        return self.encrypt_bytes(plaintext.encode("utf-8"), aad=aad.encode("utf-8"))

    def decrypt_text(self, sealed: str, *, aad: str) -> str:
        return self.decrypt_bytes(sealed, aad=aad.encode("utf-8")).decode("utf-8")


class ProviderCredentialStore(ABC):
    """Abstract storage interface for per-drive encrypted provider credentials."""

    @abstractmethod
    def save(self, credential_ref: str, credentials: ProviderOAuthCredentials) -> None:
        """Persists or atomically replaces credentials for [credential_ref]."""

    @abstractmethod
    def load(self, credential_ref: str) -> ProviderOAuthCredentials | None:
        """Loads credentials for [credential_ref], or returns None if absent."""

    @abstractmethod
    def delete(self, credential_ref: str) -> None:
        """Deletes credentials for [credential_ref] if present."""

    @abstractmethod
    def exists(self, credential_ref: str) -> bool:
        """Returns True if credentials exist for [credential_ref]."""


class EncryptedFileCredentialStore(ProviderCredentialStore):
    """Stores one AES-256-GCM encrypted file per `credential_ref` in a 0700 directory."""

    def __init__(self, *, store_dir: str | Path, secret_box: SecretBox) -> None:
        self._store_dir = Path(store_dir)
        self._secret_box = secret_box
        self._lock = threading.Lock()
        self._ensure_directory()

    def _ensure_directory(self) -> None:
        try:
            self._store_dir.mkdir(parents=True, exist_ok=True)
            if os.name == "posix":
                os.chmod(self._store_dir, 0o700)
        except OSError as exc:
            raise CredentialStoreError(
                f"Unable to prepare credential store directory ({type(exc).__name__})."
            ) from None

    def _file_path(self, credential_ref: str) -> Path:
        safe_ref = validate_credential_ref(credential_ref)
        resolved = (self._store_dir / f"{safe_ref}.enc").resolve()
        if resolved.parent != self._store_dir.resolve():
            raise CredentialStoreError("Resolved credential path escaped store directory.")
        return resolved

    @staticmethod
    def _aad(credential_ref: str) -> bytes:
        return f"multidrive:provider_cred:v1:{credential_ref}".encode("utf-8")

    def save(self, credential_ref: str, credentials: ProviderOAuthCredentials) -> None:
        safe_ref = validate_credential_ref(credential_ref)
        target_path = self._file_path(safe_ref)
        plaintext = json.dumps(credentials.to_payload(), separators=(",", ":")).encode("utf-8")
        sealed = self._secret_box.encrypt_bytes(plaintext, aad=self._aad(safe_ref)).encode("ascii")

        with self._lock:
            self._ensure_directory()
            tmp_name = f".{safe_ref}.{secrets.token_hex(8)}.tmp"
            tmp_path = self._store_dir / tmp_name
            fd = -1
            try:
                flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
                fd = os.open(tmp_path, flags, 0o600)
                os.write(fd, sealed)
                os.fsync(fd)
                os.close(fd)
                fd = -1
                if os.name == "posix":
                    os.chmod(tmp_path, 0o600)
                os.replace(tmp_path, target_path)
            except OSError as exc:
                if fd >= 0:
                    try:
                        os.close(fd)
                    except OSError:
                        pass
                try:
                    tmp_path.unlink(missing_ok=True)
                except OSError:
                    pass
                raise CredentialStoreError(
                    f"Failed to persist encrypted credential ({type(exc).__name__})."
                ) from None

    def load(self, credential_ref: str) -> ProviderOAuthCredentials | None:
        safe_ref = validate_credential_ref(credential_ref)
        target_path = self._file_path(safe_ref)
        with self._lock:
            if not target_path.is_file():
                return None
            try:
                sealed = target_path.read_text(encoding="ascii").strip()
            except OSError as exc:
                raise CredentialStoreError(
                    f"Failed to read encrypted credential ({type(exc).__name__})."
                ) from None

        plaintext = self._secret_box.decrypt_bytes(sealed, aad=self._aad(safe_ref))
        try:
            data = json.loads(plaintext.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            raise CredentialStoreError("Decrypted credential JSON is corrupted.") from None
        return ProviderOAuthCredentials.from_payload(data)

    def delete(self, credential_ref: str) -> None:
        safe_ref = validate_credential_ref(credential_ref)
        target_path = self._file_path(safe_ref)
        with self._lock:
            try:
                target_path.unlink(missing_ok=True)
            except OSError as exc:
                raise CredentialStoreError(
                    f"Failed to delete encrypted credential ({type(exc).__name__})."
                ) from None

    def exists(self, credential_ref: str) -> bool:
        safe_ref = validate_credential_ref(credential_ref)
        return self._file_path(safe_ref).is_file()


class InMemoryCredentialStore(ProviderCredentialStore):
    """Test-only in-memory encrypted credential store (never used in production)."""

    def __init__(self, secret_box: SecretBox | None = None) -> None:
        self._secret_box = secret_box or SecretBox(os.urandom(_KEY_BYTES))
        self._items: dict[str, str] = {}
        self._lock = threading.Lock()

    def save(self, credential_ref: str, credentials: ProviderOAuthCredentials) -> None:
        safe_ref = validate_credential_ref(credential_ref)
        plaintext = json.dumps(credentials.to_payload(), separators=(",", ":")).encode("utf-8")
        sealed = self._secret_box.encrypt_bytes(
            plaintext, aad=f"multidrive:provider_cred:v1:{safe_ref}".encode("utf-8")
        )
        with self._lock:
            self._items[safe_ref] = sealed

    def load(self, credential_ref: str) -> ProviderOAuthCredentials | None:
        safe_ref = validate_credential_ref(credential_ref)
        with self._lock:
            sealed = self._items.get(safe_ref)
        if sealed is None:
            return None
        plaintext = self._secret_box.decrypt_bytes(
            sealed, aad=f"multidrive:provider_cred:v1:{safe_ref}".encode("utf-8")
        )
        return ProviderOAuthCredentials.from_payload(json.loads(plaintext.decode("utf-8")))

    def delete(self, credential_ref: str) -> None:
        safe_ref = validate_credential_ref(credential_ref)
        with self._lock:
            self._items.pop(safe_ref, None)

    def exists(self, credential_ref: str) -> bool:
        safe_ref = validate_credential_ref(credential_ref)
        with self._lock:
            return safe_ref in self._items
