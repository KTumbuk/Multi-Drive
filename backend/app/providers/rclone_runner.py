"""Controlled, per-account isolated Rclone execution engine.

Security & reliability guarantees:
- NEVER invokes a shell (`shell=False` always, explicit argument arrays only).
- NEVER persists plaintext OAuth tokens into `rclone.conf` files on disk or in Git:
  always runs with `--config /dev/null` and injects isolated per-account
  `RCLONE_CONFIG_<REMOTE>_*` environment variables strictly into that child process.
- Validates remote names, folder IDs, and item names to prevent flag injection
  and path traversal.
- Sanitizes stderr before logging or surfacing errors so tokens/secrets never leak.
- Enforces bounded concurrency (`BoundedSemaphore`) and explicit subprocess timeouts.
- Never implements or invokes `rclone mount`.
"""

from __future__ import annotations

import json
import logging
import os
import re
import subprocess
import threading
from collections.abc import Iterator
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from uuid import UUID

from ..config import GoogleOAuthSettings
from ..credentials.store import ProviderOAuthCredentials
from .oauth_base import (
    PROVIDER_DROPBOX,
    PROVIDER_GOOGLE_DRIVE,
    PROVIDER_ONEDRIVE,
    provider_display_name,
)

logger = logging.getLogger("multidrive.rclone")

_REMOTE_NAME_RE = re.compile(r"^[a-z0-9_]{8,32}$")
_PROVIDER_ID_RE = re.compile(r"^[A-Za-z0-9._!:-]{1,256}$")
_SECRET_REDACTION_PATTERNS: tuple[re.Pattern[str], ...] = (
    re.compile(r"(Bearer\s+)[A-Za-z0-9._\-+/=]+", re.IGNORECASE),
    re.compile(r'("access_token"\s*:\s*")[^"]+(")', re.IGNORECASE),
    re.compile(r'("refresh_token"\s*:\s*")[^"]+(")', re.IGNORECASE),
    re.compile(r'("client_secret"\s*:\s*")[^"]+(")', re.IGNORECASE),
    re.compile(r"(ya29\.[A-Za-z0-9._\-]+)"),
    re.compile(r"(1//[A-Za-z0-9._\-]+)"),
    re.compile(r"(sl\.[A-Za-z0-9._\-]+)"),
    re.compile(r"(eyJ[A-Za-z0-9._\-]{20,})"),
)


class RcloneError(RuntimeError):
    """Sanitized rclone execution failure mapped to an HTTP-safe Indonesian message."""

    def __init__(
        self,
        message: str,
        *,
        code: str = "rclone_error",
        status_code: int = 502,
        requires_reauth: bool = False,
    ) -> None:
        super().__init__(message)
        self.message = message
        self.code = code
        self.status_code = status_code
        self.requires_reauth = requires_reauth


@dataclass(frozen=True)
class IsolatedDriveContext:
    """Ephemeral per-account execution context mapping one `drive_id` -> one isolated remote."""

    drive_id: UUID
    account_email: str
    credentials: ProviderOAuthCredentials
    google_oauth: GoogleOAuthSettings | None = None
    provider: str = PROVIDER_GOOGLE_DRIVE
    client_id: str = ""
    client_secret: str = ""
    provider_metadata: dict[str, str] = field(default_factory=dict)

    @property
    def effective_provider(self) -> str:
        raw = (self.provider or self.credentials.provider or PROVIDER_GOOGLE_DRIVE).strip().lower()
        return raw or PROVIDER_GOOGLE_DRIVE

    @property
    def effective_client_id(self) -> str:
        if self.client_id:
            return self.client_id
        if self.google_oauth is not None:
            return self.google_oauth.client_id
        return ""

    @property
    def effective_client_secret(self) -> str:
        if self.client_secret:
            return self.client_secret
        if self.google_oauth is not None:
            return self.google_oauth.client_secret
        return ""

    @property
    def effective_metadata(self) -> dict[str, str]:
        merged = dict(self.credentials.provider_metadata)
        merged.update(self.provider_metadata)
        return merged

    @property
    def remote_name(self) -> str:
        # Stable per-drive isolated remote identifier (never shared across accounts/users).
        name = f"md_{self.drive_id.hex[:16]}"
        if not _REMOTE_NAME_RE.match(name):
            raise RcloneError("Nama remote terisolasi tidak valid.", code="invalid_remote")
        return name

    def __repr__(self) -> str:
        return (
            f"IsolatedDriveContext(drive_id={self.drive_id}, provider={self.effective_provider!r}, "
            f"remote_name={self.remote_name!r}, account_email={self.account_email!r})"
        )


