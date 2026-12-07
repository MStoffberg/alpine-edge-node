#!/bin/sh
# Remove the household edge stack, not the Alpine OS.
set -eu
umask 077
[ "$(id -u)" = 0 ] && [ -f /etc/alpine-release ] || { echo 'Run as root on Alpine.' >&2; exit 1; }
[ -t 0 ] || { echo 'Run from an interactive terminal.' >&2; exit 1; }
echo 'This removes Edge Lite, legacy Edge Dashboard, AdGuard Home, AdGuard sync and NetBird from this node.'
echo 'Service configurations, keys and data are moved to a private recovery directory.'
echo 'SSH, administrator accounts, network settings, hostname and Alpine itself are preserved.'
echo 'Use the physical console. On legacy nodes with LAN SSH still enabled, LAN SSH also works. NetBird will disconnect.'
echo 'Before continuing, change any router DHCP DNS pointing at this node to a working alternative.'
echo 'If this node uses its own AdGuard for DNS, change its resolver to a working alternative first.'
printf 'Type RESET to proceed: '
read -r answer
[ "$answer" = RESET ] || { echo 'Cancelled.'; exit 0; }
# Avoid knowingly removing the resolver used by the operating system.
if awk '$1=="nameserver" && ($2 ~ /^127\./ || $2=="::1" || $2=="0.0.0.0"){found=1} END{exit !found}' /etc/resolv.conf; then
  echo 'Local resolver detected in /etc/resolv.conf. Set a working independent resolver before resetting.' >&2
  exit 1
fi
if command -v ip >/dev/null 2>&1; then
  for address in $(ip -4 -o addr show | awk '{split($4,a,"/");print a[1]}'); do
    if awk -v address="$address" '$1=="nameserver" && $2==address{found=1} END{exit !found}' /etc/resolv.conf; then
      echo "Resolver points at this node ($address). Change it first." >&2
      exit 1
    fi
  done
fi
backup=$(mktemp -d /root/edge-reset.XXXXXX)
chmod 700 "$backup"
echo "Recovery files: $backup"
# Move files without following symlinks; retain their original paths.
save(){
  path=$1
  if [ -e "$path" ] || [ -L "$path" ]; then
    mkdir -p "$backup$(dirname "$path")"
    mv "$path" "$backup$path"
    echo "Removed $path"
  fi
}
# Stop old watchdogs first so they cannot restart stopped services.
for file in /etc/periodic/15min/edge-lite-health /etc/periodic/15min/edge-health /usr/local/sbin/edge-health; do save "$file"; done
stop(){
  service=$1
  [ -e "/etc/init.d/$service" ] || return 0
  if rc-service "$service" status >/dev/null 2>&1; then
    rc-service "$service" stop || { echo "Cannot stop $service; aborting." >&2; exit 1; }
  else
    rc-service "$service" stop >/dev/null 2>&1 || true
  fi
  rc-update del "$service" default >/dev/null 2>&1 || true
  rc-update del "$service" boot >/dev/null 2>&1 || true
}
for service in edge-silo-relay edge-lite-sync edge-lite-status edge-lite-web edge-dashboard adguardhome netbird; do stop "$service"; done
# Stop an interrupted AdGuard setup process only when its executable matches.
if [ -s /run/adguardhome-bootstrap.pid ]; then
  pid=$(cat /run/adguardhome-bootstrap.pid)
  case "$pid" in
    *[!0-9]*|'') echo 'Invalid AdGuard bootstrap PID; inspect manually.' >&2; exit 1 ;;
    *)
      if [ -e "/proc/$pid/exe" ] && [ "$(readlink -f "/proc/$pid/exe")" = /opt/adguardhome/AdGuardHome ]; then
        start-stop-daemon --stop --pidfile /run/adguardhome-bootstrap.pid --exec /opt/adguardhome/AdGuardHome --retry TERM/10/KILL/5 || exit 1
      fi ;;
  esac
  rm -f /run/adguardhome-bootstrap.pid
