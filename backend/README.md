# Multi Drive Backend (FastAPI + PostgreSQL + Rclone)

Backend REST API untuk autentikasi pengguna Multi Drive, kepemilikan akun cloud drive (`drive_accounts`), manajemen file terpusat (`drive_items`), alur Google OAuth terkelola server, integrasi `rclone` terisolasi per akun, dan penyimpanan kredensial provider terenkripsi.

## Arsitektur
- **Framework:** FastAPI + Uvicorn (Python 3.10+)
- **Database:** PostgreSQL (`multidrive`), driver `psycopg` (v3) dengan parameterized queries.
- **Password Hashing:** Argon2id (`argon2-cffi`).
- **Session Management:** Token Bearer acak berentropi tinggi (`secrets.token_urlsafe(48)`); hanya hash SHA-256 yang disimpan pada `user_sessions`.
- **OAuth State & PKCE:** `state` acak sekali pakai (hash SHA-256 di `oauth_authorization_states` terikat ke `user_id`) + PKCE S256 (`code_verifier` terenkripsi AES-256-GCM).
- **Penyimpanan Kredensial Provider (Server-Side):** `EncryptedFileCredentialStore` (AES-256-GCM + AAD terikat ke `credential_ref`) di `/var/lib/multidrive/credentials/` dengan kunci master terpisah di `/etc/multidrive/credential_master.key` (`chmod 600`).
- **Provider Adapter Hybrid (Rclone + Google Drive API v3):**
  - `RcloneRunner` (`--config /dev/null`, tanpa `shell=True`, tanpa file `rclone.conf` plaintext di disk, env terisolasi `RCLONE_CONFIG_<REMOTE>_*` per `drive_id`, bounded concurrency, sanitasi stderr) untuk kuota (`rclone about --json`), unggah streaming (`rclone copyto`), dan listing terstruktur (`rclone lsjson`).
  - Google Drive API v3 berbasis `provider_item_id` eksak untuk listing berpaginasi + `capabilities` + `sharedWithMe`, rename, move dalam akun yang sama, trash (`{"trashed": true}`), pencarian nama file, serta streaming unduhan & ekspor dokumen Google Workspace.

## Endpoint
| Method | Path | Auth | Keterangan |
|---|---|---|---|
| `GET` | `/api/v1/health` | Publik | Cek status server & koneksi PostgreSQL |
| `POST` | `/api/v1/auth/register` | Publik | Registrasi pengguna baru ke `users` + buat sesi awal |
| `POST` | `/api/v1/auth/login` | Publik | Verifikasi kredensial + buat sesi |
| `GET` | `/api/v1/auth/me` | Bearer | Validasi sesi & profil aman pengguna |
| `POST` | `/api/v1/auth/logout` | Bearer | Cabut sesi aktif di `user_sessions` |
| `GET` | `/api/v1/drives/google/status` | Bearer | Cek kesiapan konfigurasi Google OAuth server |
| `GET` | `/api/v1/drives` | Bearer | Daftar `drive_accounts` milik pengguna |
| `GET` | `/api/v1/drives/{drive_id}` | Bearer | Detail satu akun drive milik pengguna |
| `GET` | `/api/v1/drives/{drive_id}/quota` | Bearer | Ambil kuota penyimpanan nyata via `rclone about --json` |
| `GET` | `/api/v1/drives/{drive_id}/items` | Bearer | Daftar file/folder pada satu akun drive terhubung |
| `POST` | `/api/v1/drives/google/connect` | Bearer | Mulai alur Google OAuth + PKCE terikat ke `user_id` |
| `POST` | `/api/v1/drives/google/callback` | Bearer | Selesaikan callback OAuth dari loopback relay desktop |
| `GET` | `/api/v1/drives/google/callback` | State | Callback redirect browser langsung (untuk HTTPS publik) |
| `POST` | `/api/v1/drives/{drive_id}/verify` | Bearer | Verifikasi & refresh token server-side |
| `POST` | `/api/v1/drives/{drive_id}/reauthorize` | Bearer | Mulai otorisasi ulang untuk satu akun drive |
| `DELETE` | `/api/v1/drives/{drive_id}` | Bearer | Putuskan koneksi satu akun drive & hapus kredensial server |
| `GET` | `/api/v1/items` | Bearer | Daftar file terpadu lintas seluruh drive milik pengguna |
| `GET` | `/api/v1/items/{item_id}` | Bearer | Detail metadata satu item milik pengguna |
| `GET` | `/api/v1/items/{item_id}/breadcrumbs` | Bearer | Rantai folder induk untuk navigasi breadcrumb |
| `POST` | `/api/v1/items/folders` | Bearer | Buat folder nyata di Google Drive + sinkron ke `drive_items` |
| `POST` | `/api/v1/items/upload` | Bearer | Unggah file streaming (multipart → temp disk → `rclone copyto`) |
| `GET` | `/api/v1/items/{item_id}/download` | Bearer | Unduh file streaming atau ekspor Google Workspace |
| `PATCH` | `/api/v1/items/{item_id}` | Bearer | Ubah nama file/folder nyata di Google Drive |
| `POST` | `/api/v1/items/{item_id}/move` | Bearer | Pindahkan item dalam akun drive yang sama |
| `DELETE` | `/api/v1/items/{item_id}` | Bearer | Pindahkan item ke Sampah Google Drive (tidak hapus permanen) |
| `GET` | `/api/v1/search?q=...` | Bearer | Pencarian nama file lintas seluruh drive milik pengguna |

## Menjalankan di Ubuntu Server
```bash
sudo systemctl status multidrive-backend
sudo systemctl restart multidrive-backend

# Atau jalankan manual:
cd /opt/multidrive-backend
source .venv/bin/activate
uvicorn app.main:app --host 0.0.0.0 --port 8000
```

## Menjalankan Pengujian Backend
```bash
cd /opt/multidrive-backend
.venv/bin/python -m pytest -v
```
