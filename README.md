# 🛡️ Backup 3 Tier Container AlmaLinux (CT100) di Proxmox VE + Rclone ke Google Drive

Tutorial membuat sistem backup otomatis **3 tingkat (hourly, daily, weekly)** untuk container **AlmaLinux (CT100)** di **Proxmox VE 9.2.2** yang berjalan di atas **VMware**. Backup disimpan **lokal** di Proxmox, lalu **daily** dan **weekly** disalin ke **Google Drive** menggunakan **rclone**.

---

## 📑 Daftar Isi

1. [Gambaran Umum](#-gambaran-umum)
2. [Arsitektur & Jadwal Backup](#-arsitektur--jadwal-backup)
3. [Prasyarat](#-prasyarat)
4. [Langkah 1 – Siapkan Folder Storage Backup](#langkah-1--siapkan-folder-storage-backup)
5. [Langkah 2 – Tambah Storage di Proxmox](#langkah-2--tambah-storage-di-proxmox)
6. [Langkah 3 – Buat Backup Job (3 Tier)](#langkah-3--buat-backup-job-3-tier)
7. [Langkah 4 – Install & Konfigurasi Rclone](#langkah-4--install--konfigurasi-rclone)
8. [Langkah 5 – Script Upload ke Google Drive](#langkah-5--script-upload-ke-google-drive)
9. [Langkah 6 – Jadwalkan dengan Cron](#langkah-6--jadwalkan-dengan-cron)
10. [Langkah 7 – Verifikasi](#langkah-7--verifikasi)
11. [Restore Backup](#-restore-backup)
12. [Troubleshooting](#-troubleshooting)
13. [Upload Tutorial ke GitHub](#-upload-tutorial-ini-ke-github)

---

## 📌 Gambaran Umum

| Komponen | Detail |
|---|---|
| Hypervisor dasar | VMware (Workstation / ESXi) |
| Virtualisasi di dalamnya | Proxmox VE 9.2.2 (node: `proxmox`) |
| Container | CT100 – AlmaLinux (LXC) |
| Mode backup | `snapshot`, kompresi `zstd` |
| Backup offsite | Google Drive via `rclone` |

> 💡 Backup di disk yang sama dengan sistem **tidak melindungi** jika disk/VM Proxmox rusak. Karena itu backup **daily & weekly** juga dikirim ke Google Drive sebagai salinan offsite.

---

## 🧱 Arsitektur & Jadwal Backup

```
                        ┌──────────────────────────┐
                        │   CT100 (AlmaLinux)      │
                        └────────────┬─────────────┘
                                     │ vzdump
        ┌────────────────────────────┼────────────────────────────┐
        ▼                            ▼                            ▼
 ┌──────────────┐            ┌──────────────┐            ┌──────────────┐
 │backup-hourly │            │ backup-daily │            │backup-weekly │
 │  (lokal)     │            │  (lokal)     │            │  (lokal)     │
 └──────────────┘            └──────┬───────┘            └──────┬───────┘
                                    │ rclone                    │ rclone
                                    ▼                           ▼
                           ┌─────────────────────────────────────────┐
                           │ Google Drive: proxmox-backup/daily      │
                           │               proxmox-backup/weekly     │
                           └─────────────────────────────────────────┘
```

| Tier | Storage Proxmox | Jadwal | Retensi (contoh) | Upload ke Drive |
|---|---|---|---|---|
| Hourly | `backup-hourly` | Setiap jam (`*:30`) | `keep-last=6` | ❌ Lokal saja |
| Daily | `backup-daily` | Setiap hari `21:00` | `keep-daily=7` | ✅ Cron `21:30` |
| Weekly | `backup-weekly` | Setiap Minggu `01:00` | `keep-weekly=4` | ✅ Cron `02:00` hari Minggu |

> ⚙️ Nilai retensi di atas hanya contoh, silakan sesuaikan dengan kapasitas disk dan kebutuhan Anda.

![Daftar Backup Job](images/01-backup-jobs.png)

---

## ✅ Prasyarat

- Proxmox VE sudah berjalan di VMware dan CT100 (AlmaLinux) sudah aktif.
- Akses `root` ke Proxmox (Web UI `https://<IP-PROXMOX>:8006` dan SSH / Shell).
- Ruang disk cukup untuk tiga folder backup.
- Akun Google dengan ruang Google Drive yang cukup.
- Folder `proxmox-backup` di Google Drive dengan subfolder `daily` dan `weekly`.
- Koneksi internet dari Proxmox.

> ℹ️ Container LXC **tidak membutuhkan nested virtualization**, jadi backup CT bisa berjalan normal walaupun Proxmox ada di dalam VMware.

---

## Langkah 1 – Siapkan Folder Storage Backup

Buka **Shell** Proxmox (Node `proxmox` → `>_ Shell`) lalu buat tiga folder:

```bash
mkdir -p /backup/hourly /backup/daily /backup/weekly
```

> 💡 Idealnya `/backup` berada di disk virtual terpisah (tambahkan virtual disk baru di VMware, lalu format & mount), supaya backup tidak memenuhi disk root Proxmox.

Contoh menambah disk terpisah (opsional, anggap disk baru adalah `/dev/sdb`):

```bash
mkfs.ext4 /dev/sdb
mkdir -p /backup
echo "UUID=$(blkid -s UUID -o value /dev/sdb) /backup ext4 defaults 0 2" >> /etc/fstab
mount -a
df -h /backup
```

---

## Langkah 2 – Tambah Storage di Proxmox

Lewat **Web UI**: `Datacenter` → `Storage` → `Add` → `Directory`, ulangi 3 kali:

| ID | Directory | Content |
|---|---|---|
| `backup-hourly` | `/backup/hourly` | VZDump backup file |
| `backup-daily` | `/backup/daily` | VZDump backup file |
| `backup-weekly` | `/backup/weekly` | VZDump backup file |

Atau lewat **CLI**:

```bash
pvesm add dir backup-hourly --path /backup/hourly --content backup
pvesm add dir backup-daily  --path /backup/daily  --content backup
pvesm add dir backup-weekly --path /backup/weekly --content backup
```

Cek hasilnya:

```bash
pvesm status
```

---

## Langkah 3 – Buat Backup Job (3 Tier)

Buka `Datacenter` → `Backup` → `Add`. Buat **3 job** berikut.

### 🔹 Job 1 – Hourly

| Field | Nilai |
|---|---|
| Node | `proxmox` |
| Storage | `backup-hourly` |
| Schedule | `*:30` (setiap jam pada menit ke-30) |
| Selection mode | Include selected VMs → **100** |
| Mode | Snapshot |
| Compression | ZSTD |
| Tab **Retention** | Keep Last: `6` |
| Enable | ✅ |

### 🔹 Job 2 – Daily

| Field | Nilai |
|---|---|
| Node | `proxmox` |
| Storage | `backup-daily` |
| Schedule | `21:00` |
| Selection mode | Include selected VMs → **100** |
| Mode | Snapshot |
| Compression | ZSTD |
| Tab **Retention** | Keep Daily: `7` |
| Enable | ✅ |

### 🔹 Job 3 – Weekly

| Field | Nilai |
|---|---|
| Node | `proxmox` |
| Storage | `backup-weekly` |
| Schedule | `sun 01:00` |
| Selection mode | Include selected VMs → **100** |
| Mode | Snapshot |
| Compression | ZSTD |
| Tab **Retention** | Keep Weekly: `4` |
| Enable | ✅ |

> ⚠️ **Jangan menjadwalkan hourly di `*:00`.** Pada pukul `21:00` (daily) dan `sun 01:00` (weekly), job hourly akan berjalan di menit yang sama dan bentrok karena CT100 sedang di-lock oleh job lain. Gunakan offset, misalnya `*:30`, agar tidak tabrakan.

Uji job secara manual: pilih job → **Run now**, lalu cek hasilnya di panel **Tasks**.

Hasil backup bisa dilihat di `CT100` → `Backup` (pilih storage di kanan atas):

![Daftar backup CT100](images/02-ct100-backup-list.png)

Format nama file: `vzdump-lxc-100-YYYY_MM_DD-HH_MM_SS.tar.zst`.

---

## Langkah 4 – Install & Konfigurasi Rclone

### 4.1 Install rclone di Proxmox

```bash
apt update && apt install -y curl unzip
curl https://rclone.org/install.sh | bash
rclone version
```

### 4.2 Buat remote Google Drive

Jalankan wizard:

```bash
rclone config
```

Ikuti pilihan berikut:

| Pertanyaan | Jawaban |
|---|---|
| `n/s/q>` | `n` (new remote) |
| `name>` | `gdrive` |
| `Storage>` | ketik `drive` (Google Drive) |
| `client_id>` | kosongkan (Enter) |
| `client_secret>` | kosongkan (Enter) |
| `scope>` | `1` (Full access) |
| `service_account_file>` | kosongkan |
| `Edit advanced config?` | `n` |
| `Use web browser to automatically authenticate?` | **`n`** (karena Proxmox tidak punya browser) |

Rclone akan menampilkan perintah seperti:

```
rclone authorize "drive" "eyJzY29wZSI6ImRyaXZlIn0"
```

### 4.3 Autorisasi dari PC/Laptop yang punya browser

Di **PC Windows/Linux/Mac** Anda (install rclone dari <https://rclone.org/downloads/>), jalankan:

```bash
rclone authorize "drive" "eyJzY29wZSI6ImRyaXZlIn0"
```

Browser akan terbuka → login Google → izinkan akses. Salin **token** (`{"access_token": ... }`) yang tampil di terminal, lalu **tempel** ke prompt `config_token>` di Proxmox.

Lanjutkan:

| Pertanyaan | Jawaban |
|---|---|
| `Configure this as a Shared Drive (Team Drive)?` | `n` |
| `Keep this "gdrive" remote?` | `y` |
| `q>` | `q` |

### 4.4 Jika folder `proxmox-backup` milik akun lain (shared folder)

Pada screenshot, folder `proxmox-backup` memiliki ikon *shared* dan pemiliknya akun lain. Jika folder tidak muncul saat `rclone lsd gdrive:`, gunakan **ID folder**:

1. Buka folder `proxmox-backup` di Google Drive.
2. Salin ID dari URL: `https://drive.google.com/drive/folders/`**`<FOLDER_ID>`**
3. Edit remote: `rclone config` → `e` → `gdrive` → atur **`root_folder_id`** ke `<FOLDER_ID>`.

Dengan cara ini path remote menjadi `gdrive:daily` dan `gdrive:weekly` (tanpa `proxmox-backup/`). Sesuaikan variabel `REMOTE` pada script di bawah.

![Folder Google Drive](images/03-google-drive-folder.png)

### 4.5 Tes koneksi

```bash
rclone lsd gdrive:
rclone lsd gdrive:proxmox-backup
```

Jika subfolder `daily` dan `weekly` tampil, konfigurasi berhasil. Jika belum ada:

```bash
rclone mkdir gdrive:proxmox-backup/daily
rclone mkdir gdrive:proxmox-backup/weekly
```

---

## Langkah 5 – Script Upload ke Google Drive

Buat file `/usr/local/bin/rclone-backup.sh`:

```bash
nano /usr/local/bin/rclone-backup.sh
```

Isi:

```bash
#!/bin/bash
# Sinkronisasi backup Proxmox (daily / weekly) ke Google Drive
# Pemakaian: rclone-backup.sh daily|weekly

TIER="$1"

if [[ "$TIER" != "daily" && "$TIER" != "weekly" ]]; then
  echo "Pemakaian: $0 daily|weekly"
  exit 1
fi

LOCAL="/backup/${TIER}/dump"
REMOTE="gdrive:proxmox-backup/${TIER}"
LOG="/var/log/rclone-backup-${TIER}.log"
LOCK="/var/lock/rclone-backup-${TIER}.lock"

# Cegah dua proses berjalan bersamaan
exec 9>"$LOCK"
flock -n 9 || { echo "$(date) Masih ada proses lain berjalan" >> "$LOG"; exit 1; }

echo "===== $(date '+%F %T') Mulai sync ${TIER} =====" >> "$LOG"

rclone sync "$LOCAL" "$REMOTE" \
  --include "vzdump-lxc-100-*" \
  --transfers 2 \
  --drive-chunk-size 64M \
  --retries 3 \
  --log-file "$LOG" \
  --log-level INFO

STATUS=$?
echo "===== $(date '+%F %T') Selesai (exit code: ${STATUS}) =====" >> "$LOG"
exit $STATUS
```

Beri izin eksekusi:

```bash
chmod +x /usr/local/bin/rclone-backup.sh
```

> ℹ️ Direktori `dump/` otomatis dibuat Proxmox di dalam folder storage setelah backup pertama berjalan.
>
> ⚠️ `rclone sync` membuat isi Google Drive **sama persis** dengan folder lokal, termasuk **menghapus** file di Drive yang sudah dihapus oleh retensi Proxmox. Jika ingin Drive menyimpan lebih lama dari lokal, ganti `sync` dengan `copy`, lalu bersihkan file lama dengan:
> ```bash
> rclone delete gdrive:proxmox-backup/daily --min-age 30d
> ```

Tes manual:

```bash
/usr/local/bin/rclone-backup.sh daily
tail -f /var/log/rclone-backup-daily.log
```

---

## Langkah 6 – Jadwalkan dengan Cron

```bash
crontab -e
```

Tambahkan:

```cron
# Upload backup DAILY ke Google Drive, setiap hari 21:30 (setelah job daily 21:00 selesai)
30 21 * * * /usr/local/bin/rclone-backup.sh daily

# Upload backup WEEKLY ke Google Drive, setiap Minggu 02:00 (setelah job weekly 01:00 selesai)
0 2 * * 0 /usr/local/bin/rclone-backup.sh weekly
```

Pastikan jam server benar (zona waktu Indonesia):

```bash
timedatectl set-timezone Asia/Jakarta
timedatectl
```

> 💡 Beri jeda cukup antara jam backup Proxmox dan jam upload rclone. Jika ukuran backup membesar, majukan/mundurkan jadwal cron.

---

## Langkah 7 – Verifikasi

| Pemeriksaan | Perintah / Lokasi |
|---|---|
| Daftar backup lokal | `ls -lh /backup/hourly/dump /backup/daily/dump /backup/weekly/dump` |
| Jadwal berikutnya | `Datacenter` → `Backup` (kolom *Next Run*) |
| Riwayat task | Panel **Tasks** di bawah Web UI |
| File di Google Drive | `rclone ls gdrive:proxmox-backup` |
| Total ukuran di Drive | `rclone size gdrive:proxmox-backup` |
| Log upload | `tail -n 50 /var/log/rclone-backup-daily.log` |
| Cron aktif | `crontab -l` |

---

## ♻️ Restore Backup

### A. Restore dari backup lokal (Web UI)

1. Pilih `CT100` → `Backup`.
2. Pilih storage (hourly / daily / weekly) di kanan atas.
3. Klik file backup → **Restore**.
4. Centang **Start after restore** bila perlu → **Restore**.

### B. Restore lewat CLI

```bash
# Hentikan CT lama jika masih ada
pct stop 100

# Restore (timpa CT100)
pct restore 100 /backup/daily/dump/vzdump-lxc-100-2026_12_04-21_00_10.tar.zst \
  --storage local-lvm --force

pct start 100
```

### C. Restore dari Google Drive (jika lokal hilang)

```bash
mkdir -p /backup/daily/dump
rclone copy gdrive:proxmox-backup/daily /backup/daily/dump -P

pct restore 100 /backup/daily/dump/<nama-file>.tar.zst --storage local-lvm --force
```

> ✅ Lakukan **uji restore** secara berkala (misalnya restore ke ID lain seperti `pct restore 999 ...`). Backup yang belum pernah diuji restore belum bisa dianggap aman.

---

## 🛠️ Troubleshooting

| Masalah | Penyebab / Solusi |
|---|---|
| `can't lock file ... got timeout` | Dua job berjalan bersamaan di CT100. Pindahkan jadwal hourly ke `*:30`. |
| Folder `dump` belum ada | Jalankan backup job sekali (**Run now**). |
| `rclone: directory not found` | Cek path remote dengan `rclone lsd gdrive:`; gunakan `root_folder_id` untuk shared folder. |
| Token Google kedaluwarsa | Jalankan `rclone config reconnect gdrive:` lalu ulangi autorisasi dari PC. |
| Quota Drive penuh | Kurangi retensi, atau hapus file lama dengan `rclone delete --min-age`. |
| Upload lambat | Naikkan `--transfers` atau gunakan `--bwlimit` untuk membatasi bandwidth. |
| Cron tidak jalan | Cek `systemctl status cron` dan log `grep CRON /var/log/syslog`. |
| Disk lokal penuh | Cek `df -h /backup`; kecilkan retensi atau perbesar virtual disk di VMware. |

---

## 🚀 Upload Tutorial Ini ke GitHub

Struktur repository:

```
proxmox-ct100-backup/
├── README.md
├── images/
│   ├── 01-backup-jobs.png
│   ├── 02-ct100-backup-list.png
│   └── 03-google-drive-folder.png
└── scripts/
    └── rclone-backup.sh
```

Langkah upload:

```bash
mkdir proxmox-ct100-backup && cd proxmox-ct100-backup
# letakkan README.md, folder images/, dan scripts/ di sini

git init
git add .
git commit -m "docs: tutorial backup 3 tier CT100 Proxmox + rclone Google Drive"
git branch -M main
git remote add origin https://github.com/<username>/proxmox-ct100-backup.git
git push -u origin main
```

> 🔒 **PENTING:** Jangan pernah meng-upload file `~/.config/rclone/rclone.conf` ke GitHub karena berisi token akses Google Drive Anda. Samarkan juga IP internal atau informasi sensitif lain di screenshot sebelum dipublikasikan.

Contoh `.gitignore`:

```gitignore
rclone.conf
*.tar.zst
*.log
```

---

## 📚 Referensi

- [Dokumentasi Proxmox VE – Backup and Restore](https://pve.proxmox.com/wiki/Backup_and_Restore)
- [Dokumentasi Rclone – Google Drive](https://rclone.org/drive/)
- [Rclone Sync](https://rclone.org/commands/rclone_sync/)

---

⭐ Jika tutorial ini membantu, jangan lupa beri **star** pada repository ini!