fi
# Refuse to move live DNS or VPN configuration if an unmanaged process remains.
for process in AdGuardHome netbird adguardhome-sync; do
  if pidof "$process" >/dev/null 2>&1; then
    echo "Process $process is still running outside the stopped services; stop it manually and retry." >&2
    exit 1
  fi
done
# Restore the SSH configuration before removing managed hardening state.
if [ -x /usr/local/sbin/edge-harden ]; then /usr/local/sbin/edge-harden disable; fi
# Remove our own firewall tables only, never flush all nftables tables.
stop edge-firewall
if command -v nft >/dev/null 2>&1 && nft list table inet edge_input >/dev/null 2>&1; then
  nft delete table inet edge_input
fi
if command -v nft >/dev/null 2>&1 && nft list table inet edge_admin_guard >/dev/null 2>&1; then nft delete table inet edge_admin_guard; fi
for path in \
  /etc/init.d/edge-silo-relay /etc/init.d/edge-lite-sync /etc/init.d/edge-lite-status /etc/init.d/edge-lite-web \
  /etc/init.d/edge-dashboard /etc/init.d/adguardhome /etc/init.d/edge-firewall \
  /etc/edge-lite /etc/edge-dashboard /etc/edge-node \
  /usr/local/sbin/edge-netbird-only /usr/local/sbin/edge-harden /usr/local/sbin/edge-lite-firewall /usr/local/sbin/edge-lite-status /usr/local/sbin/edge-lite-loop \
  /usr/local/bin/edge-dashboard /usr/local/bin/adguardhome-sync \
  /var/www/edge-lite /var/lib/edge-dashboard /var/log/edge-dashboard \
  /var/log/edge-harden.log /var/log/edge-dashboard.log /var/log/edge-dashboard-error.log /var/log/adguardhome.log \
  /etc/logrotate.d/edge-dashboard /etc/conf.d/edge-dashboard \
  /opt/adguardhome /etc/adguardhome /var/lib/adguard \
  /etc/netbird /var/lib/netbird /var/log/netbird \
  /etc/sysctl.d/90-edge-node.conf /etc/sysctl.d/91-edge-netbird.conf /etc/sysctl.d/90-edge-dashboard.conf \
  /etc/avahi/services/edge-silo.service /etc/avahi/services/edge-dashboard.service /etc/avahi/avahi-daemon.conf.d/edge-dashboard.conf \
  /root/edge-node-secrets /root/edge-node-provisioner /root/edge-lite-backups /root/setup-lite.sh; do
  save "$path"
done
# Optional package cleanup only for dedicated nodes. Preserve shared tools and SSH.
printf 'Remove NetBird, nginx and Avahi packages too (if installed)? [y/N]: '
read -r answer
case "$answer" in
  y|Y|yes|YES)
    stop avahi-daemon
    if [ -e /etc/init.d/nginx ] && rc-service nginx status >/dev/null 2>&1; then
      echo 'Another nginx service is running; leaving nginx installed.'
      candidates='netbird-openrc netbird avahi-tools avahi'
    else
      candidates='netbird-openrc netbird nginx avahi-tools avahi'
    fi
    packages=''
    for pkg in $candidates; do
      if apk info -e "$pkg" >/dev/null 2>&1 && grep -Eq "^$pkg([@<>=~].*)?$" /etc/apk/world; then packages="$packages $pkg"; fi
    done
    if [ -n "$packages" ]; then
      echo "Proposed apk removal:$packages"
      # shellcheck disable=SC2086
      apk del --simulate $packages
      printf 'Apply this package removal? [y/N]: '
      read -r confirm
      case "$confirm" in y|Y|yes|YES) apk del $packages;; esac
    fi
    ;;
esac
echo
echo 'Edge stack removed. Alpine remains installed; any disabled OpenSSH service remains disabled.'
echo "Private recovery files: $backup"
echo 'Reboot to clear active edge-specific sysctl values. Verify DNS and SSH first.'
echo 'NetBird Cloud peer registration, router DNS settings, shared packages, hostname, users, and SSH keys are not reset.'
echo 'A true factory-default Alpine state requires an original installation snapshot or reinstall.'
