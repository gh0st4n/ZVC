# Void Packaging untuk zvc

Folder ini isinya template `xbps-src`, dipakai buat build `zvc` jadi paket
XBPS asli (`.xbps`), bukan cuma copy manual pakai `install.sh`.

## Struktur

```
template/
└── zvc/
    └── template
```

Struktur ini sengaja dibuat sama persis kayak struktur repo resmi
`void-packages`, biar tinggal drop-in.

## Cara pakai

1. Clone `void-packages` (kalau belum ada):

   ```sh
   git clone --depth=1 https://github.com/void-linux/void-packages.git
   cd void-packages
   ./xbps-src binary-bootstrap
   ```

2. Copy template ini ke dalam `void-packages`:

   ```sh
   cp -r /path/ke/zvc/template/zvc srcpkgs/zvc
   ```

3. Hitung checksum asli tarball release, ganti `checksum=SKIP` di template
   dengan hash sebenarnya:

   ```sh
   ./xbps-src fetch zvc
   ./xbps-src update-checksums zvc
   ```

4. Build paketnya:

   ```sh
   ./xbps-src pkg zvc
   ```

5. Install hasil buildnya:

   ```sh
   sudo xbps-install --repository=hostdir/binpkgs zvc
   ```

## Kenapa `build_style` dikosongkan

`zvc` cuma kumpulan shell script, tidak ada proses kompilasi. `do_install()`
di template menangani semuanya secara manual pakai helper `xbps-src`:

- `vbin` - install file jadi executable ke `usr/bin`
- `vinstall <file> <mode> <tujuan>` - install file dengan permission spesifik
- `vmkdir` - buat direktori tujuan
- `vdoc` - install dokumentasi ke `usr/share/doc/zvc/`

Sengaja tidak pakai `build_style=meta`, karena `meta` di `xbps-src` khusus
buat metapackage kosong (paket yang cuma isinya dependency ke paket lain,
tanpa file sendiri) dan akan **error** kalau `do_install` menghasilkan file.

## Update versi

Setiap ada rilis baru, di file `template`:

1. Update `version=`
2. Reset `revision=1`
3. Update `checksum` pakai `./xbps-src update-checksums zvc`

Kalau cuma perbaikan packaging tanpa ganti source code (misal ubah
`do_install`), cukup naikkan `revision` (`revision=2`, dst), jangan ubah
`version`.
