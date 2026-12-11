#!/bin/sh
# ylo-provision.sh — konfigurasi site untuk image ylo-wrt (OpenWrt 24.10 + kernel flippy).
# Jalankan SEKALI sesudah flash: ubah blok KONFIG lalu `sh /root/ylo-provision.sh`.
# Idempoten: aman dijalankan ulang. Tidak menyentuh kartu/partisi bila sudah benar.
set -u

# ============================ KONFIG (ubah per site) ============================
LAN_IP="192.168.82.254"          # gateway br-lan. JANGAN memakai IP yang sudah ada di site
LAN_MASK="255.255.255.0"
SITE_HOSTNAME="ylo-wrt"
LAN_GW="192.168.82.1"            # gateway uplink di LAN kantor; kosong = tanpa default route
LAN_DNS="192.168.82.1"           # DNS yang dipakai box sendiri (bukan klien)
DHCP_SERVER="0"                  # 1 = DHCP server lan nyala (pool .201-.210), 0 = mati
SNMP_LOC="JKT"
SNMP_CONTACT="YLO"                 # konvensi perangkat jaringan/CPE PEI
SNMP_DESCR_EXTRA=""                # opsional, mis. "image ylo"; kosong = rilis OpenWrt saja

UPLINK_ENABLE="0"                  # 1 = pasang STA Wi-Fi ke UPLINK_SSID; 0 = tanpa uplink Wi-Fi
UPLINK_SSID="Yaibna_5G"
UPLINK_PSK="ISI_SANDI"
UPLINK_BSSID="B4:14:E6:8B:31:71"  # kosongkan bila tidak mau dikunci
UPLINK_IP="192.168.100.236"       # IP statis di subnet AP uplink
UPLINK_GW="192.168.100.1"
UPLINK_METRIC="60"

SQM_DOWN="8000"                   # Kbps, ±90% kapasitas terukur
SQM_UP="7000"

AGH_UPSTREAM=""                   # satu URL DoH (cara lama); kosong = ikuti AGH_UPSTREAMS
AGH_UPSTREAMS="https://doh.opendns.com/dns-query https://dns.adguard-dns.com/dns-query https://dns.quad9.net/dns-query https://dns.google/dns-query https://cloudflare-dns.com/dns-query"
AGH_BOOTSTRAP="9.9.9.9 1.1.1.1 8.8.8.8"   # DNS polos untuk me-resolve nama host DoH
AGH_CHAIN_DNSMASQ="1"             # 1 = dnsmasq:53 meneruskan ke AGH:5353
TS_AUTHKEY=""                     # kosongkan bila Tailscale diaktifkan nanti dari CLI
# ================================================================================

log() { echo "[provision] $*"; }
die() { echo "[provision] GAGAL: $*" >&2; exit 1; }
need() { [ -n "$(eval echo \"\$$1\")" ] || die "variabel $1 kosong"; }

if [ "$UPLINK_ENABLE" = "1" ]; then
	[ "$UPLINK_PSK" = "ISI_SANDI" ] && die "UPLINK_PSK belum diisi"
fi

# ---------- 1. partisi rootfs: penuhi seluruh kartu ----------
SRC=$(findmnt -n -o SOURCE /)
DEV=$(echo "$SRC" | sed 's/p[0-9]*$//')
if [ -b "$DEV" ]; then
	cur_end=$(parted -s "$DEV" unit s print 2>/dev/null | awk '/^ 2:/{print $3}' | tr -d 's')
	disk_end=$(parted -s "$DEV" unit s print 2>/dev/null | awk '/^Disk \/|^Disk \/dev/{print $3}' | tr -d 's')
	if [ -n "$cur_end" ] && [ -n "$disk_end" ] && [ "$cur_end" -lt $((disk_end - 2048)) ]; then
		log "memperluas p2: $cur_end -> ujung kartu"
		parted ---pretend-input-tty "$DEV" resizepart 2 100% <<-EOF >/dev/null 2>&1
		Yes
		EOF
		resize2fs "$SRC" >/dev/null 2>&1 || true
		btrfs filesystem resize max / >/dev/null 2>&1 || true
	else
		log "partisi sudah memenuhi kartu"
	fi
else
	log "perangkat root bukan block device, langkah partisi dilewati"
fi

