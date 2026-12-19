# ZVC - Zig Version Control

[![test](https://github.com/gh0st4n/ZVC/actions/workflows/test.yml/badge.svg)](https://github.com/gh0st4n/ZVC/actions/workflows/test.yml)

Tool sederhana untuk menginstall, mengelola, dan menggunakan berbagai versi Zig di sistem Linux dan macOS. Dibuat murni menggunakan POSIX `sh` - tanpa dependency tambahan selain `curl` atau `wget`, `tar`, dan `xz`. Setiap unduhan **diverifikasi SHA-256** dari index resmi ziglang.org sebelum dipasang.

```sh
sudo zvc -i 0.16.0
sudo zvc -s 0.16.0
zig version
```

## Fitur

- Install beberapa versi Zig secara bersamaan
- Deteksi arsitektur dan OS otomatis (termasuk `arm64` di macOS)
- **Verifikasi SHA-256** unduhan terhadap `index.json` ziglang.org
- **Instalasi atomik**: diunduh dan diekstrak di folder sementara, baru dipindahkan. Gagal di tengah jalan tidak meninggalkan folder setengah jadi
- URL unduhan diambil dari `index.json`, jadi nama tarball versi lama (`zig-linux-x86_64-0.13.0`) maupun baru (`zig-x86_64-linux-0.16.0`) sama-sama benar
- Support binary, source code, dan bootstrap tarball
- Support versi nightly (master)
- Set versi default sistem
- Gunakan versi tertentu secara sementara (per-session)
- Remove per-versi, per-variant, atau semua sekaligus (pencocokan versi **persis**)
- Alias `latest` / `stable`: install atau set rilis stabil terbaru tanpa mengetik nomor versinya
- **Pin versi per proyek**: baca `.zigversion` (atau `minimum_zig_version` di `build.zig.zon`) dari folder proyek
- **Installer satu baris** (`curl ... | sudo sh`) yang memverifikasi `zvc.sh` dengan SHA-256 yang di-pin per rilis
- Bisa dipakai tanpa `sudo` lewat `ZVC_ROOT` dan `ZVC_BIN_DIR`
- Input divalidasi (versi/arch tidak boleh berisi `/`, `..`, atau karakter shell)
- Tidak memerlukan Rust, Python, Node.js, atau runtime lainnya

## Dependency

| Dependency | Keterangan |
|----------------------------------------|---------------------------------------------------------|
| `sh`                                   | POSIX sh (dash, bash, busybox sh, dll)                  |
| `curl` atau `wget`                     | Salah satu wajib tersedia                               |
| `tar` dan `xz`                         | Untuk ekstraksi (di macOS `tar` sudah bisa baca `.xz`)  |
| `sha256sum` / `shasum` / `sha256` / `openssl` | Salah satu, untuk verifikasi unduhan             |
| `awk`, `sort`, `mktemp`, `cut`, `tr`   | Utilitas POSIX standar (sudah ada di BusyBox juga)      |

## Instalasi

### Satu baris (curl / wget)

```sh
curl -fsSL https://raw.githubusercontent.com/gh0st4n/ZVC/main/install.sh | sudo sh
```

```sh
wget -qO- https://raw.githubusercontent.com/gh0st4n/ZVC/main/install.sh | sudo sh
```

- URL harus memakai `raw.githubusercontent.com` dan nama branch (`main`) atau tag (misal `v1.1`).
- Script-nya POSIX `sh`, jadi pakai `| sudo sh` (bukan `| bash`). Tanpa `sudo`, jalankan sebagai root: `| sh`.
- Installer **tidak pernah** memakai `zvc.sh` dari folder tempat lo berada. Ia mengunduh `zvc.sh` dari tag rilis yang di-pin di dalam `install.sh`, lalu mencocokkan SHA-256-nya dengan nilai yang tertanam. Kalau tidak cocok, tidak ada yang dipasang.
- Pipe langsung ke shell berarti lo menjalankan kode dari internet. Kalau mau baca dulu:

  ```sh
  curl -fsSL https://raw.githubusercontent.com/gh0st4n/ZVC/main/install.sh -o install.sh
  less install.sh
  sudo sh install.sh
  ```

Opsi lewat environment variable (letakkan setelah `sudo env`):

```sh
curl -fsSL https://raw.githubusercontent.com/gh0st4n/ZVC/v1.1/install.sh | sudo env ZVC_BIN=/usr/bin/zvc sh
```

| Variable       | Fungsi                                                                              |
|----------------|-------------------------------------------------------------------------------------|
| `ZVC_REF`      | Tag/branch sumber `zvc.sh` (default: tag rilis yang di-pin). `main` **tidak diverifikasi** |
| `ZVC_SHA256`   | SHA-256 yang diharapkan untuk `zvc.sh` (menggantikan nilai yang di-pin)             |
| `ZVC_BIN`      | Lokasi perintah `zvc` (default `/usr/local/bin/zvc`)                                |
| `ZVC_ROOT`     | Lokasi versi Zig (default `/opt/zvc`)                                               |

### Dari clone

```sh
git clone https://github.com/gh0st4n/ZVC
cd ZVC
sudo sh install.sh
```

`install.sh` hanya memasang dependency yang benar-benar belum ada, dan bisa dijalankan dari direktori mana saja.

Verifikasi:

```sh
zvc -v
```

### Uninstall

```sh
curl -fsSL https://raw.githubusercontent.com/gh0st4n/ZVC/main/uninstall.sh | sudo sh
```

```sh
wget -qO- https://raw.githubusercontent.com/gh0st4n/ZVC/main/uninstall.sh | sudo sh
```

Konfirmasi ditanyakan lewat terminal (`/dev/tty`). Tanpa konfirmasi, atau kalau tidak ada terminal: `... | sudo sh -s -- -y`. Dari clone:

```sh
sudo sh uninstall.sh            # tanya konfirmasi dulu
sudo sh uninstall.sh -y         # tanpa konfirmasi
sudo sh uninstall.sh --keep-zig # hapus perintah zvc saja, versi Zig tetap disimpan
```

`uninstall.sh` hanya menghapus yang dibuat ZVC (`zig-*` di `/opt/zvc` dan symlink `zig` milik ZVC). File lain di folder itu dan symlink `zig` dari sumber lain tidak disentuh.

### Tanpa sudo (per-user)

```sh
export ZVC_ROOT="$HOME/.local/share/zvc"
export ZVC_BIN_DIR="$HOME/.local/bin"      # pastikan ada di PATH
sh install.sh                              # atau: ZVC_BIN=$HOME/.local/bin/zvc sh install.sh
zvc -i 0.16.0 && zvc -s 0.16.0
```

## Penggunaan

### Install Zig

Install versi stabil - arch terdeteksi otomatis:

```sh
sudo zvc -i 0.16.0
```

Tentukan arch secara manual:

```sh
sudo zvc -i 0.16.0 aarch64
```

Install source code atau bootstrap:

```sh
sudo zvc -i 0.16.0 source
sudo zvc -i 0.16.0 bootstrap
```

Install versi nightly (master):

```sh
sudo zvc -i master
sudo zvc -i master source
sudo zvc -i master bootstrap
```

Install rilis stabil terbaru (`stable` = alias `latest`):

```sh
sudo zvc -i latest
```

### Pin Versi per Proyek

Taruh file `.zigversion` (satu baris) di root proyek:

```sh
echo 0.16.0 > .zigversion
```

Lalu, dari folder mana pun di dalam proyek itu:

```sh
sudo zvc -i                  # install versi yang ada di .zigversion
zvc -u -- build              # jalankan zig versi pin itu sekali
eval "$(zvc -u)"             # aktifkan untuk terminal ini
```

ZVC mencari ke atas dari folder saat ini. Di tiap folder, `.zigversion` diutamakan; kalau tidak ada, dipakai `.minimum_zig_version` dari `build.zig.zon`. Gunakan versi rilis (`0.16.0`) atau `master`.

### Lihat Daftar Versi

Versi dan variant yang **benar-benar tersedia** di ziglang.org (dibaca dari `index.json`):

```sh
zvc -l download
```

Output:
```
  VERSION      VARIANT        PLATFORM
  ──────────────────────────────────────────────────────────────────────────────
  master       x86_64         Linux / MacOS / Windows / FreeBSD
  ──────────────────────────────────────────────────────────────────────────────
  0.16.0       source         All (Zig Source Code)
  0.16.0       bootstrap      All (Zig Bootstrap)
  0.16.0       x86_64         Linux / MacOS / Windows / FreeBSD
  ...
```

Versi yang sudah terinstall di sistem (versi default ditandai):

```sh
zvc -l system
```

Output:
```
  NAME                                         PATH
  ──────────────────────────────────────────────────────────────────────────────
  zig-x86_64-linux-0.16.0                      /opt/zvc/zig-x86_64-linux-0.16.0  (default)
  zig-source-0.16.0                            /opt/zvc/zig-source-0.16.0
```

### Set Versi Default

Menjadikan versi tertentu sebagai `zig` default di seluruh sistem (`/usr/local/bin/zig`):

```sh
sudo zvc -s 0.16.0
sudo zvc -s latest      # rilis stabil TERBARU yang terinstall
sudo zvc -s master      # build master TERBARU yang terinstall
```

Verifikasi:

```sh
zig version
```

Hapus default tanpa uninstall Zig-nya (hanya symlink buatan ZVC yang dihapus):

```sh
sudo zvc -d
```

ZVC menolak menimpa `/usr/local/bin/zig` kalau itu file biasa, dan menolak menghapus symlink yang bukan miliknya.

### Gunakan Versi Tertentu (Sementara)

Sebuah script tidak bisa mengubah `PATH` shell yang memanggilnya, jadi ada dua cara:

Jalankan Zig versi tertentu sekali saja (setelah `--` adalah argumen untuk `zig`):

```sh
zvc -u 0.16.0 -- build
zvc -u 0.16.0 -- version
zvc -u master -- build -Doptimize=ReleaseSafe
zvc -u 0.16.0 x86_64 -- build
```

Aktifkan untuk session terminal saat ini, lewat `eval`:

```sh
eval "$(zvc -u 0.16.0)"
zig version          # -> 0.16.0, hanya di terminal ini
```

Versi boleh diganti `latest` (rilis stabil terbaru yang terinstall), atau dikosongkan untuk memakai pin proyek (lihat di atas).

### Remove Zig

Hapus semua Zig yang terinstall:

```sh
sudo zvc -r all
```

Hapus semua variant dari satu versi (pencocokan **persis**: `0.16.0` tidak ikut menghapus `0.16.0-dev`, dan `0.1` tidak cocok dengan apa pun):

```sh
sudo zvc -r 0.16.0
sudo zvc -r master
sudo zvc -r source
sudo zvc -r bootstrap
```

Hapus satu variant spesifik:

```sh
sudo zvc -r 0.16.0 x86_64
sudo zvc -r 0.16.0 source
sudo zvc -r 0.16.0 bootstrap
sudo zvc -r master x86_64
```

Kalau yang dihapus adalah versi default aktif, symlink `zig` ikut dihapus.

## Environment Variable

| Variable        | Default                                       | Fungsi                              |
|-----------------|-----------------------------------------------|-------------------------------------|
| `ZVC_ROOT`      | `/opt/zvc`                                    | Lokasi semua versi Zig              |
| `ZVC_BIN_DIR`   | `/usr/local/bin`                              | Lokasi symlink `zig` default        |
| `ZVC_INDEX_URL` | `https://ziglang.org/download/index.json`     | Index unduhan (mirror/testing)      |

URL unduhan non-HTTPS ditolak.

## Struktur Direktori

```
/opt/zvc/
├── zig-x86_64-linux-0.16.0/        ← binary (x86_64, Linux, stable)
│   ├── zig
│   ├── lib/
│   └── ...
├── zig-aarch64-linux-0.16.0/       ← binary (aarch64, Linux, stable)
├── zig-source-0.16.0/              ← source code tarball
├── zig-bootstrap-0.16.0/           ← bootstrap tarball
└── zig-x86_64-linux-0.17.0-dev.956+2dca73595/  ← master/nightly
```

## Arsitektur yang Didukung

| `uname -m`                  | Target Zig    |
|-----------------------------|---------------|
| `x86_64`, `amd64`           | `x86_64`      |
| `aarch64`, `arm64`          | `aarch64`     |
| `armv7l`, `armv6l`          | `arm`         |
| `riscv64`                   | `riscv64`     |
| `i386`, `i686`              | `x86`         |
| `loongarch64`               | `loongarch64` |
| `s390x`                     | `s390x`       |

OS yang didukung oleh ZVC: Linux dan macOS. Ketersediaan build per versi/arsitektur mengikuti `index.json` ziglang.org, lihat `zvc -l download`.

## Referensi Perintah

```
sudo zvc -i, --install [<ver>|latest] [arch] Install Zig (tanpa versi: baca .zigversion)
zvc  -l, --list [download|system]            Tampilkan daftar Zig
sudo zvc -r, --remove <version|all> [arch]   Hapus Zig
zvc  -u, --use [<ver>|latest] [arch] [-- ...] Gunakan versi tertentu (sementara)
sudo zvc -s, --set <ver|latest> [arch]        Set versi default sistem
sudo zvc -d, --disable                       Hapus symlink default
zvc  -h, --help                              Tampilkan bantuan
zvc  -v, --version                           Tampilkan versi ZVC
```

## Catatan

- `source` dan `bootstrap` tidak memiliki binary `zig` - keduanya digunakan untuk membangun Zig dari source, bukan untuk development langsung
- Versi `master` ter-install dengan nama folder yang menyertakan full version string (misal: `zig-x86_64-linux-0.17.0-dev.956+2dca73595`). `-s master` dan `-u master` memilih build dengan nomor dev **tertinggi** (urutan numerik, bukan alfabet)
- Binary dari arsitektur berbeda tidak bisa dijalankan di mesin yang tidak kompatibel - ZVC akan memberikan error yang jelas
- Setelah `sudo zvc -d` atau `sudo zvc -r`, jalankan `hash -r` atau buka terminal baru untuk membersihkan cache shell
- Jika checksum tidak cocok, tidak ada yang dipasang dan ZVC menampilkan checksum yang diharapkan serta yang didapat

## Pengujian

Test suite offline (menjalankan server ziglang.org palsu di localhost, tidak menyentuh sistem):

```sh
sh tests/test.sh                 # perlu python3, curl, tar, xz, sha256sum
SH=dash sh tests/test.sh         # uji dengan shell lain: dash / bash / "busybox sh"
```

Workflow `.github/workflows/test.yml` menjalankannya di dash, bash, dan busybox sh, ditambah shellcheck dan uji end-to-end terhadap ziglang.org asli di Linux dan macOS. Pada tag `v*`, CI juga memastikan `VERSION`, `PINNED_REF`, dan `PINNED_SHA256` di `install.sh` konsisten dengan tag dan isi `zvc.sh`.

## Packaging (Void Linux)

Template `xbps-src` (`zvc/template`) dipelihara di repo GitLab T4n-Labs, bersama README packaging-nya.

## Lisensi

MIT License - bebas digunakan, dimodifikasi, dan didistribusikan.

---

<div align="center">

[@T4n-Labs](https://t4n-labs.github.io/site) · [@Gh0sT4n](https://gh0st4n.github.io/site)

</div>