@dataclass(frozen=True)
class RcloneQuotaInfo:
    kapasitas_total: int | None
    kapasitas_terpakai: int | None
    trashed: int | None = None
    free: int | None = None


def sanitize_rclone_stderr(raw_stderr: str) -> str:
    """Strips any OAuth tokens, headers, or secrets from stderr output."""
    cleaned = raw_stderr or ""
    for pattern in _SECRET_REDACTION_PATTERNS:
        if pattern.groups >= 2:
            cleaned = pattern.sub(r"\1[REDACTED]\2", cleaned)
        else:
            cleaned = pattern.sub("[REDACTED]", cleaned)
    lines = [line.strip() for line in cleaned.splitlines() if line.strip()]
    return " | ".join(lines[-3:])[:400]


def validate_single_segment_name(raw_name: str, *, item_label: str = "item") -> str:
    """Validates a single filename or folder name safely for Google Drive & rclone."""
    cleaned = (raw_name or "").strip()
    if not cleaned:
        raise RcloneError(
            f"Nama {item_label} tidak boleh kosong.",
            code="empty_name",
            status_code=400,
        )
    if len(cleaned) > 255:
        raise RcloneError(
            f"Nama {item_label} maksimal 255 karakter.",
            code="name_too_long",
            status_code=400,
        )
    if re.search(r"[\x00-\x1F\x7F]", cleaned):
        raise RcloneError(
            f"Nama {item_label} mengandung karakter kontrol yang tidak valid.",
            code="invalid_name_chars",
            status_code=400,
        )
    if "/" in cleaned or "\\" in cleaned or cleaned in (".", ".."):
        raise RcloneError(
            f"Nama {item_label} tidak boleh mengandung karakter '/' atau '\\'.",
            code="invalid_path_separator",
            status_code=400,
        )
    return cleaned


def validate_provider_folder_id(folder_id: str | None) -> str | None:
    if folder_id is None:
        return None
    cleaned = folder_id.strip()
    if not cleaned or cleaned == "root":
        return None
    if not _PROVIDER_ID_RE.match(cleaned):
        raise RcloneError(
            "ID folder tujuan tidak valid.",
            code="invalid_folder_id",
            status_code=400,
        )
    return cleaned


def validate_remote_path(raw_path: str | None) -> str:
    """Validates and normalizes a relative remote path for path-based rclone backends."""
    if raw_path is None:
        return ""
    cleaned = raw_path.strip().strip("/")
    if not cleaned:
        return ""
    if "\\" in cleaned or re.search(r"[\x00-\x1F\x7F]", cleaned):
        raise RcloneError(
            "Path remote mengandung karakter yang tidak valid.",
            code="invalid_remote_path",
            status_code=400,
        )
    parts = [p for p in cleaned.split("/") if p]
    for part in parts:
        if part in (".", "..") or part.startswith("-"):
            raise RcloneError(
                "Path remote tidak valid.",
                code="invalid_remote_path",
                status_code=400,
            )
    return "/".join(parts)


def join_remote_path(parent_path: str | None, name: str) -> str:
    safe_name = validate_single_segment_name(name, item_label="item")
    safe_parent = validate_remote_path(parent_path)
    return f"{safe_parent}/{safe_name}" if safe_parent else safe_name


