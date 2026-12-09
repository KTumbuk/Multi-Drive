# Multi Drive

Aplikasi desktop Windows (Flutter/Dart) untuk menghubungkan dan mengelola beberapa akun cloud storage melalui satu antarmuka.

> **Cakupan Milestone Saat Ini (Prototipe Desktop Lokal):**
> 1. Koneksi dan pengelolaan **beberapa akun Google Drive secara independen** (`Akun Drive`) dengan SQLite lokal dan Windows Credential Manager.
> 2. **Google Drive File Manager (`File Saya`)** untuk menjelajah file/folder asli Google Drive per akun maupun gabungan **Semua Akun**, membuat folder, mengunggah file lokal dengan progres, mengunduh file biner, mengekspor dokumen Google Workspace (Docs/Sheets/Slides/Drawings), mengubah nama, memindahkan file/folder dalam akun yang sama, memindahkan ke Sampah (Trash), mencari file, mengurutkan, dan melihat **Dibagikan dengan Saya**.
>
> Fitur multi-user penuh (registrasi/login Multi Drive, backend terpusat, PostgreSQL, sharing/kolaborator Multi Drive, tautan Guest, transfer lintas akun, Dropbox/OneDrive, dan mobile) tetap menjadi bagian dari spesifikasi produk lengkap di `PRD.md`, `Architecture.md`, dan `Database.md` untuk milestone berikutnya.

---

## Prasyarat Lingkungan Windows

1. **Windows 10 atau Windows 11** (tanpa memerlukan hak administrator).
2. **Flutter SDK** (`>= 3.47.0`, diuji pada Flutter `3.50.1` / Dart `3.14.0`).
3. **Visual Studio** (Visual Studio 2022/2026 yang didukung Flutter) dengan workload **"Desktop development with C++"** beserta komponen default-nya (diperlukan oleh `flutter run -d windows` dan `flutter build windows`).
4. Browser sistem default (Chrome, Edge, Firefox, dll.) untuk proses OAuth Google resmi.

Verifikasi lingkungan Anda dengan:

```powershell
flutter doctor
```

---

## 1. Konfigurasi Google Cloud & Google OAuth (Manual)

Multi Drive menggunakan **Google OAuth 2.0 resmi untuk Desktop App (RFC 8252 loopback + PKCE S256)** dan **Google Drive API v3**. Aplikasi **tidak** menyertakan kredensial Google OAuth di dalam repositori.

### Langkah di Google Cloud Console

