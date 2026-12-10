#!/bin/sh
# Migrate an installed Edge Lite node without restarting NetBird.
set -eu
umask 077
[ "$(id -u)" = 0 ] && [ -f /etc/alpine-release ] || { echo 'Run as root on Alpine.' >&2; exit 1; }
state=/etc/edge-lite
[ -s "$state/dashboard.json" ] || { echo 'Edge Lite configuration not found.' >&2; exit 1; }
status=$(netbird status | sed "s/$(printf '\033')\[[0-9;]*[[:alpha:]]//g")
printf '%s\n' "$status" | grep -Eq '^Management: Connected[[:space:]]*$' || { echo 'NetBird is not connected. No changes made.' >&2; exit 1; }
printf '%s\n' "$status" | grep -Eiq '^[[:space:]]*SSH Server:[[:space:]]*Enabled([[:space:]]|$)' || { echo 'Could not verify NetBird SSH is enabled. No changes made.' >&2; printf '%s\n' "$status" | grep -i 'SSH Server' >&2 || true; exit 1; }
ip link show wt0 >/dev/null
echo 'Keep your existing session and physical console available.'
echo 'First verify netbird ssh USER@NETBIRD_IP and doas id from your Windows PC.'
echo 'This disables OpenSSH and LAN SSH, keeps LAN AdGuard administration available, and leaves NetBird running.'
printf 'Type NETBIRD after testing: '
read -r answer </dev/tty
[ "$answer" = NETBIRD ] || { echo 'Cancelled; no changes made.'; exit 1; }
backup=$(mktemp -d /root/edge-netbird-migration.XXXXXX)
for path in /usr/local/sbin/edge-lite-firewall /etc/init.d/edge-firewall /etc/periodic/15min/edge-lite-health /usr/local/sbin/edge-harden; do
  if [ -e "$path" ]; then cp -p "$path" "$backup/$(basename "$path")"; fi
done
# Retire old OpenSSH rollback timers before they can restart sshd.
for path in "$state/hardening-pending" "$state/hardening-rolling-back"; do
  if [ -e "$path" ]; then mv "$path" "$backup/"; fi
done
rm -f /run/edge-hardening-active
cat > /usr/local/sbin/edge-harden <<'RETIRED'
#!/bin/sh
# Old timers must not re-enable OpenSSH.
case "${1:-}" in rollback|apply|disable) exit 0;; esac
echo 'OpenSSH hardening is retired; use NetBird SSH.' >&2
exit 1
RETIRED
chmod 755 /usr/local/sbin/edge-harden
install -d -m 755 /usr/local/sbin /etc/periodic/15min
cat > /usr/local/sbin/edge-lite-firewall <<'FIREWALL'
#!/bin/sh
set -eu
iface=$(ip -4 route show default | awk 'NR==1{for(i=1;i<=NF;i++)if($i=="dev"){print $(i+1);exit}}')
subnet=$(ip -4 route show dev "$iface" scope link | awk '$1 ~ /^[0-9.]+\/[0-9]+$/ {print $1;exit}')
case "$iface" in *[!a-zA-Z0-9_.-]*|'') exit 1;; esac
case "$subnet" in *[!0-9./]*|'') exit 1;; esac
lan_ports="53, 80, 3000"
# Preserve existing OpenSSH access until the owner has tested NetBird SSH.
if [ ! -e /etc/edge-lite/netbird-only ] && { [ -e /etc/init.d/sshd ] || [ -e /etc/init.d/dropbear ]; }; then
  lan_ports="22, 53, 80, 3000"
fi
if [ -s /etc/edge-lite/dashboard.json ]; then
  admin_port=$(jq -r '.adguardApi // "" | split(":") | last' /etc/edge-lite/dashboard.json)
  case "$admin_port" in
    ''|*[!0-9]*|22|53|80|3000) ;;
    *) if [ "$admin_port" -ge 1 ] && [ "$admin_port" -le 65535 ]; then
         lan_ports="$lan_ports, $admin_port"
       fi ;;
  esac
