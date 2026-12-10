# Catatan build image: dua jalur dan apa yang harus ikut

Repo ini punya dua jalur build, dan sebelum 9 Desember 2026 keduanya tidak membawa
isi yang sama.

| Jalur | Yang dipakai | Overlay yang dibaca |
|---|---|---|
| GitHub Actions `build-openwrt-system-image.yml` (buildroot penuh) | `config/openwrt_main/config` | `files/` di root repo |
| `config/imagebuilder/imagebuilder.sh` (Image Builder) | daftar `my_packages` | `config/imagebuilder/files` |

## Masalah yang ditemukan

1. **Buildroot tidak menyalin overlay apa pun.** `files/` di root repo tidak ada,
   sehingga rc.local, `/root/mods` (modul rtw89 8852AU + firmware), `modules.d`,
   hotplug, provisioning, dan konfigurasi default tidak ikut ke image. Semua itu
   hanya ada di `config/imagebuilder/files`.
2. **Paket capture tidak aktif.** `aircrack-ng`, `hcxdumptool`, `hcxtools`,
   `tcpdump`, dan `usbutils` semuanya masih `is not set` di
   `config/openwrt_main/config`, dan tiga yang pertama juga tidak ada di
   `my_packages`. Image hasil build tidak akan bisa menangkap M1-M4.

## Perbaikan

- Workflow buildroot sekarang memakai satu sumber overlay: bila `files/` tidak ada,
  `config/imagebuilder/files` disalin menjadi `openwrt/files`. Jadi rc.local, modul
  rtw89, firmware, hotplug, dan provisioning ikut di kedua jalur.
- `config/openwrt_main/config`: `aircrack-ng`, `hcxdumptool`, `hcxtools`, `tcpdump`,
  `usbutils` diaktifkan (`=y`).
- `config/imagebuilder/imagebuilder.sh`: `aircrack-ng hcxdumptool hcxtools`
  ditambahkan ke `my_packages` (tcpdump dan usbutils sudah ada).
- `reaver` dan `pixiewps` sengaja belum diaktifkan. Keduanya hanya berguna untuk WPS,
  dan pada target yang pernah diuji AP menutup sesi WSC dengan `EAP_FAILURE`
  sehingga tidak menghasilkan hash. Bisa dipasang kapan saja lewat opkg karena
  keduanya userspace.

## Driver RTL8852AU

Dongle D-Link 802.11ax (chip RTL8852AU, `2001:3321`) memakai driver out-of-tree
`rtw89_8852au_git`. Berkasnya ada di `config/imagebuilder/files/root/mods/`:
empat `.ko` (`rtw89_core_git`, `rtw89_8852a_git`, `rtw89_usb_git`,
`rtw89_8852au_git`) dan firmware `rtw8852a_fw-1.bin`. Karena overlay disalin
sebelum paket kernel dan linux-firmware dipasang, modul sengaja tidak ditaruh di
`/lib/modules` tetapi disalin oleh blok rtw89 di `/etc/rc.local` saat boot, lalu
`modprobe rtw89_8852au_git`. `/etc/modules.d/rtw89_8852au_git` memuat hanya modul
ujung, dependensi dimuat otomatis.

**Penting:** modul ini dikompilasi terhadap kernel `6.6.124-flippy-94+`. Bila build
berikutnya memakai versi kernel berbeda, modul harus dibangun ulang atau dongle
tidak akan terdeteksi. Untuk dongle 8822BU, image memakai modul in-tree
`rtw88_8822bu` sehingga tidak terpengaruh.

## Band 5 GHz dan country

Akar masalah "5 GHz mati" di ylo-wrt-jkt ternyata ada di repo, bukan hanya di perangkat:
overlay `make-openwrt/openwrt-files/common-files/lib/firmware/regulatory.db` memuat berkas
**cacat 4032 byte** (md5 `1355ae6a…`) yang hanya mengespor dua baris tarif, sehingga
kanal 36-144 diblokir. Perbaikannya:

- overlay diganti berkas upstream 2025.10.07: `regulatory.db` 6328 byte (md5
  `84423aa2…`) dan `regulatory.db.p7s` 1085 byte.
- `config/imagebuilder/files/etc/rc.local` menulis `wireless.radio0.country='SG'`
  (sebelumnya `ID`), dan `iw reg set SG` tetap ada di awal blok rc.local.
- `wireless-regdb` ditambahkan ke `my_packages` imagebuilder; jalur buildroot sudah
  memuat `CONFIG_PACKAGE_wireless-regdb=y`.

Country SG memberi tarif: 2400-2483 @40, 5150-5250 @80, 5250-5350 @80 DFS,
5470-5730 @160 DFS, 5725-5850 @80, 5945-6425 @320. Terukur pada RTL8852AU:
25 kanal 5 GHz tanpa satu pun `disabled`, txpower 23 dBm (36-64), 20-26 dBm (DFS),
30 dBm (149-165).

`/etc/uci-defaults/99-ylo-bootstrap` sudah mem-patch `mac80211.sh` agar memakai `iw reg set`
alih-alih biner `ipconfig` yang tidak ada, jadi regdomain ikut UCI country saat boot.

## IPerf3 server lewat LuCI (default mati)

Paket `iperf3` sudah ada di image, tetapi sebelumnya tidak ada cara menyalakannya
tanpa SSH. Sekarang ada tiga hal:

- `config/imagebuilder/files/etc/init.d/iperf3` — service procd yang menjalankan
  `iperf3 -s -p 5201`, **tidak** di-enable saat build.
- `config/imagebuilder/files/etc/config/commands` — tiga tombol di LuCI
  (menu Commands): start, stop, status.
- `luci-app-commands` ditambahkan ke `my_packages` dan `CONFIG_PACKAGE_luci-app-commands=y`
  di config buildroot.

Selama tombol start belum ditekan, port 5201 tertutup dan tidak ada proses iperf3.

## Parameter build yang benar

Kegagalan build 9 Desember 2026 berasal dari parameter, bukan dari perubahan repo:
`openwrt_kernel=6.6.y` membuat workflow mengunduh
`https://github.com/ophub/kernel/releases/download/kernel_flippy/6.6.y.tar.gz`
yang **tidak ada** (404 berulang ±10 menit lalu menyerah). Aset yang tersedia adalah
versi penuh, misalnya `6.6.124.tar.gz`. Build sukses sebelumnya memakai
`openwrt_kernel=6.6.124`. Parameter yang benar:

```
releases_branch=openwrt:24.10.8
openwrt_board=s905x
openwrt_kernel=6.6.124
auto_kernel=false
kernel_usage=flippy
builder_name=ylo
```

Angka kernel harus sama dengan vermagic modul rtw89 di `/root/mods`,
karena itu jangan memakai `6.6.y` atau `auto_kernel=true`.

## Daftar periksa setelah build

```sh
# overlay ikut
ls /root/mods /etc/rc.local && grep -c rtw89 /etc/rc.local

# paket capture
command -v aircrack-ng hcxdumptool hcxpcapngtool tcpdump lsusb

# dongle terdeteksi dan driver termuat
lsusb | grep -i "2001:3321"
lsmod | grep rtw89_8852au
iw phy | grep -c "Band 2"

# sleep pecahan untuk indikator LED
sleep 0.2 && echo "FANCY_SLEEP aktif"
```