1. Buka [Google Cloud Console](https://console.cloud.google.com/) dan buat atau pilih proyek (misalnya `Multi Drive Local`).
2. **Aktifkan Google Drive API**:
   - Masuk ke **APIs & Services → Library**.
   - Cari **Google Drive API** dan klik **Enable**.
3. **Konfigurasi OAuth Consent Screen (Google Auth Platform)**:
   - Masuk ke **Google Auth Platform → Overview / Branding** (atau **APIs & Services → OAuth consent screen**).
   - Pilih tipe **External** dan isi nama aplikasi (`Multi Drive`) serta email dukungan.
   - Pada bagian **Audience / Test users**, tambahkan **semua alamat email Google** yang akan Anda uji (minimal 2 akun berbeda, misalnya akun pribadi dan akun kuliah/kerja) selama status aplikasi masih **Testing**.
   - Pada bagian **Data Access / Scopes**, tambahkan dan izinkan scope berikut:
     - `openid`
     - `email`
     - `profile`
     - `https://www.googleapis.com/auth/drive` *(diperlukan agar File Manager dapat membaca, mengunduh, mengekspor, mengunggah, membuat folder, mengubah nama, memindahkan, dan memindahkan ke sampah file yang sudah ada di Google Drive; scope `drive.metadata.readonly` tidak dapat mengunduh/mengubah file dan `drive.file` hanya mencakup file yang dibuat/dibuka langsung oleh aplikasi ini)*
4. **Buat OAuth Client ID bertipe Desktop app**:
   - Masuk ke **APIs & Services → Credentials → Create Credentials → OAuth client ID**.
   - Pilih Application type: **Desktop app** (mengizinkan loopback `http://127.0.0.1:<port>/oauth2callback` pada port dinamis tanpa perlu mendaftarkan port manual).
   - Klik **Create**, lalu unduh file JSON kredensial (`client_secret_....json`).

### Memperbarui Izin Akun yang Sudah Terhubung Sebelumnya

Jika Anda sudah menghubungkan akun Google Drive pada milestone sebelumnya (yang masih memakai scope `drive.metadata.readonly`):
- Data akun di SQLite dan kredensial lama di Windows Credential Manager **tidak dihapus**.
- Multi Drive akan menandai akun tersebut sebagai **Perlu Otorisasi Ulang** pada menu **Akun Drive** dan menampilkan tombol **Otorisasi Ulang** pada **File Saya**.
- Klik **Otorisasi Ulang** untuk setiap akun dan pastikan kotak izin Google Drive dicentang pada layar persetujuan Google. Kredensial baru baru akan menggantikan kredensial lama setelah otorisasi penuh berhasil.

### Menyediakan Kredensial ke Aplikasi (Jangan Commit ke Git!)

Pilih salah satu cara berikut (urutan prioritas dari tertinggi ke terendah):

1. `--dart-define=GOOGLE_CLIENT_ID=...` dan `--dart-define=GOOGLE_CLIENT_SECRET=...`
2. Variabel lingkungan `MULTIDRIVE_GOOGLE_CLIENT_ID` dan `MULTIDRIVE_GOOGLE_CLIENT_SECRET`
3. Path JSON pada variabel lingkungan `MULTIDRIVE_GOOGLE_OAUTH_CONFIG`
4. File JSON per pengguna: `%LOCALAPPDATA%\MultiDrive\google_oauth_client.json`
5. File JSON lokal proyek (diabaikan di `.gitignore`): `config/google_oauth_client.local.json` (lihat format contoh di [config/google_oauth_client.example.json](config/google_oauth_client.example.json))

> **Keamanan:** Jangan pernah menaruh `client_secret`, token akses, atau refresh token asli ke dalam source code, dokumentasi, atau Git commit.

---

## 2. Menjalankan dan Menguji Aplikasi di Windows

```powershell
# 1. Pasang dependensi
flutter pub get

# 2. Jalankan analisis statis
flutter analyze

# 3. Jalankan seluruh automated test
flutter test

# 4. Build Windows debug
flutter build windows --debug

# 5. Jalankan aplikasi desktop Windows
flutter run -d windows
```

---

## 3. Arsitektur Penyimpanan Lokal & Keamanan Kredensial

### Persistensi Metadata Lokal (SQLite)

- Lokasi database: `%LOCALAPPDATA%\MultiDrive\multidrive.db` (per pengguna Windows, tanpa hak administrator).
- Dikelola dengan `sqflite_common_ffi` dan migrasi berversi (`database/migrations/001_create_drive_accounts.sql` & `lib/features/connected_drives/data/database/migrations.dart`).
- Tabel `drive_accounts` hanya menyimpan metadata akun non-sensitif (`drive_id`, `provider`, `provider_account_id`, `account_email`, `display_name`, `credential_ref`, `connection_status`, `connected_at`, `last_verified_at`, `last_error_message`, `created_at`, `updated_at`).
- Google Drive tetap menjadi source of truth untuk daftar file; isi file cloud tidak disimpan ke SQLite.
- Di dalam aplikasi, setiap item cloud diidentifikasi dengan pasangan `(driveId, fileId)` agar operasi antar akun Google Drive tidak pernah tertukar.

### Penyimpanan Kredensial Aman (Windows Credential Manager)

- Diabstraksikan melalui `CredentialStore` (`lib/platform/credential_storage/credential_store.dart`).
- Pada Windows, `WindowsCredentialManagerStore` memanggil Win32 `advapi32.dll` (`CredWriteW`, `CredReadW`, `CredDeleteW`, `CredFree`) dengan tipe `CRED_TYPE_GENERIC` dan persistensi `CRED_PERSIST_LOCAL_MACHINE`.
- Setiap akun memiliki entri terpisah dengan kunci `MultiDrive:oauth:google_drive:<drive_id>` yang dapat diperiksa via `cmdkey /list` atau **Control Panel → Credential Manager**.

---

## 4. Fitur Google Drive File Manager (`File Saya`)

- **Filter Akun:** Pilih **Semua Akun** atau salah satu akun Google Drive terhubung; setiap item menampilkan label akun sumber.
- **Navigasi Folder:** Buka folder bersarang, kembali ke folder induk (**Naik**), lompat lewat **breadcrumb**, atau kembali ke root. Membuka folder dari **Semua Akun** mengunci navigasi dan aksi ke akun pemilik folder tersebut.
- **Operasi File Nyata (Google Drive API v3):**
  - Buat folder (`POST /drive/v3/files`)
  - Unggah file lokal via dialog Windows (`file_selector`) dengan Resumable Upload & progres real-time (`POST /upload/drive/v3/files?uploadType=resumable` + streaming `PUT`)
  - Unduh file biasa (`GET /drive/v3/files/{id}?alt=media`) ke file sementara `.multidrive.part` sebelum mengganti file tujuan
  - Ekspor dokumen Google Workspace (Docs → DOCX/PDF, Sheets → XLSX/PDF, Slides → PPTX/PDF, Drawings → PNG/PDF via `GET /drive/v3/files/{id}/export`)
  - Ubah nama (`PATCH /drive/v3/files/{id}`)
  - Pindahkan item dalam akun yang sama (`PATCH /drive/v3/files/{id}?addParents=...&removeParents=...`) dengan proteksi terhadap pindah ke diri sendiri / subfolder turunan
  - Pindahkan ke Sampah (`PATCH /drive/v3/files/{id}` dengan `{"trashed": true}`, tidak pernah menghapus permanen)
  - Pencarian berdasarkan nama lintas akun / per akun + **Buka Folder Induk**, pengurutan (Nama, Tanggal Diubah, Ukuran, Tipe), dan tampilan **Dibagikan dengan Saya** yang menghormati `capabilities` Google Drive.

---

## 5. Batasan yang Diketahui

- **Prototipe lokal single-user:** Belum mencakup registrasi/login Multi Drive, backend terpusat, PostgreSQL, sharing/undangan kolaborator Multi Drive, tautan Guest, transfer antar akun Google Drive yang berbeda, atau provider Dropbox/OneDrive.
- **Batas ekspor Google Workspace API:** Google Drive API membatasi ukuran hasil ekspor dokumen Google Workspace maksimal 10 MB per permintaan.
- **Google OAuth Testing Mode:** Selama OAuth Consent Screen masih berstatus *Testing* di Google Cloud Console, refresh token Google dapat kedaluwarsa otomatis setelah 7 hari dan hanya akun pada daftar *Test users* yang dapat login.
- **Batas ukuran Win32 Credential Manager:** Payload blob maksimum per entri Generic Credential Windows adalah 2.560 byte (`CRED_MAX_CREDENTIAL_BLOB_SIZE`).