fi
# Optional Silo LAN relay (native API only).
if [ -f /etc/edge-lite/silo-relay.enabled ]; then
  case ", $lan_ports, " in *", 8090, "*) ;; *) lan_ports="$lan_ports, 8090";; esac
fi
tmp=$(mktemp /run/edge-lite-nft.XXXXXX)
trap 'rm -f "$tmp"' EXIT
if nft list table inet edge_input >/dev/null 2>&1; then echo 'delete table inet edge_input' > "$tmp"; fi
cat >> "$tmp" <<RULES
table inet edge_input {
 chain input {
  type filter hook input priority -5; policy drop;
  iifname "lo" accept
  ct state invalid drop
  iifname "wt0" accept comment "NetBird manages trusted peer access"
  ct state established,related accept
  ip protocol icmp accept
  meta l4proto ipv6-icmp accept
  iifname "$iface" udp sport 67 udp dport 68 accept
  udp dport 51820 accept
  iifname "$iface" ip saddr $subnet tcp dport { $lan_ports } accept
  iifname "$iface" ip saddr $subnet udp dport { 53, 5353 } accept
 }
}
RULES
nft -c -f "$tmp"
nft -f "$tmp"
FIREWALL
chmod 755 /usr/local/sbin/edge-lite-firewall
cat > /etc/init.d/edge-firewall <<'SERVICE'
#!/sbin/openrc-run
description="Edge node LAN/VPN host firewall"
depend(){ need net; before netbird edge-lite-web; }
start(){ ebegin "Applying edge firewall"; /usr/local/sbin/edge-lite-firewall; eend $?; }
stop(){ ebegin "Removing edge firewall"; nft delete table inet edge_input 2>/dev/null || true; eend 0; }
SERVICE
chmod 755 /etc/init.d/edge-firewall
# Apply the replacement input table atomically. Existing VPN traffic stays allowed.
touch "$state/netbird-only"
if ! /usr/local/sbin/edge-lite-firewall; then
  rm -f "$state/netbird-only"
  echo "Firewall update failed. Recovery files: $backup" >&2
  exit 1
fi
if nft list table inet edge_admin_guard >/dev/null 2>&1; then nft delete table inet edge_admin_guard; fi
touch "$state/hardened"
rc-update add edge-firewall default
rc-service edge-firewall status >/dev/null 2>&1 || rc-service edge-firewall start
cat > /etc/periodic/15min/edge-lite-health <<'HEALTH'
#!/bin/sh
# No OpenSSH watchdog: remote shell access is managed by NetBird.
for service in adguardhome netbird edge-lite-web edge-lite-status avahi-daemon; do
  rc-service "$service" status >/dev/null 2>&1 || rc-service "$service" start >/dev/null 2>&1 || logger -t edge-lite "Could not restart $service"
done
if [ -s /etc/edge-lite/sync.json ]; then
  rc-service edge-lite-sync status >/dev/null 2>&1 || rc-service edge-lite-sync start >/dev/null 2>&1 || logger -t edge-lite 'Could not restart sync'
fi
HEALTH
chmod 755 /etc/periodic/15min/edge-lite-health
# Remove all configured OpenRC runlevels for the legacy SSH servers.
for daemon in sshd dropbear; do
  [ -e "/etc/init.d/$daemon" ] || continue
  for runlevel in /etc/runlevels/*; do
    if [ -L "$runlevel/$daemon" ]; then rc-update del "$daemon" "${runlevel##*/}"; fi
  done
  if rc-service "$daemon" status >/dev/null 2>&1; then rc-service "$daemon" stop; fi
done
if ss -Hlntp | grep -Eq 'users:\(\("(sshd|dropbear)"'; then
  echo 'A legacy SSH listener remains. The LAN firewall blocks new SSH connections; inspect and stop the unmanaged listener manually.' >&2
  exit 1
fi
rc-update add netbird default
if [ -x /usr/local/sbin/edge-lite-status ]; then /usr/local/sbin/edge-lite-status || true; fi
echo 'NetBird-only administration enabled. NetBird was not restarted.'
echo "Recovery files: $backup"
echo 'Old authorized_keys are preserved but no OpenSSH server is listening.'
echo 'Test a second NetBird SSH connection and doas id before rebooting.'