# ---------- 2. hostname + LAN ----------
uci set system.@system[0].hostname="$SITE_HOSTNAME"
uci set network.lan.ipaddr="$LAN_IP"
uci set network.lan.netmask="$LAN_MASK"
uci -q delete network.lan.ip6assign
uci -q delete network.globals.ula_prefix
if [ -n "$LAN_GW" ]; then
	uci set network.lan.gateway="$LAN_GW"
	uci -q delete network.lan.dns
	uci add_list network.lan.dns="$LAN_DNS"
	uci -q delete dhcp.@dnsmasq[0].server
	uci add_list dhcp.@dnsmasq[0].server="$LAN_DNS"
fi
if [ "$DHCP_SERVER" = "1" ]; then
	uci -q delete dhcp.lan.ignore
	log "DHCP server lan NYALA (pool .201-.210)"
else
	uci set dhcp.lan.ignore='1'
	log "DHCP server lan MATI (klien dilayani router site)"
fi
uci -q set snmpd.@system[0].sysLocation="$SNMP_LOC"
uci -q set snmpd.@system[0].sysContact="$SNMP_CONTACT"
uci -q set snmpd.@system[0].sysName="$SITE_HOSTNAME"
# sysDescr WAJIB memuat kata "OpenWrt": tanpa itu net-snmp menjawab deskripsi kernel
# (Linux <host> 6.6.x-flippy-<n>+ ...) dan Observium mencatat box sebagai OS "linux" generik
# (ikon tanda tanya) walau polling sehat. Sufiks kernel flippy mematahkan regex deteksi cadangan.
LAN_SUB="$(echo "$LAN_IP" | awk -F. '{printf "%s.%s.%s.0/24", $1, $2, $3}')"
OW_REL="$(. /etc/openwrt_release 2>/dev/null; echo "${DISTRIB_RELEASE:-unknown}")"
uci -q set snmpd.@system[0].sysDescr="$SITE_HOSTNAME - OpenWrt $OW_REL${SNMP_DESCR_EXTRA:+ ($SNMP_DESCR_EXTRA)} - LAN $LAN_SUB"
log "LAN $LAN_IP/24, hostname $SITE_HOSTNAME, gw ${LAN_GW:--}"

