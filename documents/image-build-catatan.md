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
