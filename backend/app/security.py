"""Password hashing (Argon2id), opaque session tokens, PKCE/state utilities, and rate limiting."""

from __future__ import annotations

import base64
import hashlib
import secrets
import threading
import time
from collections import defaultdict, deque
from urllib.parse import urlparse

from argon2 import PasswordHasher
from argon2.exceptions import InvalidHashError, VerificationError, VerifyMismatchError

_password_hasher = PasswordHasher(
    time_cost=3,
    memory_cost=65536,
    parallelism=4,
    hash_len=32,
    salt_len=16,
)

# Precomputed dummy hash used during login when an email does not exist,
# mitigating timing differences between existing and non-existing accounts.
_DUMMY_PASSWORD_HASH = _password_hasher.hash("MultiDrive-Dummy-Timing-Guard-99!")


def normalize_email(raw_email: str) -> str:
    """Consistently normalizes email addresses for lookup and uniqueness."""
    return raw_email.strip().lower()


def hash_password(plain_password: str) -> str:
    """Hashes a plaintext password with Argon2id."""
    return _password_hasher.hash(plain_password)


def verify_password(plain_password: str, stored_hash: str) -> tuple[bool, bool]:
    """Verifies a plaintext password against a stored Argon2 hash.

    Returns (is_valid, needs_rehash).
    """
    try:
        _password_hasher.verify(stored_hash, plain_password)
        return True, _password_hasher.check_needs_rehash(stored_hash)
    except (VerifyMismatchError, VerificationError, InvalidHashError):
        return False, False


def verify_dummy_password(plain_password: str) -> None:
    """Runs Argon2 verification against a constant dummy hash on missing user."""
    try:
        _password_hasher.verify(_DUMMY_PASSWORD_HASH, plain_password)
    except (VerifyMismatchError, VerificationError, InvalidHashError):
        pass


def generate_session_token() -> tuple[str, str]:
    """Generates a high-entropy opaque bearer token and its SHA-256 hex digest.

    Only the SHA-256 hash is persisted in PostgreSQL (`user_sessions.token_hash`).
    The raw token is returned once to the authenticated client and stored in
    Windows Credential Manager.
    """
    raw_token = secrets.token_urlsafe(48)
    return raw_token, hash_session_token(raw_token)


def hash_session_token(raw_token: str) -> str:
    """Returns the 64-character lowercase SHA-256 hex digest of a session token."""
    return hashlib.sha256(raw_token.encode("utf-8")).hexdigest()


def generate_oauth_state() -> tuple[str, str]:
    """Generates a high-entropy OAuth CSRF state token and its SHA-256 hex digest."""
    raw_state = secrets.token_urlsafe(32)
    return raw_state, hash_oauth_state(raw_state)


def hash_oauth_state(raw_state: str) -> str:
    """Returns the 64-character lowercase SHA-256 hex digest of an OAuth state token."""
    return hashlib.sha256(raw_state.encode("utf-8")).hexdigest()


def generate_guest_token() -> str:
    """Generates a cryptographically secure high-entropy token for Guest links or claim credentials."""
    return secrets.token_urlsafe(32)


def hash_guest_token(raw_token: str) -> str:
    """Returns the 64-character lowercase SHA-256 hex digest of a Guest link or claim token."""
    return hashlib.sha256(raw_token.encode("utf-8")).hexdigest()


def generate_pkce_pair() -> tuple[str, str]:
    """Generates an RFC 7636 PKCE (code_verifier, code_challenge) pair using S256."""
    verifier = secrets.token_urlsafe(48)
    digest = hashlib.sha256(verifier.encode("ascii")).digest()
    challenge = base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")
    return verifier, challenge


def validate_oauth_redirect_uri(
    redirect_uri: str | None,
    *,
    public_callback_uri: str | None = None,
) -> str:
    """Validates an OAuth redirect URI against strict topology security rules.

    Allowed values:
    1. Exact match to configured `public_callback_uri` (HTTPS production domain).
    2. RFC 8252 desktop loopback callback URI:
       `http://127.0.0.1:<port>/oauth2callback` or `http://localhost:<port>/oauth2callback`
       where port is in 1024..65535 and no query/fragment/credentials are present.

    Private LAN HTTP IPs (e.g., `http://192.168.x.x:...`) and arbitrary hosts are
    explicitly rejected because Google OAuth prohibits them and open redirects
    pose a token/code interception risk.
    """
    cleaned = (redirect_uri or "").strip()
    if not cleaned:
        if public_callback_uri:
            return public_callback_uri
        raise ValueError(
            "Redirect URI OAuth tidak tersedia. Pastikan aplikasi desktop mengirim "
            "alamat loopback lokal atau server memiliki GOOGLE_OAUTH_PUBLIC_CALLBACK_URI."
        )

    if public_callback_uri and cleaned == public_callback_uri:
        return cleaned

    parsed = urlparse(cleaned)
    if (
        parsed.scheme != "http"
        or parsed.hostname not in ("127.0.0.1", "localhost")
        or parsed.username is not None
        or parsed.password is not None
        or parsed.query
        or parsed.fragment
        or parsed.path != "/oauth2callback"
    ):
        raise ValueError(
            "Redirect URI OAuth tidak valid. Hanya alamat loopback lokal "
            "(http://127.0.0.1:<port>/oauth2callback) atau HTTPS callback terdaftar yang diizinkan."
        )

    try:
        port = parsed.port
    except ValueError:
        port = None
    if port is None or port < 1024 or port > 65535:
        raise ValueError("Port redirect URI loopback harus berada di antara 1024 dan 65535.")

    return f"http://{parsed.hostname}:{port}/oauth2callback"


class SlidingWindowRateLimiter:
    """Thread-safe in-memory sliding-window rate limiter keyed by scope + client IP."""

    def __init__(self, window_seconds: int = 60) -> None:
        self._window_seconds = window_seconds
        self._lock = threading.Lock()
        self._buckets: dict[str, deque[float]] = defaultdict(deque)

    def check(self, key: str, max_requests: int) -> tuple[bool, int]:
        """Checks and records a hit for [key].

        Returns (allowed, retry_after_seconds).
        """
        if max_requests <= 0:
            return True, 0

        now = time.monotonic()
        cutoff = now - self._window_seconds

        with self._lock:
            bucket = self._buckets[key]
            while bucket and bucket[0] <= cutoff:
                bucket.popleft()

            if len(bucket) >= max_requests:
                oldest = bucket[0]
                retry_after = max(1, int(self._window_seconds - (now - oldest)) + 1)
                return False, retry_after

            bucket.append(now)
            return True, 0

    def reset(self) -> None:
        with self._lock:
            self._buckets.clear()