# ---------- 3. IPv6 mati, lo tetap hidup ----------
{
	echo 'net.ipv6.conf.default.disable_ipv6 = 1'
	for i in /sys/class/net/*; do
		n=$(basename "$i")
		case "$n" in lo|tailscale0) continue;; esac
		echo "net.ipv6.conf.$n.disable_ipv6 = 1"
	done
} > /etc/sysctl.d/99-no-ipv6.conf
sysctl -qw net.ipv6.conf.default.disable_ipv6=1 2>/dev/null
for i in /sys/class/net/*; do
	n=$(basename "$i")
	case "$n" in lo|tailscale0) continue;; esac
	sysctl -qw net.ipv6.conf."$n".disable_ipv6=1 2>/dev/null
done
uci set dhcp.@dnsmasq[0].filter_aaaa='1'
uci set dhcp.lan.dhcpv6='disabled'
uci set dhcp.lan.ra='disabled'
log "IPv6 dimatikan kecuali lo/tailscale0"

if [ "$UPLINK_ENABLE" = "1" ]; then
# ---------- 4. uplink Wi-Fi (STA) ----------
modprobe rtl8xxxu 2>/dev/null
modprobe rtw88_8822bu 2>/dev/null
sleep 3

# cari phy dongle USB (bukan radio SDIO internal) untuk mengambil MAC-nya
PHY=""; MAC=""
for p in /sys/class/ieee80211/*; do
	drv=$(basename "$(readlink -f "$p/device/driver" 2>/dev/null)" 2>/dev/null)
	case "$drv" in rtl8xxxu|rtw88_8822bu) PHY=$(basename "$p"); MAC=$(cat "$p/macaddress" 2>/dev/null);; esac
	[ -n "$MAC" ] && break
done
[ -n "$PHY" ] || die "dongle Wi-Fi USB tidak terdeteksi (cek lsusb / dmesg)"
log "dongle: $PHY mac $MAC"

uci -q delete wireless.yaibna 2>/dev/null
uci -q delete wireless.yaibna_sta 2>/dev/null
uci set wireless.yaibna=wifi-device
uci set wireless.yaibna.type='mac80211'
uci set wireless.yaibna.path=$(readlink -f "/sys/class/ieee80211/$PHY/device" | sed 's#^/sys/devices/##')
uci set wireless.yaibna.band='2g'
uci set wireless.yaibna.channel='6'
uci set wireless.yaibna.htmode='HT20'
uci set wireless.yaibna.country='SG'
uci set wireless.yaibna.disabled='0'
uci set wireless.yaibna.macaddr="$MAC"

uci set wireless.yaibna_sta=wifi-iface
uci set wireless.yaibna_sta.device='yaibna'
uci set wireless.yaibna_sta.mode='sta'
uci set wireless.yaibna_sta.ssid="$UPLINK_SSID"
[ -n "$UPLINK_BSSID" ] && uci set wireless.yaibna_sta.bssid="$UPLINK_BSSID"
uci set wireless.yaibna_sta.encryption='psk2'
uci set wireless.yaibna_sta.key="$UPLINK_PSK"
uci set wireless.yaibna_sta.network='wanwifi'
uci set wireless.yaibna_sta.ifname='wsta0'
uci set wireless.yaibna_sta.disabled='0'

uci set network.wanwifi=interface
uci set network.wanwifi.proto='static'
uci set network.wanwifi.device='wsta0'
uci set network.wanwifi.ipaddr="$UPLINK_IP"
uci set network.wanwifi.netmask='255.255.255.0'
uci set network.wanwifi.gateway="$UPLINK_GW"
uci set network.wanwifi.metric="$UPLINK_METRIC"
uci -q delete network.wanwifi.dns
uci add_list network.wanwifi.dns="$UPLINK_GW"

# zona wan: masukkan uplink
uci -q delete firewall.wanwifi
uci set firewall.wanwifi=zone
uci set firewall.wanwifi.name='wanwifi'
uci set firewall.wanwifi.input='REJECT'
uci set firewall.wanwifi.output='ACCEPT'
uci set firewall.wanwifi.forward='REJECT'
uci set firewall.wanwifi.masq='1'
uci set firewall.wanwifi.mtu_fix='1'
uci add_list firewall.wanwifi.network='wanwifi'
log "uplink $UPLINK_SSID → $UPLINK_IP"

# ---------- 5. SQM cake pada netdev uplink ----------
uci -q delete sqm.wanwifi
uci set sqm.wanwifi=queue
uci set sqm.wanwifi.enabled='1'
uci set sqm.wanwifi.interface='wsta0'
uci set sqm.wanwifi.download="$SQM_DOWN"
uci set sqm.wanwifi.upload="$SQM_UP"
uci set sqm.wanwifi.qdisc='cake'
uci set sqm.wanwifi.script='piece_of_cake.qos'
uci set sqm.wanwifi.linklayer='none'
uci set sqm.wanwifi.ingress_ecn='ECN'
uci set sqm.wanwifi.egress_ecn='ECN'
log "SQM cake ${SQM_DOWN}/${SQM_UP} kbit pada wsta0"
fi   # akhir blok uplink

# ---------- 6. AdGuard sebagai resolver site ----------
if [ -f /etc/adguardhome.yaml ]; then
	awk -v ip="$LAN_IP" -v up="$AGH_UPSTREAM" '
		/^[[:space:]]+bind_hosts:/ {inb=1; print; print "    - " ip; print "    - 127.0.0.1"; next}
		inb && /^[[:space:]]+- / {next}
		inb && !/^[[:space:]]+- / {inb=0}
		/^[[:space:]]+upstream_dns:/ && up!="" {inu=1; print; print "    - " up; next}
		inu && /^[[:space:]]+- / {next}
		inu && !/^[[:space:]]+- / {inu=0}
		{print}
	' /etc/adguardhome.yaml > /etc/adguardhome.yaml.new && mv /etc/adguardhome.yaml.new /etc/adguardhome.yaml
	/etc/init.d/adguardhome restart >/dev/null 2>&1
	sleep 3
	if [ -n "$AGH_UPSTREAMS" ]; then
		awk -v ups="$AGH_UPSTREAMS" -v boot="$AGH_BOOTSTRAP" '
			function emit(list,   n, a, i) { n = split(list, a, " "); for (i = 1; i <= n; i++) print "    - " a[i] }
			/^  upstream_dns:/  { print; emit(ups);  skip = 1; next }
			/^  bootstrap_dns:/ { print; emit(boot); skip = 1; next }
			skip && /^    - /   { next }
			{ skip = 0; print }
		' /etc/adguardhome.yaml > /etc/adguardhome.yaml.new && mv /etc/adguardhome.yaml.new /etc/adguardhome.yaml
		/etc/init.d/adguardhome restart >/dev/null 2>&1
		sleep 4
		log "AGH upstream DoH (parallel): $(echo $AGH_UPSTREAMS | wc -w) entri"
	fi
	if [ "$AGH_CHAIN_DNSMASQ" = "1" ]; then
		uci -q delete dhcp.@dnsmasq[0].server
		uci add_list dhcp.@dnsmasq[0].server="127.0.0.1#5353"
		uci set dhcp.@dnsmasq[0].noresolv="1"
		log "rantai dnsmasq:53 -> AGH:5353"
	fi
else
	log "PERINGATAN: /etc/adguardhome.yaml tidak ada, dnsmasq dibiarkan di :53"
fi
uci -q delete dhcp.lan.dhcp_option
uci add_list dhcp.lan.dhcp_option="6,$LAN_IP"

# ---------- 7. vnstat ----------
uci -q delete vnstat
uci set vnstat.lan=vnstat
uci add_list vnstat.lan.interface='br-lan'
[ "$UPLINK_ENABLE" = "1" ] && uci add_list vnstat.lan.interface='wsta0'

# ---------- 8. layanan yang harus mati ----------
/etc/init.d/modemmanager disable >/dev/null 2>&1
/etc/init.d/modemmanager stop >/dev/null 2>&1
uci set openclash.config.enable='0' 2>/dev/null || true
/etc/init.d/openclash disable >/dev/null 2>&1
/etc/init.d/openclash stop >/dev/null 2>&1
uci set openclash.config.dnsmasq_server='127.0.0.1#53' 2>/dev/null || true
uci set openclash.config.dnsmasq_noresolv='1' 2>/dev/null || true
log "ModemManager dan OpenClash dimatikan (aktifkan hanya bila dipakai)"

# ---------- 9. modul 8189fs: dipasang, tidak dimuat otomatis ----------
if [ -f /root/8189fs.ko ] && [ ! -f "/lib/modules/$(uname -r)/8189fs.ko" ]; then
	K="/lib/modules/$(uname -r)"
	mkdir -p "$K/kernel/drivers/net/wireless/realtek/rtl8189fs"
	cp /root/8189fs.ko "$K/kernel/drivers/net/wireless/realtek/rtl8189fs/"
	depmod -a 2>/dev/null
	log "modul 8189fs dipasang (tidak di-autoload; aktifkan: modprobe 8189fs && wifi config)"
fi

# ---------- 10. terapkan ----------
uci commit
/etc/init.d/network reload >/dev/null 2>&1
wifi reload >/dev/null 2>&1
/etc/init.d/firewall reload >/dev/null 2>&1
/etc/init.d/dnsmasq restart >/dev/null 2>&1
/etc/init.d/sqm restart >/dev/null 2>&1
/etc/init.d/vnstat restart >/dev/null 2>&1

if [ -n "$TS_AUTHKEY" ]; then
	tailscale up --authkey "$TS_AUTHKEY" --hostname="$SITE_HOSTNAME" --accept-dns=false >/dev/null 2>&1 &&
		log "Tailscale aktif" || log "PERINGATAN: tailscale up gagal, ulangi manual"
fi

sleep 10
# ---------- 11. ringkasan ----------
echo "==== RINGKASAN ===="
ip -br addr
echo "-- rute:"; ip route
echo "-- country:"; iw reg get 2>/dev/null | head -2
echo "-- qdisc:"; tc qdisc show dev wsta0 2>/dev/null | head -3
echo "-- dns:"; nslookup example.org 127.0.0.1 2>&1 | tail -3
echo "-- modem:"; mmcli -L 2>&1 | head -2
echo "-- tailscale:"; tailscale status 2>&1 | head -2
echo "-- partisi:"; df -h /
echo "==================="
log "selesai. Uji: ping gateway uplink, buka LuCI, cek Observium/SNMP"