class RcloneRunner:
    """Executes controlled rclone subcommands with strict per-drive credential isolation."""

    def __init__(
        self,
        *,
        binary: str = "rclone",
        max_concurrent: int = 6,
        metadata_timeout_seconds: float = 45.0,
        transfer_timeout_seconds: float = 600.0,
    ) -> None:
        self._binary = binary
        self._semaphore = threading.BoundedSemaphore(max(1, max_concurrent))
        self._metadata_timeout = metadata_timeout_seconds
        self._transfer_timeout = transfer_timeout_seconds

    def get_version(self) -> str:
        """Returns the installed rclone version string."""
        try:
            proc = subprocess.run(
                [self._binary, "version"],
                capture_output=True,
                text=True,
                timeout=10.0,
                check=False,
                shell=False,
            )
        except FileNotFoundError:
            raise RcloneError(
                "Rclone belum terpasang di server Ubuntu.",
                code="rclone_not_installed",
                status_code=503,
            ) from None
        except subprocess.TimeoutExpired:
            raise RcloneError(
                "Pemeriksaan versi rclone habis waktu.",
                code="rclone_timeout",
                status_code=504,
            ) from None

        if proc.returncode != 0:
            raise RcloneError(
                "Gagal membaca versi rclone di server.",
                code="rclone_version_failed",
                status_code=503,
            )
        first_line = (proc.stdout.splitlines() or ["rclone"])[0].strip()
        return first_line

    def about(self, ctx: IsolatedDriveContext) -> RcloneQuotaInfo:
        """Retrieves real Google Drive quota via `rclone about --json`."""
        args = [
            "about",
            "--json",
            f"{ctx.remote_name}:",
        ]
        stdout = self._run_capture(ctx, args, timeout=self._metadata_timeout)
        try:
            data = json.loads(stdout or "{}")
        except json.JSONDecodeError:
            raise RcloneError(
                "Respons kuota dari rclone tidak valid.",
                code="rclone_invalid_json",
                status_code=502,
            ) from None

        def _opt_int(key: str) -> int | None:
            val = data.get(key)
            if val is None:
                return None
            try:
                parsed = int(val)
                return parsed if parsed >= 0 else None
            except (TypeError, ValueError):
                return None

        return RcloneQuotaInfo(
            kapasitas_total=_opt_int("total"),
            kapasitas_terpakai=_opt_int("used"),
            trashed=_opt_int("trashed"),
            free=_opt_int("free"),
        )

    def lsjson(
        self,
        ctx: IsolatedDriveContext,
        *,
        folder_id: str | None = None,
        dirs_only: bool = False,
        recursive: bool = False,
    ) -> list[dict]:
        """Lists items via `rclone lsjson` returning structured metadata including Google `ID`."""
        safe_folder = validate_provider_folder_id(folder_id)
        args = ["lsjson"]
        if recursive:
            args.append("--recursive")
        else:
            args.extend(["--max-depth", "1"])
        if dirs_only:
            args.append("--dirs-only")
        if safe_folder is not None:
            args.extend(["--drive-root-folder-id", safe_folder])
        args.append(f"{ctx.remote_name}:")

        stdout = self._run_capture(ctx, args, timeout=self._metadata_timeout)
        try:
            parsed = json.loads(stdout or "[]")
        except json.JSONDecodeError:
            raise RcloneError(
                "Format daftar file dari rclone tidak valid.",
                code="rclone_invalid_lsjson",
                status_code=502,
            ) from None
        return parsed if isinstance(parsed, list) else []

    def mkdir(
        self,
        ctx: IsolatedDriveContext,
        *,
        name: str,
        parent_folder_id: str | None = None,
    ) -> None:
        """Creates a folder on Google Drive via `rclone mkdir`."""
        safe_name = validate_single_segment_name(name, item_label="folder")
        safe_parent = validate_provider_folder_id(parent_folder_id)
        args = ["mkdir"]
        if safe_parent is not None:
            args.extend(["--drive-root-folder-id", safe_parent])
        args.extend(["--", f"{ctx.remote_name}:{safe_name}"])
        self._run_capture(ctx, args, timeout=self._metadata_timeout)

    def upload_file(
        self,
        ctx: IsolatedDriveContext,
        *,
        local_path: Path,
        filename: str,
        parent_folder_id: str | None = None,
    ) -> None:
        """Uploads a local temporary file to Google Drive via `rclone copyto`.

        Uses `--retries 1 --low-level-retries 2` to prevent duplicate uploads
        while handling transient network hiccups cleanly.
        """
        safe_name = validate_single_segment_name(filename, item_label="file")
        safe_parent = validate_provider_folder_id(parent_folder_id)
        args = [
            "copyto",
            "--retries",
            "1",
            "--low-level-retries",
            "2",
            "--drive-chunk-size",
            "16M",
        ]
        if safe_parent is not None:
            args.extend(["--drive-root-folder-id", safe_parent])
        args.extend(["--", str(local_path), f"{ctx.remote_name}:{safe_name}"])
        self._run_capture(ctx, args, timeout=self._transfer_timeout)

    def stream_download_by_path(
        self,
        ctx: IsolatedDriveContext,
        *,
        filename: str,
        parent_folder_id: str | None = None,
        chunk_size: int = 65536,
    ) -> Iterator[bytes]:
        """Streams file bytes from Google Drive via `rclone cat` without full RAM buffering."""
        safe_name = validate_single_segment_name(filename, item_label="file")
        safe_parent = validate_provider_folder_id(parent_folder_id)
        cmd = [self._binary, "--config", os.devnull, "cat"]
        if safe_parent is not None:
            cmd.extend(["--drive-root-folder-id", safe_parent])
        cmd.extend(["--", f"{ctx.remote_name}:{safe_name}"])

        env = self._build_isolated_env(ctx)
        self._semaphore.acquire()
        proc: subprocess.Popen[bytes] | None = None
        try:
            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
                shell=False,
            )
            assert proc.stdout is not None
            while True:
                chunk = proc.stdout.read(chunk_size)
                if not chunk:
                    break
                yield chunk
            _, stderr_bytes = proc.communicate(timeout=30.0)
            if proc.returncode != 0:
                stderr_text = sanitize_rclone_stderr(
                    stderr_bytes.decode("utf-8", errors="replace")
                )
                raise self._map_stderr_error(stderr_text, proc.returncode)
        except RcloneError:
            raise
        except FileNotFoundError:
            raise RcloneError(
                "Rclone belum terpasang di server Ubuntu.",
                code="rclone_not_installed",
                status_code=503,
            ) from None
        finally:
            if proc is not None and proc.poll() is None:
                proc.kill()
                try:
                    proc.wait(timeout=5.0)
                except subprocess.TimeoutExpired:
                    pass
            self._semaphore.release()

    def moveto(
        self,
        ctx: IsolatedDriveContext,
        *,
        src_name: str,
        dst_name: str,
        folder_id: str | None = None,
    ) -> None:
        """Renames or moves a uniquely named remote item via `rclone moveto`."""
        safe_src = validate_single_segment_name(src_name, item_label="item sumber")
        safe_dst = validate_single_segment_name(dst_name, item_label="item tujuan")
        safe_folder = validate_provider_folder_id(folder_id)
        args = ["moveto", "--retries", "1"]
        if safe_folder is not None:
            args.extend(["--drive-root-folder-id", safe_folder])
        args.extend(
            ["--", f"{ctx.remote_name}:{safe_src}", f"{ctx.remote_name}:{safe_dst}"]
        )
        self._run_capture(ctx, args, timeout=self._metadata_timeout)

    def trash_file(
        self,
        ctx: IsolatedDriveContext,
        *,
        filename: str,
        parent_folder_id: str | None = None,
    ) -> None:
        """Moves a remote file to Google Drive Trash via `rclone deletefile --drive-use-trash=true`."""
        safe_name = validate_single_segment_name(filename, item_label="file")
        safe_parent = validate_provider_folder_id(parent_folder_id)
        args = ["deletefile", "--drive-use-trash=true", "--retries", "1"]
        if safe_parent is not None:
            args.extend(["--drive-root-folder-id", safe_parent])
        args.extend(["--", f"{ctx.remote_name}:{safe_name}"])
        self._run_capture(ctx, args, timeout=self._metadata_timeout)

    def trash_folder(
        self,
        ctx: IsolatedDriveContext,
        *,
        folder_name: str,
        parent_folder_id: str | None = None,
    ) -> None:
        """Moves a remote folder to Google Drive Trash via `rclone purge --drive-use-trash=true`."""
        safe_name = validate_single_segment_name(folder_name, item_label="folder")
        safe_parent = validate_provider_folder_id(parent_folder_id)
        args = ["purge", "--drive-use-trash=true", "--retries", "1"]
        if safe_parent is not None:
            args.extend(["--drive-root-folder-id", safe_parent])
        args.extend(["--", f"{ctx.remote_name}:{safe_name}"])
        self._run_capture(ctx, args, timeout=self._metadata_timeout)

    def lsjson_path(
        self,
        ctx: IsolatedDriveContext,
        *,
        remote_path: str | None = None,
        dirs_only: bool = False,
        recursive: bool = False,
    ) -> list[dict]:
        """Lists a path-addressed remote directory via `rclone lsjson` (OneDrive/Dropbox)."""
        safe_path = validate_remote_path(remote_path)
        args = ["lsjson"]
        if recursive:
            args.append("--recursive")
        else:
            args.extend(["--max-depth", "1"])
        if dirs_only:
            args.append("--dirs-only")
        target = f"{ctx.remote_name}:{safe_path}" if safe_path else f"{ctx.remote_name}:"
        args.extend(["--", target])

        stdout = self._run_capture(ctx, args, timeout=self._metadata_timeout)
        try:
            parsed = json.loads(stdout or "[]")
        except json.JSONDecodeError:
            raise RcloneError(
                "Format daftar file dari rclone tidak valid.",
                code="rclone_invalid_lsjson",
                status_code=502,
            ) from None
        return parsed if isinstance(parsed, list) else []

    def mkdir_path(self, ctx: IsolatedDriveContext, *, remote_path: str) -> None:
        """Creates a folder on a path-based remote via `rclone mkdir`."""
        safe_path = validate_remote_path(remote_path)
        if not safe_path:
            raise RcloneError("Nama folder tidak boleh kosong.", code="empty_name", status_code=400)
        self._run_capture(
            ctx,
            ["mkdir", "--", f"{ctx.remote_name}:{safe_path}"],
            timeout=self._metadata_timeout,
        )

    def upload_file_path(
        self,
        ctx: IsolatedDriveContext,
        *,
        local_path: Path,
        remote_path: str,
    ) -> None:
        """Uploads a local temporary file to an exact remote path via `rclone copyto`."""
        safe_path = validate_remote_path(remote_path)
        if not safe_path:
            raise RcloneError("Nama file tujuan tidak boleh kosong.", code="empty_name", status_code=400)
        args = [
            "copyto",
            "--retries",
            "1",
            "--low-level-retries",
            "2",
            "--",
            str(local_path),
            f"{ctx.remote_name}:{safe_path}",
        ]
        self._run_capture(ctx, args, timeout=self._transfer_timeout)

    def stream_download_remote_path(
        self,
        ctx: IsolatedDriveContext,
        *,
        remote_path: str,
        chunk_size: int = 65536,
    ) -> Iterator[bytes]:
        """Streams file bytes from a path-based remote via `rclone cat`."""
        safe_path = validate_remote_path(remote_path)
        if not safe_path:
            raise RcloneError("Path file unduhan tidak valid.", code="invalid_remote_path", status_code=400)
        cmd = [self._binary, "--config", os.devnull, "cat", "--", f"{ctx.remote_name}:{safe_path}"]
        env = self._build_isolated_env(ctx)
        self._semaphore.acquire()
        proc: subprocess.Popen[bytes] | None = None
        try:
            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
                shell=False,
            )
            assert proc.stdout is not None
            while True:
                chunk = proc.stdout.read(chunk_size)
                if not chunk:
                    break
                yield chunk
            _, stderr_bytes = proc.communicate(timeout=30.0)
            if proc.returncode != 0:
                stderr_text = sanitize_rclone_stderr(
                    stderr_bytes.decode("utf-8", errors="replace")
                )
                raise self._map_stderr_error(stderr_text, proc.returncode, ctx.effective_provider)
        except RcloneError:
            raise
        except FileNotFoundError:
            raise RcloneError(
                "Rclone belum terpasang di server Ubuntu.",
                code="rclone_not_installed",
                status_code=503,
            ) from None
        finally:
            if proc is not None and proc.poll() is None:
                proc.kill()
                try:
                    proc.wait(timeout=5.0)
                except subprocess.TimeoutExpired:
                    pass
            self._semaphore.release()

    def moveto_path(
        self,
        ctx: IsolatedDriveContext,
        *,
        src_remote_path: str,
        dst_remote_path: str,
    ) -> None:
        """Renames or moves an item on a path-based remote via `rclone moveto`."""
        safe_src = validate_remote_path(src_remote_path)
        safe_dst = validate_remote_path(dst_remote_path)
        if not safe_src or not safe_dst:
            raise RcloneError("Path sumber atau tujuan tidak valid.", code="invalid_remote_path", status_code=400)
        self._run_capture(
            ctx,
            ["moveto", "--retries", "1", "--", f"{ctx.remote_name}:{safe_src}", f"{ctx.remote_name}:{safe_dst}"],
            timeout=self._metadata_timeout,
        )

    def delete_path(
        self,
        ctx: IsolatedDriveContext,
        *,
        remote_path: str,
        is_dir: bool,
    ) -> None:
        """Deletes/trashes a file (`deletefile`) or folder (`purge`) on a path-based remote."""
        safe_path = validate_remote_path(remote_path)
        if not safe_path:
            raise RcloneError("Path item yang akan dihapus tidak valid.", code="invalid_remote_path", status_code=400)
        cmd_name = "purge" if is_dir else "deletefile"
        self._run_capture(
            ctx,
            [cmd_name, "--retries", "1", "--", f"{ctx.remote_name}:{safe_path}"],
            timeout=self._metadata_timeout,
        )

    def _run_capture(
        self,
        ctx: IsolatedDriveContext,
        rclone_args: list[str],
        *,
        timeout: float,
    ) -> str:
        cmd = [
            self._binary,
            "--config",
            os.devnull,
            "--contimeout",
            "15s",
            "--timeout",
            "60s",
            *rclone_args,
        ]
        env = self._build_isolated_env(ctx)
        with self._semaphore:
            try:
                proc = subprocess.run(
                    cmd,
                    capture_output=True,
                    text=True,
                    env=env,
                    timeout=timeout,
                    check=False,
                    shell=False,
                )
            except FileNotFoundError:
                raise RcloneError(
                    "Rclone belum terpasang di server Ubuntu.",
                    code="rclone_not_installed",
                    status_code=503,
                ) from None
            except subprocess.TimeoutExpired:
                raise RcloneError(
                    "Operasi ke Google Drive habis waktu. Silakan coba lagi.",
                    code="rclone_timeout",
                    status_code=504,
                ) from None

        if proc.returncode != 0:
            sanitized = sanitize_rclone_stderr(proc.stderr)
            logger.warning(
                "rclone exited with code %s for drive=%s op=%s: %s",
                proc.returncode,
                ctx.drive_id,
                rclone_args[0] if rclone_args else "unknown",
                sanitized,
            )
            raise self._map_stderr_error(sanitized, proc.returncode, ctx.effective_provider)
        return proc.stdout

    @staticmethod
    def _build_isolated_env(ctx: IsolatedDriveContext) -> dict[str, str]:
        """Builds an isolated child-process env binding ONLY this single drive's token."""
        remote_upper = ctx.remote_name.upper()
        provider = ctx.effective_provider
        expiry_rfc3339 = (
            ctx.credentials.expires_at.astimezone(timezone.utc)
            .isoformat()
            .replace("+00:00", "Z")
        )
        token_payload = {
            "access_token": ctx.credentials.access_token,
            "token_type": ctx.credentials.token_type or "Bearer",
            "refresh_token": ctx.credentials.refresh_token or "",
            "expiry": expiry_rfc3339,
        }

        # Keep minimal base OS env so rclone finds system CA certs & temp dir,
        # without inheriting any stray RCLONE_CONFIG_* variables from parent env.
        env = {
            k: v
            for k, v in os.environ.items()
            if not k.upper().startswith("RCLONE_")
        }
        client_id = ctx.effective_client_id
        client_secret = ctx.effective_client_secret
        metadata = ctx.effective_metadata

        if provider == PROVIDER_GOOGLE_DRIVE:
            env[f"RCLONE_CONFIG_{remote_upper}_TYPE"] = "drive"
            env[f"RCLONE_CONFIG_{remote_upper}_CLIENT_ID"] = client_id
            env[f"RCLONE_CONFIG_{remote_upper}_CLIENT_SECRET"] = client_secret
            env[f"RCLONE_CONFIG_{remote_upper}_SCOPE"] = "drive"
            env[f"RCLONE_CONFIG_{remote_upper}_TOKEN"] = json.dumps(
                token_payload, separators=(",", ":")
            )
            env[f"RCLONE_CONFIG_{remote_upper}_USE_TRASH"] = "true"
        elif provider == PROVIDER_ONEDRIVE:
            env[f"RCLONE_CONFIG_{remote_upper}_TYPE"] = "onedrive"
            if client_id:
                env[f"RCLONE_CONFIG_{remote_upper}_CLIENT_ID"] = client_id
            if client_secret:
                env[f"RCLONE_CONFIG_{remote_upper}_CLIENT_SECRET"] = client_secret
            env[f"RCLONE_CONFIG_{remote_upper}_TOKEN"] = json.dumps(
                token_payload, separators=(",", ":")
            )
            if metadata.get("drive_id"):
                env[f"RCLONE_CONFIG_{remote_upper}_DRIVE_ID"] = metadata["drive_id"]
            if metadata.get("drive_type"):
                env[f"RCLONE_CONFIG_{remote_upper}_DRIVE_TYPE"] = metadata["drive_type"]
        elif provider == PROVIDER_DROPBOX:
            env[f"RCLONE_CONFIG_{remote_upper}_TYPE"] = "dropbox"
            if client_id:
                env[f"RCLONE_CONFIG_{remote_upper}_CLIENT_ID"] = client_id
            if client_secret:
                env[f"RCLONE_CONFIG_{remote_upper}_CLIENT_SECRET"] = client_secret
            env[f"RCLONE_CONFIG_{remote_upper}_TOKEN"] = json.dumps(
                token_payload, separators=(",", ":")
            )
        else:
            raise RcloneError(
                f"Penyedia cloud '{provider}' belum didukung oleh rclone runner.",
                code="unsupported_provider",
                status_code=400,
            )
        return env

    @staticmethod
    def _map_stderr_error(
        sanitized_stderr: str,
        return_code: int,
        provider: str = PROVIDER_GOOGLE_DRIVE,
    ) -> RcloneError:
        label = provider_display_name(provider)
        lower = sanitized_stderr.lower()
        if (
            "invalid_grant" in lower
            or "token has been expired or revoked" in lower
            or "oauth2: cannot fetch token" in lower
            or "expired_access_token" in lower
            or "invalid_access_token" in lower
            or "error 401" in lower
            or "unauthenticated" in lower
        ):
            return RcloneError(
                f"Otorisasi {label} telah kedaluwarsa atau dicabut. "
                "Silakan lakukan Otorisasi Ulang pada menu Akun Drive.",
                code="oauth_revoked",
                status_code=401,
                requires_reauth=True,
            )
        if (
            "ratelimitexceeded" in lower
            or "userratelimitexceeded" in lower
            or "too_many_requests" in lower
            or "error 429" in lower
        ):
            return RcloneError(
                f"Batas permintaan {label} sementara terlampaui. "
                "Silakan tunggu beberapa detik lalu coba lagi.",
                code="rate_limited",
                status_code=429,
            )
        if "directory not found" in lower or "object not found" in lower or "error 404" in lower or "not_found" in lower:
            return RcloneError(
                f"File atau folder tidak ditemukan di {label} (mungkin sudah dipindahkan atau dihapus).",
                code="remote_not_found",
                status_code=404,
            )
        if "insufficient" in lower or "error 403" in lower or "forbidden" in lower:
            return RcloneError(
                f"Izin akses ke item {label} ditolak oleh penyedia.",
                code="provider_forbidden",
                status_code=403,
            )
        return RcloneError(
            f"Operasi {label} melalui rclone gagal (kode {return_code}). Silakan coba lagi.",
            code=f"rclone_exit_{return_code}",
            status_code=502,
        )
