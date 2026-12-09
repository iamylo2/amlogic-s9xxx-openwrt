# Indikator LED panel HG680P (S905X / p212)

Dokumen ini mencatat indikator tiga lampu panel depan HG680P yang dipasang lewat
overlay image, beserta alasan teknisnya. Hasil ini dari pengujian langsung di
`ylo-wrt-jkt` (OpenWrt 24.10.8, kernel 6.6 x, dongle RTL8852AU) pada 9 Desember 2026.

## Berkas yang ditambahkan

| Berkas | Isi |
|---|---|
| `make-openwrt/openwrt-files/common-files/usr/bin/led-inet` | pengendali tiga lampu, loop adaptif |
| `make-openwrt/openwrt-files/common-files/etc/init.d/led-inet` | service procd (`START=99`, respawn) |
| `make-openwrt/openwrt-files/common-files/etc/uci-defaults/99-led-inet` | `enable` + `start` saat first boot |

## Peta GPIO

DTB `meson-gxl-s905x-p212.dtb` tidak memuat node `gpio-leds`, jadi `/sys/class/leds`
kosong dan lampu panel hanya bisa digerakkan lewat GPIO sysfs. Pemetaan hasil uji
satu pin per langkah:

| Lampu | GPIO | Warna |
|---|---|---|
| kiri | 547 hijau / 548 merah | dua warna (nyala bersamaan tampak orange) |
| tengah | 518 | merah saja |
| kanan | 521 hijau / 517 merah | dua warna |

Pin 522 di bank `aobus` menolak ditulis (`Operation not permitted`, arah tetap input).
Bank `periphs` 603-606 sudah diuji dan tidak menyentuh lampu mana pun.

## Perilaku empat keadaan

| Keadaan | Kiri | Tengah | Kanan |
|---|---|---|---|
| Linux gagal boot (bawaan bootloader) | hijau **diam** | mati | merah |
| Linux jalan, internet belum ada | hijau **berkedip** | ikut link | merah |
| Normal, internet ada | hijau berkedip | nyala (link) | hijau |
| Kabel LAN lepas | hijau berkedip | mati | merah |

Heartbeat di lampu kiri adalah pembeda utama: warna bawaannya hijau diam, sehingga
"hijau berkedip" langsung berarti sistem hidup.

## Parameter pengecekan

- Internet: tiga target `1.1.1.1`, `8.8.8.8`, `9.9.9.9`, masing-masing 2 paket
  (`-c2`) dengan timeout 1 detik per paket (`-W1`), berhenti di target pertama yang
  menjawab, jeda antar siklus 3 detik.
- Terukur pada perangkat: satu putaran **2 detik** saat online (hanya target pertama
  disentuh), **6 detik** saat putus (ketiga target). Trafik normal sekitar
  24 paket/menit (~140 KB/jam).
- Link eth0: membaca `/sys/class/net/eth0/carrier`, diperiksa setiap iterasi loop.
- Pengecekan internet berjalan di subshell terpisah dan menulis flag ke
  `/tmp/led-inet.ok`, supaya ping yang lambat tidak membekukan heartbeat.
- GPIO hanya ditulis bila nilainya berubah, sehingga loop cepat tidak membebani sysfs.

## Prasyarat resolusi 0.2 detik

`config/openwrt_main/config` sudah memuat:

```
CONFIG_BUSYBOX_DEFAULT_SLEEP=y
CONFIG_BUSYBOX_DEFAULT_FEATURE_FANCY_SLEEP=y
```

Dengan fitur itu busybox menerima `sleep 0.2`, sehingga heartbeat menjadi padam
0,2 detik tiap 3 detik dan pemeriksaan link berjalan 5 kali per detik. Skrip
mendeteksi sendiri: bila `sleep 0.2` gagal (image lama tanpa FANCY_SLEEP), loop
turun ke 1 detik dan heartbeat menjadi padam 1 detik tiap 3 detik, tanpa error.
Karena itu tidak perlu paket tambahan seperti `coreutils-sleep`, yang juga tidak
tersedia di feed yang dipakai image ini.

## Pengaman lintas board

`led-inet` hanya berjalan bila `/proc/device-tree/compatible` memuat
`amlogic,p212`. Di board lain (rockchip, allwinner, atau amlogic tipe lain) nomor
GPIO berbeda, sehingga skrip keluar lebih awal dan mencatat alasannya ke syslog.
Ini penting karena `common-files` dipakai semua image.

## Verifikasi setelah flash

```sh
# service aktif dan hanya dua proses (utama + pengecek internet)
ps w | grep "[u]sr/bin/led-inet"

# keadaan normal: kiri berkedip, tengah menyala, kanan hijau
for p in 547 518 521 517; do printf "%s=%s " $p $(cat /sys/class/gpio/gpio$p/value); done

# uji tanpa internet: target diarahkan ke TEST-NET
sed 's/1\.1\.1\.1 8\.8\.8\.8 9\.9\.9\.9/192.0.2.1 192.0.2.2 192.0.2.3/' \
    /usr/bin/led-inet > /tmp/led-off && sh /tmp/led-off
```

## Batasan

Kalau Linux hang setelah skrip berjalan, lampu tertinggal di keadaan terakhir dan
tidak kembali ke bawaan, karena indikator digerakkan CPU yang sama. Procd
menghidupkan ulang skrip yang mati dalam ±5 detik, tetapi kernel hang tidak
terdeteksi oleh indikator ini.
