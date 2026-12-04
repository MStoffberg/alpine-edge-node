#!/usr/bin/env bash
# Native Alpine household edge appliance. Run from a terminal as root.
set -Eeuo pipefail
umask 077
info(){ printf '\n[edge] %s\n' "$*"; }
fail(){ printf '[edge ERROR] %s\n' "$*" >&2; exit 1; }
ask(){ local answer; printf '%s [%s]: ' "$1" "$2" >&2; read -r answer </dev/tty; printf '%s' "${answer:-$2}"; }
secret(){ local answer; printf '%s: ' "$1" >&2; read -rs answer </dev/tty; printf '\n' >&2; printf '%s' "$answer"; }
[[ $(id -u) == 0 && -f /etc/alpine-release && $(uname -m) == x86_64 ]] || fail 'Run as root on x86_64 Alpine.'
[[ -r /dev/tty ]] || fail 'An interactive terminal is required.'
WORK=$(mktemp -d /tmp/edge-lite.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
apk add --no-cache curl ca-certificates jq iproute2 doas nftables libcap-setcap libcap-getcap bind-tools avahi avahi-tools dbus nginx
LAN_IF=$(ip -4 route show default | awk 'NR==1{for(i=1;i<=NF;i++)if($i=="dev"){print $(i+1);exit}}')
LAN_IP=$(ip -4 -o addr show dev "$LAN_IF" scope global | awk 'NR==1{split($4,a,"/");print a[1]}')
[[ -n "$LAN_IP" ]] || fail 'No LAN IPv4 address.'
HOSTNAME_SET=$(ask 'Node hostname (used for .local and system name)' "$(hostname)")
HOSTNAME_SET="${HOSTNAME_SET%.local}"
prior_alias=''
if [[ -s /etc/edge-lite/dashboard.json ]]; then prior_alias=$(jq -r '.localHost // empty' /etc/edge-lite/dashboard.json); fi
LOCAL_HOST=$(ask 'Family dashboard hostname (name or name.local)' "${prior_alias:-$HOSTNAME_SET}")
LOCAL_HOST="${LOCAL_HOST%.local}"
[[ "$LOCAL_HOST" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || fail 'Use a single lowercase hostname, such as aqilah or aqilah.local.'
prior_house=''
if [[ -s /etc/edge-lite/dashboard.json ]]; then prior_house=$(jq -r '.house // empty' /etc/edge-lite/dashboard.json); fi
HOUSE_NAME=$(ask 'House display name' "${prior_house:-Aqilahs House}")
ADMIN_USER=$(ask 'Existing NetBird SSH administrator' 'keiki')
[[ "$HOSTNAME_SET" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || fail 'Invalid hostname.'
[[ "$ADMIN_USER" =~ ^[a-z_][a-z0-9_-]{0,30}$ && "$ADMIN_USER" != root ]] || fail 'Invalid administrator.'
id "$ADMIN_USER" >/dev/null 2>&1 || fail "Create user first: adduser $ADMIN_USER"
printf 'LAN: %s (%s). Keep this SSH session open and have console access.\n' "$LAN_IP" "$LAN_IF"
info 'Installing/refreshing household services and enabling LAN/VPN firewall'
# Minimal Alpine installs may not contain these directories.
for dir in /usr/local/sbin /usr/local/bin /etc/periodic /etc/periodic/15min; do
  if [[ ! -d "$dir" ]]; then install -d -m 755 "$dir"; fi
done
install -d -m 700 /etc/edge-lite /root/edge-lite-backups
BACKUP=$(mktemp -d /root/edge-lite-backups/run.XXXXXX)
for file in /etc/hostname /etc/edge-lite /etc/edge-node /etc/edge-dashboard /etc/init.d/edge-firewall /etc/adguardhome/AdGuardHome.yaml /etc/avahi/avahi-daemon.conf; do
  if [[ -e "$file" ]]; then cp -a "$file" "$BACKUP/"; fi
done
hostname "$HOSTNAME_SET"
printf '%s\n' "$HOSTNAME_SET" > /etc/hostname
addgroup "$ADMIN_USER" wheel 2>/dev/null || true
install -d -m 755 /etc/doas.d
printf 'permit :wheel\n' > /etc/doas.d/edge.conf
chmod 600 /etc/doas.d/edge.conf
# Bootstrap the firewall without installing or starting OpenSSH.
cat > /usr/local/sbin/edge-lite-firewall <<'FIREWALL'
#!/bin/sh
set -eu
iface=$(ip -4 route show default | awk 'NR==1{for(i=1;i<=NF;i++)if($i=="dev"){print $(i+1);exit}}')
subnet=$(ip -4 route show dev "$iface" scope link | awk '$1 ~ /^[0-9.]+\/[0-9]+$/ {print $1;exit}')
case "$iface" in *[!a-zA-Z0-9_.-]*|'') exit 1;; esac
case "$subnet" in *[!0-9./]*|'') exit 1;; esac
lan_ports="53, 80"
# Preserve existing OpenSSH access until the owner has tested NetBird SSH.
if [ ! -e /etc/edge-lite/netbird-only ] && [ -e /etc/init.d/sshd ]; then
  lan_ports="22, 53, 80, 3000"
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
/usr/local/sbin/edge-lite-firewall
rc-update add edge-firewall default
rc-service edge-firewall status >/dev/null 2>&1 || rc-service edge-firewall start

# NetBird's default local resolver can claim port 53 before AdGuard starts.
# Keep its resolver on a separate port; the setting is saved in its profile.
NB_DNS_RESOLVER=127.0.0.1:5053
netbird_owns_dns53(){
  local listeners
  listeners=$(ss -Hlntup 'sport = :53' 2>/dev/null || true)
  [[ "$listeners" == *'"netbird"'* ]]
}
if command -v netbird >/dev/null && netbird_owns_dns53; then
  info 'NetBird currently owns DNS port 53.'
  printf 'Moving its resolver to %s. This may briefly reconnect NetBird.\n' "$NB_DNS_RESOLVER"
  printf 'Use a local console or LAN SSH; if connected only through NetBird, reconnect locally before proceeding.\n'
  [[ $(ask 'Safe to reconfigure NetBird now? (yes/no)' 'no') == yes ]] || fail 'DNS conflict left unchanged. Rerun locally to repair it.'
  netbird up --dns-resolver-address "$NB_DNS_RESOLVER" --allow-server-ssh --disable-ssh-auth=false --enable-ssh-root=false || fail 'Could not reconfigure NetBird DNS; existing enrolment preserved.'
  for _ in $(seq 1 20); do
    if ! netbird_owns_dns53; then break; fi
    sleep 1
  done
  if netbird_owns_dns53; then
    fail 'NetBird still holds port 53. From local console or LAN SSH, run: netbird down && netbird up --dns-resolver-address 127.0.0.1:5053 --allow-server-ssh --disable-ssh-auth=false --enable-ssh-root=false; then rerun this installer.'
  fi
fi

info 'Checking AdGuard Home executable (not just its path)'
adguard_target=/opt/adguardhome/AdGuardHome
adguard_binary_valid() {
  [ -f "$1" ] && [ -x "$1" ] || return 1
  binary_magic="$(od -An -tx1 -N4 "$1" 2>/dev/null | tr -d '[:space:]')"
  [ "$binary_magic" = 7f454c46 ]
}
if adguard_binary_valid "$adguard_target"; then
  info 'Existing AdGuard executable verified; preserving binary and settings.'
else
  info 'AdGuard binary missing or invalid. Repairing from a checksum-verified release.'
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp" "$WORK"' EXIT
  curl -fsSL --retry 3 --connect-timeout 15 --max-time 90 \
    https://api.github.com/repos/AdguardTeam/AdGuardHome/releases/latest -o "$tmp/release.json"
  url="$(jq -er '.assets[] | select(.name=="AdGuardHome_linux_amd64.tar.gz") | .browser_download_url' "$tmp/release.json")" ||
    fail 'AdGuard amd64 asset missing.'
  digest="$(jq -er '.assets[] | select(.name=="AdGuardHome_linux_amd64.tar.gz") | .digest' "$tmp/release.json")" ||
    fail 'AdGuard release SHA-256 digest missing.'
  printf '%s\n' "$digest" | grep -Eq '^sha256:[a-fA-F0-9]{64}$' ||
    fail 'AdGuard digest invalid; refusing unverified download.'
  curl -fsSL --retry 3 --connect-timeout 15 --max-time 300 "$url" -o "$tmp/adguard.tgz"
  printf '%s  %s\n' "$(printf '%s' "$digest" | cut -d: -f2)" "$tmp/adguard.tgz" |
    sha256sum -c - || fail 'AdGuard checksum failed.'
  mkdir -p "$tmp/unpack"
  tar -xzf "$tmp/adguard.tgz" -C "$tmp/unpack" ||
    fail 'AdGuard archive extraction failed.'
  # Locate the actual executable, even if the archive has nested directories.
  extracted_binary="$(find "$tmp/unpack" -type f -name AdGuardHome -print -quit)"
  [ -n "$extracted_binary" ] || fail 'No AdGuard executable found in verified archive.'
  adguard_binary_valid "$extracted_binary" ||
    fail 'Extracted AdGuard executable is not a valid ELF binary.'
  mkdir -p /opt/adguardhome
  # The old bootstrap sometimes created a *directory* named AdGuardHome.
  # Preserve any existing data instead of deleting or overwriting it.
  if [ -e "$adguard_target" ] || [ -L "$adguard_target" ]; then
    backup="$adguard_target.invalid.$(date +%Y%m%d%H%M%S)"
    [ ! -e "$backup" ] || fail "Backup path already exists: $backup"
    mv "$adguard_target" "$backup" ||
      fail 'Cannot move invalid AdGuard path aside.'
    chmod -R go-rwx "$backup" || true
    info "Preserved invalid AdGuard path at $backup"
  fi
  cp "$extracted_binary" "$adguard_target.new.$$" ||
    fail 'Cannot stage AdGuard binary.'
  chmod 755 "$adguard_target.new.$$"
  chown root:root "$adguard_target.new.$$"
  mv "$adguard_target.new.$$" "$adguard_target" ||
    fail 'Cannot install AdGuard executable.'
  adguard_binary_valid "$adguard_target" ||
    fail 'Installed AdGuard executable did not validate.'
  rm -rf "$tmp"
  trap 'rm -rf "$WORK"' EXIT
  info 'Verified AdGuard executable installed successfully.'
fi
chmod 755 /opt/adguardhome
# Alpine BusyBox adduser -S does not guarantee a same-named group.
# Explicitly create the group, including when repairing a partial installation.
if ! grep -q '^adguard:' /etc/group; then addgroup -S adguard; fi
if ! id adguard >/dev/null 2>&1; then
  adduser -S -D -H -G adguard -s /sbin/nologin adguard
else
  addgroup adguard adguard 2>/dev/null || true
fi
mkdir -p /etc/adguardhome /var/lib/adguard
chown -R adguard:adguard /etc/adguardhome /var/lib/adguard
chmod 700 /etc/adguardhome /var/lib/adguard
# Prefer the narrow CAP_NET_BIND_SERVICE permission. Some small flash
# filesystems and symlinks do not support Linux file capabilities.
adguard_binary="$(readlink -f /opt/adguardhome/AdGuardHome)"
[ -f "$adguard_binary" ] || fail 'AdGuard executable is not a regular file.'
magic="$(head -c 4 "$adguard_binary" | od -An -tx1 | tr -d '[:space:]')"
[ "$magic" = 7f454c46 ] || fail 'AdGuard executable is not an ELF binary; refusing to run it.'
setcap 'cap_net_bind_service=+ep' "$adguard_binary" ||
  fail 'Cannot grant narrow CAP_NET_BIND_SERVICE; refusing a host-wide privileged-port fallback.'
info 'AdGuard received CAP_NET_BIND_SERVICE for DNS port 53.'
cat > /etc/init.d/adguardhome <<'INIT'
#!/sbin/openrc-run
name="AdGuard Home"
command="/opt/adguardhome/AdGuardHome"
command_args="-c /etc/adguardhome/AdGuardHome.yaml -w /var/lib/adguard --logfile /var/lib/adguard/edge-startup.log"
command_user="adguard:adguard"
directory="/var/lib/adguard"
command_background="yes"
pidfile="/run/adguardhome.pid"
output_log="/var/lib/adguard/edge-service.log"
error_log="/var/lib/adguard/edge-service.log"
depend() { need net; }
start_pre() {
  checkpath -f -m 0600 -o adguard:adguard /var/lib/adguard/edge-startup.log || return 1
  checkpath -f -m 0600 -o adguard:adguard /var/lib/adguard/edge-service.log
}
INIT
chmod 755 /etc/init.d/adguardhome

bootstrap_pidfile=/run/adguardhome-bootstrap.pid
bootstrap_log=/root/edge-node-secrets/adguard-bootstrap.log
stop_adguard_bootstrap() {
  [ -s "$bootstrap_pidfile" ] || return 0
  bootstrap_pid="$(cat "$bootstrap_pidfile")"
  case "$bootstrap_pid" in
    *[!0-9]*|'') return 1 ;;
  esac
  if [ -e "/proc/$bootstrap_pid/exe" ] &&
     [ "$(readlink -f "/proc/$bootstrap_pid/exe")" = "$adguard_binary" ]; then
    start-stop-daemon --stop --pidfile "$bootstrap_pidfile" \
      --exec "$adguard_binary" --retry TERM/10/KILL/5 >/dev/null 2>&1 || return 1
    if [ -e "/proc/$bootstrap_pid/exe" ] &&
       [ "$(readlink -f "/proc/$bootstrap_pid/exe")" = "$adguard_binary" ]; then
      return 1
    fi
  fi
  rm -f "$bootstrap_pidfile"
}
bootstrap_recovered=0
[ ! -s "$bootstrap_pidfile" ] || bootstrap_recovered=1
stop_adguard_bootstrap || fail 'Cannot stop tracked AdGuard bootstrap; pidfile preserved.'
if [ -s /etc/adguardhome/AdGuardHome.yaml ] &&
   ! "$adguard_binary" --check-config -c /etc/adguardhome/AdGuardHome.yaml \
     -w /var/lib/adguard >/dev/null 2>&1; then
  if [ "$bootstrap_recovered" -eq 1 ]; then
    mv /etc/adguardhome/AdGuardHome.yaml \
      "/etc/adguardhome/AdGuardHome.yaml.interrupted.$(date +%Y%m%d%H%M%S)"
  else
    fail 'Existing AdGuard configuration is invalid; preserved for manual recovery.'
  fi
fi

if [ ! -s /etc/adguardhome/AdGuardHome.yaml ]; then
  info 'Setting up AdGuard Home (private setup listener)'
  mkdir -p /root/edge-node-secrets
  chmod 700 /root/edge-node-secrets
  adguard_secret_file=/root/edge-node-secrets/adguard-bootstrap-password
  adguard_password="$(od -An -N24 -tx1 /dev/urandom | tr -d '[:space:]')"
  printf '%s\n' "$adguard_password" > "$adguard_secret_file"
  chmod 600 "$adguard_secret_file"

  # AdGuard requires administrator privileges for its first launch.  Binding
  # the unauthenticated setup API to loopback prevents any LAN claim race.
  start-stop-daemon --start --background --make-pidfile --pidfile "$bootstrap_pidfile" \
    --stdout "$bootstrap_log" --stderr "$bootstrap_log" --exec "$adguard_binary" -- \
    -c /etc/adguardhome/AdGuardHome.yaml \
    -w /var/lib/adguard --web-addr 127.0.0.1:3001
  cleanup_adguard_bootstrap() {
    if ! stop_adguard_bootstrap; then
      printf '[edge ERROR] Cannot stop tracked AdGuard bootstrap; pidfile preserved.\n' >&2
      return 1
    fi
  }
  trap 'cleanup_adguard_bootstrap; rm -rf "$WORK"' EXIT
  ready=0
  for _ in $(seq 1 30); do
    if curl -fsS http://127.0.0.1:3001/control/install/get_addresses >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 1
  done
  [ "$ready" -eq 1 ] || fail 'AdGuard first-run endpoint did not become ready.'
  export adguard_password
  jq -n '{
    web: {ip:"0.0.0.0", port:3000},
    dns: {ip:"0.0.0.0", port:53},
    username:"admin",
    password:env.adguard_password
  }' > "$WORK/install.json"
  unset adguard_password
  code=$(curl -sS --max-time 30 -o "$WORK/adguard-response" -w '%{http_code}' \
    -H 'Content-Type: application/json' --data-binary @"$WORK/install.json" \
    http://127.0.0.1:3001/control/install/configure || true)
  rm -f "$WORK/install.json"
  if [[ "$code" != 200 ]]; then
    printf 'AdGuard setup returned HTTP %s:\n' "$code"
    cat "$WORK/adguard-response" 2>/dev/null || true
    ss -lntup | grep -E ':(53|3000|3001)[[:space:]]' || true
    printf '\nManual fallback (only if a temporary OpenSSH recovery server is already available):\n'
    printf 'ssh -L 3001:127.0.0.1:3001 %s@%s\n' "$ADMIN_USER" "$LAN_IP"
    printf 'Open http://127.0.0.1:3001, set web interface all IPv4 addresses port 3000, DNS all IPv4 addresses port 53, and choose credentials.\n'
    printf 'Press Enter here after the wizard completes, or Ctrl+C to cancel: '
    read -r unused </dev/tty
    [[ -s /etc/adguardhome/AdGuardHome.yaml ]] || fail 'Wizard has not completed. No existing configuration was deleted.'
    mv "$adguard_secret_file" "$adguard_secret_file.failed-auto.$(date +%s)"
  fi
  cleanup_adguard_bootstrap
  trap 'rm -rf "$WORK"' EXIT
  if [[ -s "$adguard_secret_file" ]]; then info "AdGuard admin password stored at $adguard_secret_file (root-only); move it to your vault."; fi
fi

chown -R adguard:adguard /etc/adguardhome /var/lib/adguard
chmod 700 /etc/adguardhome /var/lib/adguard
"$adguard_binary" --check-config -c /etc/adguardhome/AdGuardHome.yaml \
  -w /var/lib/adguard || fail 'AdGuard configuration validation failed.'

rc-update add adguardhome default >/dev/null 2>&1 || true
if ! rc-service adguardhome status >/dev/null 2>&1; then
  # Only forget stale OpenRC state when no AdGuard process remains.
  if ! pidof AdGuardHome >/dev/null 2>&1; then
    rc-service adguardhome zap
    rm -f /run/adguardhome.pid
  fi
  if ! rc-service adguardhome start; then
    tail -n 30 /var/lib/adguard/edge-startup.log /var/lib/adguard/edge-service.log 2>/dev/null || true
    fail 'AdGuard failed to start; see the startup logs above.'
  fi
fi

info 'Waiting for AdGuard DNS to become ready (up to 45 seconds)'
adguard_uid="$(id -u adguard)"
ready=0
for _ in $(seq 1 45); do
  running_pid="$(cat /run/adguardhome.pid 2>/dev/null || true)"
  running_uid=""
  if [[ "$running_pid" =~ ^[0-9]+$ && -r "/proc/$running_pid/status" ]]; then
    running_uid="$(awk '/^Uid:/ {print $2; exit}' "/proc/$running_pid/status")"
  fi
  if [[ "$running_uid" == "$adguard_uid" ]]; then
    tcp="$(ss -Hlntp 'sport = :53' 2>/dev/null || true)"
    udp="$(ss -Hlnup 'sport = :53' 2>/dev/null || true)"
    if [[ "$tcp" == *AdGuardHome* && "$udp" == *AdGuardHome* ]]; then
      ready=1
      break
    fi
  fi
  sleep 1
done
adguard_diagnostics() {
  printf '\nAdGuard service status:\n'
  rc-service adguardhome status || true
  printf '\nDNS and web listeners:\n'
  ss -lntup 'sport = :53 or sport = :3000 or sport = :3001' || ss -lntup || true
  printf '\nExecutable capabilities:\n'
  if command -v getcap >/dev/null; then getcap "$adguard_binary" || true; fi
  printf '\nRecent service logs (if available):\n'
  for logfile in /var/lib/adguard/edge-startup.log /var/lib/adguard/edge-service.log /var/log/adguardhome.log; do
    if [[ -s "$logfile" ]]; then tail -n 30 "$logfile"; fi
  done
  if command -v logread >/dev/null; then logread 2>/dev/null | grep -i adguard | tail -n 30 || true; fi
  printf '\nDNS configuration (excluding credentials):\n'
  awk '/^dns:/{inside=1;next} inside && /^[^[:space:]]/{exit} inside && (/^  port:/ || /^  bind_hosts:/ || /^  - /){print}' /etc/adguardhome/AdGuardHome.yaml
  printf '\nExisting configuration and password have been preserved.\n'
}
if [[ "$ready" != 1 ]]; then
  adguard_diagnostics
  fail 'AdGuard did not open both TCP and UDP port 53 as its service account.'
fi
dns_result="$(dig @127.0.0.1 example.com A +time=3 +tries=2 2>&1 || true)"
if [[ "$dns_result" != *"status: NOERROR"* ]]; then
  adguard_diagnostics
  fail 'AdGuard owns port 53 but the local DNS lookup failed. Check upstream DNS and the bind address.'
fi
info 'AdGuard DNS verified on TCP/UDP 53'
install -o adguard -g adguard -m 600 /dev/null /var/lib/adguard/.edge-bootstrap-complete


# NetBird: use the matching Alpine repository, never mix branches.
info 'NetBird'
if ! command -v netbird >/dev/null || [[ ! -e /etc/init.d/netbird ]]; then
  branch="v$(cut -d. -f1,2 /etc/alpine-release)"
  main=$(awk -v b="$branch" '$0 ~ "^https?://.*/" b "/main$" {print;exit}' /etc/apk/repositories)
  [[ -n "$main" ]] || fail 'Enable the matching Alpine community repository manually.'
  community="${main%/main}/community"
  if ! grep -Fxq "$community" /etc/apk/repositories; then
    cp -p /etc/apk/repositories "$BACKUP/repositories"
    printf '%s\n' "$community" >> /etc/apk/repositories
  fi
  apk add --no-cache netbird netbird-openrc
fi
mkdir -p /etc/sysctl.d
printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/91-edge-netbird.conf
sysctl -w net.ipv4.ip_forward=1 >/dev/null
rc-update add netbird default
rc-service netbird status >/dev/null 2>&1 || rc-service netbird start
if ! netbird status --json 2>/dev/null | jq -e '.management.connected == true' >/dev/null; then
  setup_key=$(secret 'NetBird setup key (blank to skip)')
  if [[ -n "$setup_key" ]]; then
    printf '%s' "$setup_key" > "$WORK/netbird-key"
    unset setup_key
    if netbird up --help | grep -q -- '--setup-key-file'; then
      netbird up --setup-key-file "$WORK/netbird-key" --hostname "$HOSTNAME_SET" --dns-resolver-address "$NB_DNS_RESOLVER" --allow-server-ssh --disable-ssh-auth=false --enable-ssh-root=false || info 'NetBird enrolment failed; retry later.'
    else
      NB_SETUP_KEY="$(cat "$WORK/netbird-key")" netbird up --hostname "$HOSTNAME_SET" --dns-resolver-address "$NB_DNS_RESOLVER" --allow-server-ssh --disable-ssh-auth=false --enable-ssh-root=false || info 'NetBird enrolment failed; retry later.'
    fi
    rm -f "$WORK/netbird-key"
  fi
fi

if ! netbird status 2>/dev/null | grep -Eq '^SSH Server: Enabled[[:space:]]*
info 'Household dashboard'
cfg=/etc/edge-lite/dashboard.json
prior(){ if [[ -s "$cfg" ]]; then jq -r "$1 // empty" "$cfg"; fi; }
ask_link(){
  local label="$1" default="$2" scheme="$3" raw host
  while :; do
    raw=$(ask "$label (blank=default, skip=none)" "$default")
    if [[ -z "$raw" || "$raw" == skip ]]; then return 0; fi
    if [[ "$raw" != *://* ]]; then
      # Private IPs, .local names and single-label LAN names use HTTP.
      host="${raw%%/*}"
      host="${host%%:*}"
      if [[ "$host" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ || "$host" == *.local || "$host" != *.* ]]; then
        raw="http://$raw"
      else
        raw="$scheme://$raw"
      fi
    fi
    if [[ "$raw" =~ ^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]+)?([/?#][^[:space:]]*)?$ ]]; then
      printf '%s' "$raw"
      return 0
    fi
    printf 'Enter a valid HTTP(S) URL or hostname, or type skip.\n' >&2
  done
}
default_home=$(prior '.homeUrl')
HOME_URL=$(ask_link 'Homelab Home URL' "${default_home:-https://stoffberg.xyz}" https)
NVR_URL=$(ask_link 'Local camera/NVR URL' "$(prior '.nvrUrl')" https)
default_api=$(prior '.adguardApi')
while :; do
  AG_URL=$(ask 'Local AdGuard admin API URL' "${default_api:-http://127.0.0.1:3000}")
  [[ "$AG_URL" == *://* ]] || AG_URL="http://$AG_URL"
  if [[ "$AG_URL" =~ ^http://127\.0\.0\.1:([0-9]{1,5})/?$ ]]; then
    port="${BASH_REMATCH[1]}"
    if ((10#$port >= 1 && 10#$port <= 65535)); then
      AG_URL="http://127.0.0.1:$((10#$port))"
      break
    fi
  fi
  printf 'Use the local loopback URL, for example http://127.0.0.1:3000.\n' >&2
done
default_ag_user=admin
if [[ -s /etc/edge-lite/adguard-auth.json ]]; then default_ag_user=$(jq -r '.username // "admin"' /etc/edge-lite/adguard-auth.json); fi
AG_USER=$(ask 'Local AdGuard username' "$default_ag_user")
AG_PASS=''
if [[ -s /etc/edge-lite/adguard-auth.json ]]; then
  AG_PASS=$(jq -r '.password // empty' /etc/edge-lite/adguard-auth.json)
elif [[ -s /root/edge-node-secrets/adguard-bootstrap-password ]]; then
  AG_PASS=$(cat /root/edge-node-secrets/adguard-bootstrap-password)
fi
if [[ -z "$AG_PASS" ]] || [[ $(ask 'Replace saved AdGuard password? (yes/no)' 'no') == yes ]]; then
  AG_PASS=$(secret 'Local AdGuard password')
fi
export AG_USER AG_PASS
jq -n '{username:env.AG_USER,password:env.AG_PASS}' > /etc/edge-lite/adguard-auth.json
unset AG_PASS AG_USER
chmod 600 /etc/edge-lite/adguard-auth.json
jq -r '(.username+":"+.password)|"user = "+@json' /etc/edge-lite/adguard-auth.json > "$WORK/adguard-curl.conf"
if ! curl -fsS --max-time 5 -K "$WORK/adguard-curl.conf" "$AG_URL/control/stats" | jq -e 'type=="object" and has("num_dns_queries")' >/dev/null; then
  info 'AdGuard stats authentication failed; dashboard will show unavailable. Rerun to correct credentials before configuring sync.'
fi
rm -f "$WORK/adguard-curl.conf"
jq -n --arg house "$HOUSE_NAME" --arg host "$HOSTNAME_SET" --arg localHost "$LOCAL_HOST" --arg home "$HOME_URL" --arg nvr "$NVR_URL" --arg api "$AG_URL" '{house:$house,host:$host,localHost:$localHost,homeUrl:$home,nvrUrl:$nvr,adguardApi:$api}' > "$cfg"
chmod 600 "$cfg"

# A static dashboard and a small collector: no application framework.
install -d -m 755 /var/www/edge-lite
cat > /usr/local/sbin/edge-lite-status <<'STATUS'
#!/bin/sh
set -eu
umask 077
cfg=/etc/edge-lite/dashboard.json
auth=/etc/edge-lite/adguard-auth.json
web=/var/www/edge-lite
api=$(jq -r '.adguardApi' "$cfg")
work=$(mktemp -d /run/edge-lite-status.XXXXXX)
trap 'rm -rf "$work"' EXIT
# curl config file avoids placing the password in process arguments.
jq -r '(.username+":"+.password)|"user = "+@json' "$auth" > "$work/curl.conf"
printf 'null\n' > "$work/stats"
if curl -fsS --max-time 4 -K "$work/curl.conf" "$api/control/stats" > "$work/raw" && jq -e 'type=="object" and has("num_dns_queries")' "$work/raw" >/dev/null 2>&1; then
  jq '{queries:.num_dns_queries,blocked:.num_blocked_filtering}' "$work/raw" > "$work/stats"
fi
gateway=$(ip -4 route show default | awk 'NR==1{print $3}')
router=false
[ -z "$gateway" ] || { ping -c 1 -W 1 "$gateway" >/dev/null 2>&1 && router=true; }
vpn=false
if netbird status --json 2>/dev/null | jq -e '.management.connected == true' >/dev/null 2>&1; then vpn=true; fi
dns=false
if nslookup example.com 127.0.0.1 >/dev/null 2>&1; then dns=true; fi
hardened=false
if [ -e /etc/edge-lite/netbird-only ] || [ -e /etc/edge-lite/hardened ]; then hardened=true; fi
sync=false
if rc-service edge-lite-sync status >/dev/null 2>&1; then sync=true; fi
uptime=$(cut -d. -f1 /proc/uptime)
mem=$(awk '/MemTotal:/{t=$2}/MemAvailable:/{a=$2}END{if(t>0)printf "%d",(t-a)*100/t;else print 0}' /proc/meminfo)
disk=$(df -P / | awk 'END{gsub(/%/,"",$5);print $5}')
jq -n --slurpfile cfg "$cfg" --slurpfile stats "$work/stats" --arg timestamp "$(date -u +%FT%TZ)" --arg routerIP "$gateway" --argjson router "$router" --argjson vpn "$vpn" --argjson dns "$dns" --argjson sync "$sync" --argjson hardened "$hardened" --argjson uptime "$uptime" --argjson mem "$mem" --argjson disk "$disk" '{
  house:$cfg[0].house,host:$cfg[0].host,homeUrl:$cfg[0].homeUrl,nvrUrl:$cfg[0].nvrUrl,adguardPort:($cfg[0].adguardApi|split(":")|last),
  timestamp:$timestamp,routerIP:$routerIP,router:$router,vpn:$vpn,dns:$dns,syncRunning:$sync,hardened:$hardened,uptime:$uptime,memory:$mem,disk:$disk,adguard:$stats[0]
}' > "$web/.status.tmp"
chmod 644 "$web/.status.tmp"
mv -f "$web/.status.tmp" "$web/status.json"
STATUS
chmod 755 /usr/local/sbin/edge-lite-status
cat > /usr/local/sbin/edge-lite-loop <<'LOOP'
#!/bin/sh
while :; do
  /usr/local/sbin/edge-lite-status || logger -t edge-lite 'Status collection failed'
  sleep 30
done
LOOP
chmod 755 /usr/local/sbin/edge-lite-loop
cat > /etc/init.d/edge-lite-status <<'SERVICE'
#!/sbin/openrc-run
command="/usr/local/sbin/edge-lite-loop"
supervisor=supervise-daemon
pidfile="/run/edge-lite-status.pid"
respawn_delay=5
depend(){ need net; after adguardhome netbird; }
SERVICE
chmod 755 /etc/init.d/edge-lite-status

ui_stage=$(mktemp -d /var/www/edge-lite/.ui.XXXXXX)
cat > "$ui_stage/index.html" <<'HTML'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="theme-color" content="#f5f7fa">
<title>Home network</title>
<link rel="stylesheet" href="/style.css">
<script defer src="/app.js"></script>
</head>
<body>
<main class="shell">
  <nav class="topbar"><div class="brand"><span class="brand-icon"><svg viewBox="0 0 24 24"><path d="m3 10 9-7 9 7v10H3z"/><path d="M9 20v-7h6v7"/></svg></span><span>Home network</span></div><span class="local-label">LOCAL HOME</span></nav>
  <header class="hero">
    <div><p class="eyebrow">YOUR HOME · LOCAL NETWORK</p><h1 id="house">Welcome home</h1><p class="intro">Welcome to your home network.</p><p class="updated" id="updated" role="status">Connecting to your home…</p></div>
    <div class="hero-right"><span class="pill" id="online"><i></i> <span id="onlineText">Checking</span></span><svg class="hero-art" viewBox="0 0 220 120" aria-hidden="true"><circle cx="110" cy="60" r="54"/><circle cx="110" cy="60" r="40"/><path d="m81 59 29-23 29 23v28H81z"/><path d="M102 87V68h16v19"/><circle class="node" cx="56" cy="60" r="4"/><circle class="node" cx="164" cy="60" r="4"/><circle class="node" cx="110" cy="6" r="4"/></svg></div>
  </header>
  <section aria-labelledby="quick-heading"><div class="section-head"><h2 id="quick-heading">Your shortcuts</h2><span>Everything in one place</span></div>
    <div class="shortcuts">
      <a id="home" class="shortcut primary" hidden><span class="app-icon"><svg viewBox="0 0 24 24"><rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/></svg></span><span class="arrow">↗</span><strong>Homelab Home</strong><span>Family apps and services</span></a>
      <a id="camera" class="shortcut" hidden><span class="app-icon"><svg viewBox="0 0 24 24"><rect x="3" y="6" width="12" height="12" rx="2"/><path d="m15 10 6-3v10l-6-3"/></svg></span><span class="arrow">↗</span><strong>Home cameras</strong><span>View your local recorder</span></a>
      <a id="adguard" class="shortcut" hidden><span class="app-icon green"><svg viewBox="0 0 24 24"><path d="M12 3 4 6v6c0 5 8 9 8 9s8-4 8-9V6z"/><path d="m8 12 3 3 5-6"/></svg></span><span class="arrow">↗</span><strong>AdGuard Home</strong><span>Manage DNS protection</span></a>
      <a id="routerLink" class="shortcut" hidden><span class="app-icon amber"><svg viewBox="0 0 24 24"><rect x="3" y="13" width="18" height="6" rx="2"/><path d="M7 13V7m10 6V7m-7 9h.01m4 0h.01"/></svg></span><span class="arrow">↗</span><strong>House router</strong><span>Router administration</span></a>
      <a id="netbirdLink" class="shortcut" hidden><span class="app-icon purple"><svg viewBox="0 0 24 24"><circle cx="12" cy="5" r="2"/><circle cx="5" cy="19" r="2"/><circle cx="19" cy="19" r="2"/><path d="M11 7 6 17m7-10 5 10M7 19h10"/></svg></span><span class="arrow">↗</span><strong>NetBird</strong><span>Private network console</span></a>
    </div><p id="noLinks" class="muted" hidden>No shortcuts configured yet.</p>
  </section>
  <section aria-labelledby="status-heading"><div class="section-head"><h2 id="status-heading">House status</h2><span>Refreshes every 30 seconds</span></div>
    <div class="health-grid">
      <article class="health"><span class="health-icon"><svg viewBox="0 0 24 24"><path d="M3 9a14 14 0 0 1 18 0M6 13a9 9 0 0 1 12 0m-9 4a4 4 0 0 1 6 0m-3 3h.01"/></svg></span><div><span class="label">House router</span><strong class="state" id="router">—</strong><small id="gateway">—</small></div></article>
      <article class="health"><span class="health-icon green"><svg viewBox="0 0 24 24"><path d="M12 3 4 6v6c0 5 8 9 8 9s8-4 8-9V6z"/><path d="m8 12 3 3 5-6"/></svg></span><div><span class="label">DNS protection</span><strong class="state" id="dns">—</strong><small>AdGuard Home</small></div></article>
      <article class="health"><span class="health-icon purple"><svg viewBox="0 0 24 24"><rect x="5" y="10" width="14" height="11" rx="2"/><path d="M8 10V7a4 4 0 0 1 8 0v3"/></svg></span><div><span class="label">Private network</span><strong class="state" id="vpn">—</strong><small>NetBird VPN</small></div></article>
    </div>
    <div class="details">
      <article class="panel protection"><div class="panel-head"><div><span class="eyebrow">NETWORK PROTECTION</span><h3>AdGuard statistics</h3></div><span class="mini-mark">DNS</span></div>
        <div class="numbers"><div><span class="label">DNS queries</span><strong id="queries">—</strong></div><div><span class="label">Blocked queries</span><strong id="blocked" class="green-text">—</strong></div></div>
        <div class="bar-label"><span>Blocked traffic</span><strong id="blockedRate">—</strong></div><div class="bar"><progress id="blockedBar" max="100" value="0" aria-label="Blocked traffic percentage"></progress></div><p class="muted">Current AdGuard statistics period</p>
      </article>
      <article class="panel device"><div class="panel-head"><div><span class="eyebrow">EDGE NODE</span><h3 id="deviceName">Home server</h3></div><span class="mini-mark">LOCAL</span></div>
        <div class="device-line"><span>Uptime</span><strong id="uptime">—</strong></div><div class="device-line"><span>Memory</span><strong id="memory">—</strong></div><div class="bar"><progress id="memoryBar" max="100" value="0" aria-label="Memory usage"></progress></div><div class="device-line"><span>Storage</span><strong id="disk">—</strong></div><div class="bar"><progress id="diskBar" max="100" value="0" aria-label="Disk usage"></progress></div><div class="device-line sync-line"><span>AdGuard sync service</span><strong class="state" id="sync">—</strong></div><small>Service state, not last successful sync.</small>
      </article>
    </div>
  </section>
  <footer><span>Alpine Linux · Edge Lite</span><span>Private by design · Runs locally</span></footer>
</main>
</body></html>
HTML
cat > "$ui_stage/style.css" <<'CSS'
:root{color-scheme:light dark;--bg:#f5f7fa;--surface:#fff;--text:#192432;--muted:#667487;--border:#e3e8ef;--accent:#4169b2;--hero:#eaf0fc;--hero-line:#b3c5ea;--green:#16805d;--green-bg:#e7f4ed;--blue-bg:#eaf0fd;--purple:#7454a6;--purple-bg:#f0ebfa;--amber:#a66a20;--amber-bg:#fbf1e3;--track:#e7edf3;--warn:#a56819;--shadow:0 2px 8px #253a5310}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:15px/1.5 system-ui,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}a{color:inherit;text-decoration:none}button,a{-webkit-tap-highlight-color:transparent}svg{width:24px;height:24px;fill:none;stroke:currentColor;stroke-width:1.7;stroke-linecap:round;stroke-linejoin:round}[hidden]{display:none!important}
.shell{max-width:1180px;margin:auto;padding:24px clamp(16px,4vw,48px) 24px}.topbar,.brand,.section-head,.panel-head,.bar-label,.device-line,footer{display:flex;align-items:center;justify-content:space-between;gap:12px}.topbar{margin-bottom:23px}.brand{justify-content:flex-start;font-weight:700;font-size:16px;letter-spacing:-.02em}.brand-icon,.app-icon,.health-icon{display:grid;place-items:center;border-radius:13px;color:var(--accent);background:var(--blue-bg);width:44px;height:44px;flex-shrink:0}.brand-icon{background:var(--accent);color:white;width:36px;height:36px;border-radius:11px}.brand-icon svg{width:21px;height:21px}.local-label,.eyebrow{font-size:10px;letter-spacing:.13em;font-weight:750;color:var(--muted)}.hero{display:flex;justify-content:space-between;gap:20px;align-items:center;min-height:200px;padding:clamp(22px,4vw,38px);border:1px solid var(--hero-line);border-radius:24px;background:var(--hero);margin-bottom:32px;overflow:hidden}.hero .eyebrow{color:var(--accent);margin:0 0 10px}.hero h1{font-size:clamp(32px,5vw,49px);letter-spacing:-.045em;line-height:1.1;margin:0 0 10px;overflow-wrap:anywhere}.intro{font-size:16px;margin:0;color:var(--muted)}.updated{font-size:12px;margin:20px 0 0;color:var(--muted)}.hero-right{align-self:stretch;display:flex;flex-direction:column;align-items:flex-end;justify-content:space-between}.pill{display:flex;align-items:center;gap:7px;background:var(--surface);border:1px solid var(--border);border-radius:100px;padding:7px 12px;white-space:nowrap;font-size:12px;font-weight:650}.pill i{width:8px;height:8px;border-radius:50%;background:var(--muted)}.pill.good i{background:var(--green)}.hero-art{width:176px;height:96px;color:var(--hero-line);stroke-width:1.3}.hero-art .node{fill:var(--accent);stroke:none}.section-head{margin:0 0 13px;align-items:baseline}.section-head h2{font-size:20px;letter-spacing:-.025em;margin:0}.section-head>span{font-size:12px;color:var(--muted)}.shortcuts{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:12px;margin-bottom:32px}.shortcut,.health,.panel{background:var(--surface);border:1px solid var(--border);border-radius:17px;box-shadow:var(--shadow)}.shortcut{position:relative;padding:17px;min-height:150px;display:flex;flex-direction:column;align-items:flex-start;transition:transform .15s,border-color .15s}.shortcut:hover,.shortcut:focus-visible{transform:translateY(-2px);border-color:var(--accent);outline:2px solid transparent}.shortcut strong{font-size:16px;letter-spacing:-.015em;margin:14px 0 3px}.shortcut>span:last-child{font-size:12px;color:var(--muted)}.shortcut.primary{border-color:var(--hero-line);background:var(--hero)}.primary .app-icon{background:var(--accent);color:#fff}.arrow{position:absolute;top:16px;right:17px;color:var(--muted);font-size:18px}.green{background:var(--green-bg);color:var(--green)}.purple{background:var(--purple-bg);color:var(--purple)}.amber{background:var(--amber-bg);color:var(--amber)}.health-grid{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:12px;margin-bottom:12px}.health{display:flex;gap:13px;align-items:center;padding:16px;min-width:0}.health-icon{width:40px;height:40px;border-radius:12px}.health-icon svg{width:21px;height:21px}.health>div{min-width:0}.label{display:block;color:var(--muted);font-size:12px}.health strong{display:block;font-size:17px;overflow-wrap:anywhere}.health small,.device small{display:block;color:var(--muted);font-size:11px;overflow-wrap:anywhere}.state{color:var(--muted)}.state.good,.green-text,.pill.good{color:var(--green)}.state.warn{color:var(--warn)}.details{display:grid;grid-template-columns:1.15fr 1fr;gap:12px}.panel{padding:22px;min-width:0}.panel h3{font-size:19px;margin:4px 0 0;letter-spacing:-.025em;overflow-wrap:anywhere}.mini-mark{font-size:10px;color:var(--muted);border:1px solid var(--border);border-radius:6px;padding:4px 7px;letter-spacing:.08em;white-space:nowrap}.numbers{display:grid;grid-template-columns:1fr 1fr;gap:14px;margin:24px 0}.numbers strong{display:block;font-size:clamp(22px,3.5vw,36px);line-height:1.2;font-variant-numeric:tabular-nums;letter-spacing:-.04em;overflow-wrap:anywhere;margin-top:6px}.bar-label,.device-line{font-size:12px;color:var(--muted)}.bar-label strong,.device-line strong{color:var(--text);font-variant-numeric:tabular-nums}.bar{margin:7px 0;height:8px;border-radius:20px;background:var(--track);overflow:hidden}progress{appearance:none;width:100%;height:100%;display:block;border:none;background:transparent;color:var(--accent)}progress::-webkit-progress-bar{background:transparent}progress::-webkit-progress-value{background:var(--accent);border-radius:20px}progress::-moz-progress-bar{background:var(--accent);border-radius:20px}.protection progress::-webkit-progress-value{background:var(--green)}.protection progress::-moz-progress-bar{background:var(--green)}.muted{color:var(--muted);font-size:12px}.device .panel-head{margin-bottom:16px}.device-line{margin-top:10px}.device-line .state.good{color:var(--green)}.device-line .state.warn{color:var(--warn)}.sync-line{border-top:1px solid var(--border);padding-top:12px;margin-top:15px}footer{font-size:11px;color:var(--muted);margin-top:24px;flex-wrap:wrap}
@media(prefers-color-scheme:dark){:root{--bg:#10151d;--surface:#19212c;--text:#e9eef5;--muted:#9aaabd;--border:#2b3746;--accent:#a2bfff;--hero:#202d47;--hero-line:#405578;--green:#79d5ac;--green-bg:#233d36;--blue-bg:#263751;--purple:#bfa5ee;--purple-bg:#372e4b;--amber:#e7b879;--amber-bg:#403626;--track:#303d4d;--warn:#e7b879;--shadow:none}.brand-icon,.primary .app-icon{color:#172641}}
@media(max-width:760px){.health-grid{grid-template-columns:1fr}.health{padding:12px 16px}.details{grid-template-columns:1fr}.hero-art{width:110px;height:70px}.shortcuts{grid-template-columns:repeat(2,minmax(0,1fr))}}@media(max-width:440px){.shell{padding:16px 14px}.hero{min-height:170px;padding:19px;gap:8px}.hero-right{justify-content:flex-start}.hero-art{display:none}.hero h1{font-size:29px}.intro{font-size:13px}.pill{font-size:11px;padding:5px 8px}.section-head>span{font-size:10px}.shortcut{padding:14px;min-height:140px}.shortcut strong{font-size:15px}.panel{padding:17px}}@media(prefers-reduced-motion:reduce){*{transition:none!important}}
CSS
cat > "$ui_stage/app.js" <<'JS'
'use strict';
const el=id=>document.getElementById(id);
const set=(id,value)=>{el(id).textContent=value;};
function link(id,value){const a=el(id);try{const u=new URL(value);if(!['http:','https:'].includes(u.protocol)||u.username||u.password)throw Error();a.href=u.href;a.hidden=false;}catch{a.hidden=true;}}
function state(id,value,yes,no){const n=el(id);set(id,value?yes:no);n.classList.toggle('good',value===true);n.classList.toggle('warn',value===false);}
function online(ok,label){set('onlineText',label);el('online').classList.toggle('good',ok);}
function number(n){return Number.isFinite(n)?n.toLocaleString():'—';}
function percent(id,bar,n){const valid=Number.isFinite(n)&&n>=0&&n<=100;set(id,valid?Math.round(n)+'%':'—');el(bar).value=valid?n:0;}
function uptime(n){if(!Number.isFinite(n))return '—';const d=Math.floor(n/86400),h=Math.floor(n%86400/3600),m=Math.floor(n%3600/60);return d?d+'d '+h+'h':h?h+'h '+m+'m':m+'m';}
const isVPN=/^100\.(6[4-9]|[789][0-9]|1[01][0-9]|12[0-7])\./.test(location.hostname)||location.hostname.endsWith('.netbird.cloud');
async function refresh(){try{
 const r=await fetch('/status.json',{cache:'no-store'});if(!r.ok)throw Error();const s=await r.json();
 const age=Date.now()-Date.parse(s.timestamp);if(!Number.isFinite(age)||age>120000||age< -120000)throw Error();
 set('house',s.house||'Welcome home');document.title=(s.house||'Home')+' · Home network';set('updated','Last updated '+new Date(s.timestamp).toLocaleTimeString([], {hour:'2-digit',minute:'2-digit'}));online(true,'Online');
 link('home',s.homeUrl);link('camera',s.nvrUrl);
 const ag=new URL(location.href);ag.port=s.adguardPort;ag.pathname='/';ag.search='';ag.hash='';
 link('adguard',!s.hardened||isVPN?ag.href:null);
 link('routerLink',/^(\d{1,3}\.){3}\d{1,3}$/.test(s.routerIP||'')?'http://'+s.routerIP+'/':null);
 link('netbirdLink','https://app.netbird.io/');
 el('noLinks').hidden=Array.from(document.querySelectorAll('.shortcut')).some(a=>!a.hidden);
 state('router',s.router,'Reachable','No ping reply');set('gateway',s.routerIP||'Unknown');state('dns',s.dns,'Responding','Unavailable');state('vpn',s.vpn,'Connected','Offline');
 set('queries',number(s.adguard?.queries));set('blocked',number(s.adguard?.blocked));
 const q=s.adguard?.queries,b=s.adguard?.blocked;percent('blockedRate','blockedBar',Number.isFinite(q)&&Number.isFinite(b)&&q>0?100*b/q:NaN);
 set('deviceName',s.host||'Home server');set('uptime',uptime(s.uptime));percent('memory','memoryBar',s.memory);percent('disk','diskBar',s.disk);state('sync',s.syncRunning,'Running','Not running');
 }catch{online(false,'Status unavailable');set('updated','No fresh data. Retrying automatically.');for(const id of ['router','dns','vpn','sync','queries','blocked','gateway','uptime']){set(id,'—');el(id).classList.remove('good','warn');}for(const [id,bar] of [['memory','memoryBar'],['disk','diskBar'],['blockedRate','blockedBar']])percent(id,bar,NaN);}}
refresh();setInterval(refresh,30000);
JS
chmod 644 "$ui_stage/index.html" "$ui_stage/style.css" "$ui_stage/app.js"
for asset in index.html style.css app.js; do mv -f "$ui_stage/$asset" "/var/www/edge-lite/$asset"; done
rmdir "$ui_stage"
# Dedicated static nginx instance. Never exposes secrets or an admin API.
cat > /etc/edge-lite/nginx.conf <<'NGINX'
user nginx;
daemon off;
worker_processes 1;
pid /run/edge-lite-nginx.pid;
error_log stderr warn;
events { worker_connections 128; }
http {
  include /etc/nginx/mime.types;
  access_log off;
  server_tokens off;
  server {
    listen 0.0.0.0:80;
    root /var/www/edge-lite;
    add_header X-Content-Type-Options nosniff always;
    add_header Content-Security-Policy "default-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'" always;
    location = / { try_files /index.html =404; }
    location = /index.html { }
    location = /app.js { }
    location = /style.css { }
    location = /status.json { add_header Cache-Control "no-store"; }
    location / { return 404; }
  }
}
NGINX
cat > /etc/init.d/edge-lite-web <<'SERVICE'
#!/sbin/openrc-run
command="/usr/sbin/nginx"
command_args="-c /etc/edge-lite/nginx.conf"
supervisor=supervise-daemon
pidfile="/run/edge-lite-web.pid"
respawn_delay=5
depend(){ need net edge-firewall; after edge-lite-status; }
SERVICE
chmod 755 /etc/init.d/edge-lite-web
# Nginx workers only need the public static root, not /etc/edge-lite.
nginx -t -c /etc/edge-lite/nginx.conf
if [[ -e /etc/init.d/edge-dashboard ]]; then
  rc-service edge-dashboard stop || true
  rc-update del edge-dashboard default || true
fi
rc-update add edge-lite-status default
rc-service edge-lite-status restart
rc-update add edge-lite-web default
rc-service edge-lite-web restart
rc-update add dbus default
rc-service dbus status >/dev/null 2>&1 || rc-service dbus start
# Use Avahi's actual host name; constrain discovery to the chosen LAN.
if grep -q '^[#[:space:]]*allow-interfaces=' /etc/avahi/avahi-daemon.conf; then
  sed -i "s/^[#[:space:]]*allow-interfaces=.*/allow-interfaces=$LAN_IF/" /etc/avahi/avahi-daemon.conf
else
  sed -i "/^\[server\]/a allow-interfaces=$LAN_IF" /etc/avahi/avahi-daemon.conf
fi
if grep -q '^[#[:space:]]*host-name=' /etc/avahi/avahi-daemon.conf; then
  sed -i "s/^[#[:space:]]*host-name=.*/host-name=$LOCAL_HOST/" /etc/avahi/avahi-daemon.conf
else
  sed -i "/^\[server\]/a host-name=$LOCAL_HOST" /etc/avahi/avahi-daemon.conf
fi
rc-update add avahi-daemon default
rc-service avahi-daemon restart
curl -fsS --max-time 5 "http://$LAN_IP/" >/dev/null || fail 'Dashboard HTTP check failed.'
printf '\nReady: http://%s.local/ or http://%s/\nBackups: %s\n' "$LOCAL_HOST" "$LAN_IP" "$BACKUP"
printf 'Remote administration: netbird ssh %s@NETBIRD_IP\n' "$ADMIN_USER"
printf 'Reserve an IP on the destination router, reboot after moving, test DNS, and only then change DHCP DNS. NetBird access policies are configured in the management console.\n'
# Low-frequency restart checks, with no reboot loops or package upgrades.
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
rc-update add crond default
rc-service crond status >/dev/null 2>&1 || rc-service crond start
# Install the same migration helper used for existing household nodes.
cat > /usr/local/sbin/edge-netbird-only <<'NETBIRD_ONLY'
#!/bin/sh
# Migrate an installed Edge Lite node without restarting NetBird.
set -eu
umask 077
[ "$(id -u)" = 0 ] && [ -f /etc/alpine-release ] || { echo 'Run as root on Alpine.' >&2; exit 1; }
state=/etc/edge-lite
[ -s "$state/dashboard.json" ] || { echo 'Edge Lite configuration not found.' >&2; exit 1; }
status=$(netbird status | sed "s/$(printf '\\033')\\[[0-9;]*[[:alpha:]]//g")
printf '%s\n' "$status" | grep -Eq '^Management: Connected[[:space:]]*$' || { echo 'NetBird is not connected. No changes made.' >&2; exit 1; }
printf '%s\n' "$status" | grep -Eiq '^[[:space:]]*SSH Server:[[:space:]]*Enabled([[:space:]]|$)' || { echo 'Could not verify NetBird SSH is enabled. No changes made.' >&2; printf '%s\n' "$status" | grep -i 'SSH Server' >&2 || true; exit 1; }
ip link show wt0 >/dev/null
echo 'Keep your existing session and physical console available.'
echo 'First verify netbird ssh USER@NETBIRD_IP and doas id from your Windows PC.'
echo 'This disables OpenSSH and LAN administration, but leaves NetBird running.'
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
lan_ports="53, 80"
# Preserve existing OpenSSH access until the owner has tested NetBird SSH.
if [ ! -e /etc/edge-lite/netbird-only ] && [ -e /etc/init.d/sshd ]; then
  lan_ports="22, 53, 80, 3000"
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
NETBIRD_ONLY
chmod 755 /usr/local/sbin/edge-netbird-only
if [[ ! -e /etc/edge-lite/netbird-only ]]; then
  info 'Test NetBird SSH and doas id from another terminal before finalising access.'
  if ! /usr/local/sbin/edge-netbird-only; then
    info 'NetBird-only finalisation deferred. Run edge-netbird-only after testing.'
  fi
fi
# Optional local pull sync. Only filtering policy by default; never clone DHCP.
if [[ $(ask 'Configure AdGuard pull-sync from House 3 over NetBird? (yes/no)' 'no') == yes ]]; then
  origin=$(ask 'Main AdGuard URL using its NetBird IPv4 (http://100.x.x.x:3000)' '')
  [[ "$origin" =~ ^https?://(100\.([0-9]+)\.[0-9]+\.[0-9]+):[0-9]+$ ]] || fail 'Use a direct NetBird IPv4 and port.'
  second="${BASH_REMATCH[2]}"
  ((10#$second >= 64 && 10#$second <= 127)) || fail 'Not a NetBird CGNAT IP.'
  origin_ip="${BASH_REMATCH[1]}"
  if ! ip route get "$origin_ip" | grep -q 'dev wt0'; then
    info 'Origin not routed through wt0. Dashboard is ready; complete NetBird policies and rerun to configure sync.'
    exit 0
  fi
  origin_user=$(ask 'Main AdGuard username' 'admin')
  origin_pass=$(secret 'Main AdGuard password')
  [[ -n "$origin_pass" ]] || fail 'Missing main AdGuard password.'
  if [[ ! -x /usr/local/bin/adguardhome-sync ]]; then
    curl -fsSL --retry 2 --max-time 120 https://github.com/bakito/adguardhome-sync/releases/download/v0.10.2/adguardhome-sync_0.10.2_linux_amd64.tar.gz -o "$WORK/sync.tgz"
    printf '%s  %s\n' '60dc3a56e480421168d5058559a4dea0c1e6a70e41a008e17c4ea6b2f971e863' "$WORK/sync.tgz" | sha256sum -c -
    mkdir "$WORK/sync"
    tar -xzf "$WORK/sync.tgz" -C "$WORK/sync"
    sync_bin=$(find "$WORK/sync" -type f -name adguardhome-sync -print -quit)
    [[ -n "$sync_bin" ]] || fail 'Sync binary not found.'
    install -m 755 "$sync_bin" /usr/local/bin/adguardhome-sync
  fi
  # Validate both endpoints before enabling one-way sync.
  export origin_pass origin_user origin AG_URL
  jq -nr '(env.origin_user+":"+env.origin_pass)|"user = "+@json' > "$WORK/origin-curl.conf"
  jq -r '(.username+":"+.password)|"user = "+@json' /etc/edge-lite/adguard-auth.json > "$WORK/local-curl.conf"
  if ! curl -fsS --max-time 10 -K "$WORK/origin-curl.conf" "$origin/control/status" | jq -e 'type=="object" and has("running")' >/dev/null ||
     ! curl -fsS --max-time 5 -K "$WORK/local-curl.conf" "$AG_URL/control/status" | jq -e 'type=="object" and has("running")' >/dev/null; then
    info 'Sync deferred: check NetBird access and both AdGuard credentials, then rerun.'
    exit 0
  fi
  rm -f "$WORK/origin-curl.conf" "$WORK/local-curl.conf"
  jq -n --slurpfile local /etc/edge-lite/adguard-auth.json '{
    cron:"*/15 * * * *",runOnStart:true,continueOnError:true,api:{port:0},
    origin:{url:env.origin,username:env.origin_user,password:env.origin_pass},
    replica:{url:env.AG_URL,username:$local[0].username,password:$local[0].password,autoSetup:false},
    features:{dns:{accessLists:false,serverConfig:false,rewrites:false},dhcp:{serverConfig:false,staticLeases:false},generalSettings:false,protectionStatus:false,queryLogConfig:false,statsConfig:false,clientSettings:false,services:true,filters:{blacklist:true,whitelist:true,userRules:true},theme:false,tlsConfig:false}
  }' > /etc/edge-lite/sync.json
  unset origin_pass origin_user
  chmod 600 /etc/edge-lite/sync.json
  cat > /etc/init.d/edge-lite-sync <<'SERVICE'
#!/sbin/openrc-run
command="/usr/local/bin/adguardhome-sync"
command_args="run --config /etc/edge-lite/sync.json"
supervisor=supervise-daemon
pidfile="/run/edge-lite-sync.pid"
respawn_delay=30
depend(){ need net; after netbird adguardhome; }
SERVICE
  chmod 755 /etc/init.d/edge-lite-sync
  rc-update add edge-lite-sync default
  rc-service edge-lite-sync restart
fi


; then
  info 'NetBird SSH is not enabled. Enable it in the peer settings and from the physical console run:'
  printf '%s\n' 'netbird down && netbird up --allow-server-ssh --disable-ssh-auth=false --enable-ssh-root=false --dns-resolver-address 127.0.0.1:5053'
fi

# Dashboard configuration; secrets remain outside the web root.
info 'Household dashboard'
cfg=/etc/edge-lite/dashboard.json
prior(){ if [[ -s "$cfg" ]]; then jq -r "$1 // empty" "$cfg"; fi; }
ask_link(){
  local label="$1" default="$2" scheme="$3" raw host
  while :; do
    raw=$(ask "$label (blank=default, skip=none)" "$default")
    if [[ -z "$raw" || "$raw" == skip ]]; then return 0; fi
    if [[ "$raw" != *://* ]]; then
      # Private IPs, .local names and single-label LAN names use HTTP.
      host="${raw%%/*}"
      host="${host%%:*}"
      if [[ "$host" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ || "$host" == *.local || "$host" != *.* ]]; then
        raw="http://$raw"
      else
        raw="$scheme://$raw"
      fi
    fi
    if [[ "$raw" =~ ^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]+)?([/?#][^[:space:]]*)?$ ]]; then
      printf '%s' "$raw"
      return 0
    fi
    printf 'Enter a valid HTTP(S) URL or hostname, or type skip.\n' >&2
  done
}
default_home=$(prior '.homeUrl')
HOME_URL=$(ask_link 'Homelab Home URL' "${default_home:-https://stoffberg.xyz}" https)
NVR_URL=$(ask_link 'Local camera/NVR URL' "$(prior '.nvrUrl')" https)
default_api=$(prior '.adguardApi')
while :; do
  AG_URL=$(ask 'Local AdGuard admin API URL' "${default_api:-http://127.0.0.1:3000}")
  [[ "$AG_URL" == *://* ]] || AG_URL="http://$AG_URL"
  if [[ "$AG_URL" =~ ^http://127\.0\.0\.1:([0-9]{1,5})/?$ ]]; then
    port="${BASH_REMATCH[1]}"
    if ((10#$port >= 1 && 10#$port <= 65535)); then
      AG_URL="http://127.0.0.1:$((10#$port))"
      break
    fi
  fi
  printf 'Use the local loopback URL, for example http://127.0.0.1:3000.\n' >&2
done
default_ag_user=admin
if [[ -s /etc/edge-lite/adguard-auth.json ]]; then default_ag_user=$(jq -r '.username // "admin"' /etc/edge-lite/adguard-auth.json); fi
AG_USER=$(ask 'Local AdGuard username' "$default_ag_user")
AG_PASS=''
if [[ -s /etc/edge-lite/adguard-auth.json ]]; then
  AG_PASS=$(jq -r '.password // empty' /etc/edge-lite/adguard-auth.json)
elif [[ -s /root/edge-node-secrets/adguard-bootstrap-password ]]; then
  AG_PASS=$(cat /root/edge-node-secrets/adguard-bootstrap-password)
fi
if [[ -z "$AG_PASS" ]] || [[ $(ask 'Replace saved AdGuard password? (yes/no)' 'no') == yes ]]; then
  AG_PASS=$(secret 'Local AdGuard password')
fi
export AG_USER AG_PASS
jq -n '{username:env.AG_USER,password:env.AG_PASS}' > /etc/edge-lite/adguard-auth.json
unset AG_PASS AG_USER
chmod 600 /etc/edge-lite/adguard-auth.json
jq -r '(.username+":"+.password)|"user = "+@json' /etc/edge-lite/adguard-auth.json > "$WORK/adguard-curl.conf"
if ! curl -fsS --max-time 5 -K "$WORK/adguard-curl.conf" "$AG_URL/control/stats" | jq -e 'type=="object" and has("num_dns_queries")' >/dev/null; then
  info 'AdGuard stats authentication failed; dashboard will show unavailable. Rerun to correct credentials before configuring sync.'
fi
rm -f "$WORK/adguard-curl.conf"
jq -n --arg house "$HOUSE_NAME" --arg host "$HOSTNAME_SET" --arg localHost "$LOCAL_HOST" --arg home "$HOME_URL" --arg nvr "$NVR_URL" --arg api "$AG_URL" '{house:$house,host:$host,localHost:$localHost,homeUrl:$home,nvrUrl:$nvr,adguardApi:$api}' > "$cfg"
chmod 600 "$cfg"

# A static dashboard and a small collector: no application framework.
install -d -m 755 /var/www/edge-lite
cat > /usr/local/sbin/edge-lite-status <<'STATUS'
#!/bin/sh
set -eu
umask 077
cfg=/etc/edge-lite/dashboard.json
auth=/etc/edge-lite/adguard-auth.json
web=/var/www/edge-lite
api=$(jq -r '.adguardApi' "$cfg")
work=$(mktemp -d /run/edge-lite-status.XXXXXX)
trap 'rm -rf "$work"' EXIT
# curl config file avoids placing the password in process arguments.
jq -r '(.username+":"+.password)|"user = "+@json' "$auth" > "$work/curl.conf"
printf 'null\n' > "$work/stats"
if curl -fsS --max-time 4 -K "$work/curl.conf" "$api/control/stats" > "$work/raw" && jq -e 'type=="object" and has("num_dns_queries")' "$work/raw" >/dev/null 2>&1; then
  jq '{queries:.num_dns_queries,blocked:.num_blocked_filtering}' "$work/raw" > "$work/stats"
fi
gateway=$(ip -4 route show default | awk 'NR==1{print $3}')
router=false
[ -z "$gateway" ] || { ping -c 1 -W 1 "$gateway" >/dev/null 2>&1 && router=true; }
vpn=false
if netbird status --json 2>/dev/null | jq -e '.management.connected == true' >/dev/null 2>&1; then vpn=true; fi
dns=false
if nslookup example.com 127.0.0.1 >/dev/null 2>&1; then dns=true; fi
hardened=false
if [ -e /etc/edge-lite/netbird-only ] || [ -e /etc/edge-lite/hardened ]; then hardened=true; fi
sync=false
if rc-service edge-lite-sync status >/dev/null 2>&1; then sync=true; fi
uptime=$(cut -d. -f1 /proc/uptime)
mem=$(awk '/MemTotal:/{t=$2}/MemAvailable:/{a=$2}END{if(t>0)printf "%d",(t-a)*100/t;else print 0}' /proc/meminfo)
disk=$(df -P / | awk 'END{gsub(/%/,"",$5);print $5}')
jq -n --slurpfile cfg "$cfg" --slurpfile stats "$work/stats" --arg timestamp "$(date -u +%FT%TZ)" --arg routerIP "$gateway" --argjson router "$router" --argjson vpn "$vpn" --argjson dns "$dns" --argjson sync "$sync" --argjson hardened "$hardened" --argjson uptime "$uptime" --argjson mem "$mem" --argjson disk "$disk" '{
  house:$cfg[0].house,host:$cfg[0].host,homeUrl:$cfg[0].homeUrl,nvrUrl:$cfg[0].nvrUrl,adguardPort:($cfg[0].adguardApi|split(":")|last),
  timestamp:$timestamp,routerIP:$routerIP,router:$router,vpn:$vpn,dns:$dns,syncRunning:$sync,hardened:$hardened,uptime:$uptime,memory:$mem,disk:$disk,adguard:$stats[0]
}' > "$web/.status.tmp"
chmod 644 "$web/.status.tmp"
mv -f "$web/.status.tmp" "$web/status.json"
STATUS
chmod 755 /usr/local/sbin/edge-lite-status
cat > /usr/local/sbin/edge-lite-loop <<'LOOP'
#!/bin/sh
while :; do
  /usr/local/sbin/edge-lite-status || logger -t edge-lite 'Status collection failed'
  sleep 30
done
LOOP
chmod 755 /usr/local/sbin/edge-lite-loop
cat > /etc/init.d/edge-lite-status <<'SERVICE'
#!/sbin/openrc-run
command="/usr/local/sbin/edge-lite-loop"
supervisor=supervise-daemon
pidfile="/run/edge-lite-status.pid"
respawn_delay=5
depend(){ need net; after adguardhome netbird; }
SERVICE
chmod 755 /etc/init.d/edge-lite-status

ui_stage=$(mktemp -d /var/www/edge-lite/.ui.XXXXXX)
cat > "$ui_stage/index.html" <<'HTML'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="theme-color" content="#f5f7fa">
<title>Home network</title>
<link rel="stylesheet" href="/style.css">
<script defer src="/app.js"></script>
</head>
<body>
<main class="shell">
  <nav class="topbar"><div class="brand"><span class="brand-icon"><svg viewBox="0 0 24 24"><path d="m3 10 9-7 9 7v10H3z"/><path d="M9 20v-7h6v7"/></svg></span><span>Home network</span></div><span class="local-label">LOCAL HOME</span></nav>
  <header class="hero">
    <div><p class="eyebrow">YOUR HOME · LOCAL NETWORK</p><h1 id="house">Welcome home</h1><p class="intro">Welcome to your home network.</p><p class="updated" id="updated" role="status">Connecting to your home…</p></div>
    <div class="hero-right"><span class="pill" id="online"><i></i> <span id="onlineText">Checking</span></span><svg class="hero-art" viewBox="0 0 220 120" aria-hidden="true"><circle cx="110" cy="60" r="54"/><circle cx="110" cy="60" r="40"/><path d="m81 59 29-23 29 23v28H81z"/><path d="M102 87V68h16v19"/><circle class="node" cx="56" cy="60" r="4"/><circle class="node" cx="164" cy="60" r="4"/><circle class="node" cx="110" cy="6" r="4"/></svg></div>
  </header>
  <section aria-labelledby="quick-heading"><div class="section-head"><h2 id="quick-heading">Your shortcuts</h2><span>Everything in one place</span></div>
    <div class="shortcuts">
      <a id="home" class="shortcut primary" hidden><span class="app-icon"><svg viewBox="0 0 24 24"><rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/></svg></span><span class="arrow">↗</span><strong>Homelab Home</strong><span>Family apps and services</span></a>
      <a id="camera" class="shortcut" hidden><span class="app-icon"><svg viewBox="0 0 24 24"><rect x="3" y="6" width="12" height="12" rx="2"/><path d="m15 10 6-3v10l-6-3"/></svg></span><span class="arrow">↗</span><strong>Home cameras</strong><span>View your local recorder</span></a>
      <a id="adguard" class="shortcut" hidden><span class="app-icon green"><svg viewBox="0 0 24 24"><path d="M12 3 4 6v6c0 5 8 9 8 9s8-4 8-9V6z"/><path d="m8 12 3 3 5-6"/></svg></span><span class="arrow">↗</span><strong>AdGuard Home</strong><span>Manage DNS protection</span></a>
      <a id="routerLink" class="shortcut" hidden><span class="app-icon amber"><svg viewBox="0 0 24 24"><rect x="3" y="13" width="18" height="6" rx="2"/><path d="M7 13V7m10 6V7m-7 9h.01m4 0h.01"/></svg></span><span class="arrow">↗</span><strong>House router</strong><span>Router administration</span></a>
      <a id="netbirdLink" class="shortcut" hidden><span class="app-icon purple"><svg viewBox="0 0 24 24"><circle cx="12" cy="5" r="2"/><circle cx="5" cy="19" r="2"/><circle cx="19" cy="19" r="2"/><path d="M11 7 6 17m7-10 5 10M7 19h10"/></svg></span><span class="arrow">↗</span><strong>NetBird</strong><span>Private network console</span></a>
    </div><p id="noLinks" class="muted" hidden>No shortcuts configured yet.</p>
  </section>
  <section aria-labelledby="status-heading"><div class="section-head"><h2 id="status-heading">House status</h2><span>Refreshes every 30 seconds</span></div>
    <div class="health-grid">
      <article class="health"><span class="health-icon"><svg viewBox="0 0 24 24"><path d="M3 9a14 14 0 0 1 18 0M6 13a9 9 0 0 1 12 0m-9 4a4 4 0 0 1 6 0m-3 3h.01"/></svg></span><div><span class="label">House router</span><strong class="state" id="router">—</strong><small id="gateway">—</small></div></article>
      <article class="health"><span class="health-icon green"><svg viewBox="0 0 24 24"><path d="M12 3 4 6v6c0 5 8 9 8 9s8-4 8-9V6z"/><path d="m8 12 3 3 5-6"/></svg></span><div><span class="label">DNS protection</span><strong class="state" id="dns">—</strong><small>AdGuard Home</small></div></article>
      <article class="health"><span class="health-icon purple"><svg viewBox="0 0 24 24"><rect x="5" y="10" width="14" height="11" rx="2"/><path d="M8 10V7a4 4 0 0 1 8 0v3"/></svg></span><div><span class="label">Private network</span><strong class="state" id="vpn">—</strong><small>NetBird VPN</small></div></article>
    </div>
    <div class="details">
      <article class="panel protection"><div class="panel-head"><div><span class="eyebrow">NETWORK PROTECTION</span><h3>AdGuard statistics</h3></div><span class="mini-mark">DNS</span></div>
        <div class="numbers"><div><span class="label">DNS queries</span><strong id="queries">—</strong></div><div><span class="label">Blocked queries</span><strong id="blocked" class="green-text">—</strong></div></div>
        <div class="bar-label"><span>Blocked traffic</span><strong id="blockedRate">—</strong></div><div class="bar"><progress id="blockedBar" max="100" value="0" aria-label="Blocked traffic percentage"></progress></div><p class="muted">Current AdGuard statistics period</p>
      </article>
      <article class="panel device"><div class="panel-head"><div><span class="eyebrow">EDGE NODE</span><h3 id="deviceName">Home server</h3></div><span class="mini-mark">LOCAL</span></div>
        <div class="device-line"><span>Uptime</span><strong id="uptime">—</strong></div><div class="device-line"><span>Memory</span><strong id="memory">—</strong></div><div class="bar"><progress id="memoryBar" max="100" value="0" aria-label="Memory usage"></progress></div><div class="device-line"><span>Storage</span><strong id="disk">—</strong></div><div class="bar"><progress id="diskBar" max="100" value="0" aria-label="Disk usage"></progress></div><div class="device-line sync-line"><span>AdGuard sync service</span><strong class="state" id="sync">—</strong></div><small>Service state, not last successful sync.</small>
      </article>
    </div>
  </section>
  <footer><span>Alpine Linux · Edge Lite</span><span>Private by design · Runs locally</span></footer>
</main>
</body></html>
HTML
cat > "$ui_stage/style.css" <<'CSS'
:root{color-scheme:light dark;--bg:#f5f7fa;--surface:#fff;--text:#192432;--muted:#667487;--border:#e3e8ef;--accent:#4169b2;--hero:#eaf0fc;--hero-line:#b3c5ea;--green:#16805d;--green-bg:#e7f4ed;--blue-bg:#eaf0fd;--purple:#7454a6;--purple-bg:#f0ebfa;--amber:#a66a20;--amber-bg:#fbf1e3;--track:#e7edf3;--warn:#a56819;--shadow:0 2px 8px #253a5310}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:15px/1.5 system-ui,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}a{color:inherit;text-decoration:none}button,a{-webkit-tap-highlight-color:transparent}svg{width:24px;height:24px;fill:none;stroke:currentColor;stroke-width:1.7;stroke-linecap:round;stroke-linejoin:round}[hidden]{display:none!important}
.shell{max-width:1180px;margin:auto;padding:24px clamp(16px,4vw,48px) 24px}.topbar,.brand,.section-head,.panel-head,.bar-label,.device-line,footer{display:flex;align-items:center;justify-content:space-between;gap:12px}.topbar{margin-bottom:23px}.brand{justify-content:flex-start;font-weight:700;font-size:16px;letter-spacing:-.02em}.brand-icon,.app-icon,.health-icon{display:grid;place-items:center;border-radius:13px;color:var(--accent);background:var(--blue-bg);width:44px;height:44px;flex-shrink:0}.brand-icon{background:var(--accent);color:white;width:36px;height:36px;border-radius:11px}.brand-icon svg{width:21px;height:21px}.local-label,.eyebrow{font-size:10px;letter-spacing:.13em;font-weight:750;color:var(--muted)}.hero{display:flex;justify-content:space-between;gap:20px;align-items:center;min-height:200px;padding:clamp(22px,4vw,38px);border:1px solid var(--hero-line);border-radius:24px;background:var(--hero);margin-bottom:32px;overflow:hidden}.hero .eyebrow{color:var(--accent);margin:0 0 10px}.hero h1{font-size:clamp(32px,5vw,49px);letter-spacing:-.045em;line-height:1.1;margin:0 0 10px;overflow-wrap:anywhere}.intro{font-size:16px;margin:0;color:var(--muted)}.updated{font-size:12px;margin:20px 0 0;color:var(--muted)}.hero-right{align-self:stretch;display:flex;flex-direction:column;align-items:flex-end;justify-content:space-between}.pill{display:flex;align-items:center;gap:7px;background:var(--surface);border:1px solid var(--border);border-radius:100px;padding:7px 12px;white-space:nowrap;font-size:12px;font-weight:650}.pill i{width:8px;height:8px;border-radius:50%;background:var(--muted)}.pill.good i{background:var(--green)}.hero-art{width:176px;height:96px;color:var(--hero-line);stroke-width:1.3}.hero-art .node{fill:var(--accent);stroke:none}.section-head{margin:0 0 13px;align-items:baseline}.section-head h2{font-size:20px;letter-spacing:-.025em;margin:0}.section-head>span{font-size:12px;color:var(--muted)}.shortcuts{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:12px;margin-bottom:32px}.shortcut,.health,.panel{background:var(--surface);border:1px solid var(--border);border-radius:17px;box-shadow:var(--shadow)}.shortcut{position:relative;padding:17px;min-height:150px;display:flex;flex-direction:column;align-items:flex-start;transition:transform .15s,border-color .15s}.shortcut:hover,.shortcut:focus-visible{transform:translateY(-2px);border-color:var(--accent);outline:2px solid transparent}.shortcut strong{font-size:16px;letter-spacing:-.015em;margin:14px 0 3px}.shortcut>span:last-child{font-size:12px;color:var(--muted)}.shortcut.primary{border-color:var(--hero-line);background:var(--hero)}.primary .app-icon{background:var(--accent);color:#fff}.arrow{position:absolute;top:16px;right:17px;color:var(--muted);font-size:18px}.green{background:var(--green-bg);color:var(--green)}.purple{background:var(--purple-bg);color:var(--purple)}.amber{background:var(--amber-bg);color:var(--amber)}.health-grid{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:12px;margin-bottom:12px}.health{display:flex;gap:13px;align-items:center;padding:16px;min-width:0}.health-icon{width:40px;height:40px;border-radius:12px}.health-icon svg{width:21px;height:21px}.health>div{min-width:0}.label{display:block;color:var(--muted);font-size:12px}.health strong{display:block;font-size:17px;overflow-wrap:anywhere}.health small,.device small{display:block;color:var(--muted);font-size:11px;overflow-wrap:anywhere}.state{color:var(--muted)}.state.good,.green-text,.pill.good{color:var(--green)}.state.warn{color:var(--warn)}.details{display:grid;grid-template-columns:1.15fr 1fr;gap:12px}.panel{padding:22px;min-width:0}.panel h3{font-size:19px;margin:4px 0 0;letter-spacing:-.025em;overflow-wrap:anywhere}.mini-mark{font-size:10px;color:var(--muted);border:1px solid var(--border);border-radius:6px;padding:4px 7px;letter-spacing:.08em;white-space:nowrap}.numbers{display:grid;grid-template-columns:1fr 1fr;gap:14px;margin:24px 0}.numbers strong{display:block;font-size:clamp(22px,3.5vw,36px);line-height:1.2;font-variant-numeric:tabular-nums;letter-spacing:-.04em;overflow-wrap:anywhere;margin-top:6px}.bar-label,.device-line{font-size:12px;color:var(--muted)}.bar-label strong,.device-line strong{color:var(--text);font-variant-numeric:tabular-nums}.bar{margin:7px 0;height:8px;border-radius:20px;background:var(--track);overflow:hidden}progress{appearance:none;width:100%;height:100%;display:block;border:none;background:transparent;color:var(--accent)}progress::-webkit-progress-bar{background:transparent}progress::-webkit-progress-value{background:var(--accent);border-radius:20px}progress::-moz-progress-bar{background:var(--accent);border-radius:20px}.protection progress::-webkit-progress-value{background:var(--green)}.protection progress::-moz-progress-bar{background:var(--green)}.muted{color:var(--muted);font-size:12px}.device .panel-head{margin-bottom:16px}.device-line{margin-top:10px}.device-line .state.good{color:var(--green)}.device-line .state.warn{color:var(--warn)}.sync-line{border-top:1px solid var(--border);padding-top:12px;margin-top:15px}footer{font-size:11px;color:var(--muted);margin-top:24px;flex-wrap:wrap}
@media(prefers-color-scheme:dark){:root{--bg:#10151d;--surface:#19212c;--text:#e9eef5;--muted:#9aaabd;--border:#2b3746;--accent:#a2bfff;--hero:#202d47;--hero-line:#405578;--green:#79d5ac;--green-bg:#233d36;--blue-bg:#263751;--purple:#bfa5ee;--purple-bg:#372e4b;--amber:#e7b879;--amber-bg:#403626;--track:#303d4d;--warn:#e7b879;--shadow:none}.brand-icon,.primary .app-icon{color:#172641}}
@media(max-width:760px){.health-grid{grid-template-columns:1fr}.health{padding:12px 16px}.details{grid-template-columns:1fr}.hero-art{width:110px;height:70px}.shortcuts{grid-template-columns:repeat(2,minmax(0,1fr))}}@media(max-width:440px){.shell{padding:16px 14px}.hero{min-height:170px;padding:19px;gap:8px}.hero-right{justify-content:flex-start}.hero-art{display:none}.hero h1{font-size:29px}.intro{font-size:13px}.pill{font-size:11px;padding:5px 8px}.section-head>span{font-size:10px}.shortcut{padding:14px;min-height:140px}.shortcut strong{font-size:15px}.panel{padding:17px}}@media(prefers-reduced-motion:reduce){*{transition:none!important}}
CSS
cat > "$ui_stage/app.js" <<'JS'
'use strict';
const el=id=>document.getElementById(id);
const set=(id,value)=>{el(id).textContent=value;};
function link(id,value){const a=el(id);try{const u=new URL(value);if(!['http:','https:'].includes(u.protocol)||u.username||u.password)throw Error();a.href=u.href;a.hidden=false;}catch{a.hidden=true;}}
function state(id,value,yes,no){const n=el(id);set(id,value?yes:no);n.classList.toggle('good',value===true);n.classList.toggle('warn',value===false);}
function online(ok,label){set('onlineText',label);el('online').classList.toggle('good',ok);}
function number(n){return Number.isFinite(n)?n.toLocaleString():'—';}
function percent(id,bar,n){const valid=Number.isFinite(n)&&n>=0&&n<=100;set(id,valid?Math.round(n)+'%':'—');el(bar).value=valid?n:0;}
function uptime(n){if(!Number.isFinite(n))return '—';const d=Math.floor(n/86400),h=Math.floor(n%86400/3600),m=Math.floor(n%3600/60);return d?d+'d '+h+'h':h?h+'h '+m+'m':m+'m';}
const isVPN=/^100\.(6[4-9]|[789][0-9]|1[01][0-9]|12[0-7])\./.test(location.hostname)||location.hostname.endsWith('.netbird.cloud');
async function refresh(){try{
 const r=await fetch('/status.json',{cache:'no-store'});if(!r.ok)throw Error();const s=await r.json();
 const age=Date.now()-Date.parse(s.timestamp);if(!Number.isFinite(age)||age>120000||age< -120000)throw Error();
 set('house',s.house||'Welcome home');document.title=(s.house||'Home')+' · Home network';set('updated','Last updated '+new Date(s.timestamp).toLocaleTimeString([], {hour:'2-digit',minute:'2-digit'}));online(true,'Online');
 link('home',s.homeUrl);link('camera',s.nvrUrl);
 const ag=new URL(location.href);ag.port=s.adguardPort;ag.pathname='/';ag.search='';ag.hash='';
 link('adguard',!s.hardened||isVPN?ag.href:null);
 link('routerLink',/^(\d{1,3}\.){3}\d{1,3}$/.test(s.routerIP||'')?'http://'+s.routerIP+'/':null);
 link('netbirdLink','https://app.netbird.io/');
 el('noLinks').hidden=Array.from(document.querySelectorAll('.shortcut')).some(a=>!a.hidden);
 state('router',s.router,'Reachable','No ping reply');set('gateway',s.routerIP||'Unknown');state('dns',s.dns,'Responding','Unavailable');state('vpn',s.vpn,'Connected','Offline');
 set('queries',number(s.adguard?.queries));set('blocked',number(s.adguard?.blocked));
 const q=s.adguard?.queries,b=s.adguard?.blocked;percent('blockedRate','blockedBar',Number.isFinite(q)&&Number.isFinite(b)&&q>0?100*b/q:NaN);
 set('deviceName',s.host||'Home server');set('uptime',uptime(s.uptime));percent('memory','memoryBar',s.memory);percent('disk','diskBar',s.disk);state('sync',s.syncRunning,'Running','Not running');
 }catch{online(false,'Status unavailable');set('updated','No fresh data. Retrying automatically.');for(const id of ['router','dns','vpn','sync','queries','blocked','gateway','uptime']){set(id,'—');el(id).classList.remove('good','warn');}for(const [id,bar] of [['memory','memoryBar'],['disk','diskBar'],['blockedRate','blockedBar']])percent(id,bar,NaN);}}
refresh();setInterval(refresh,30000);
JS
chmod 644 "$ui_stage/index.html" "$ui_stage/style.css" "$ui_stage/app.js"
for asset in index.html style.css app.js; do mv -f "$ui_stage/$asset" "/var/www/edge-lite/$asset"; done
rmdir "$ui_stage"
# Dedicated static nginx instance. Never exposes secrets or an admin API.
cat > /etc/edge-lite/nginx.conf <<'NGINX'
user nginx;
daemon off;
worker_processes 1;
pid /run/edge-lite-nginx.pid;
error_log stderr warn;
events { worker_connections 128; }
http {
  include /etc/nginx/mime.types;
  access_log off;
  server_tokens off;
  server {
    listen 0.0.0.0:80;
    root /var/www/edge-lite;
    add_header X-Content-Type-Options nosniff always;
    add_header Content-Security-Policy "default-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'" always;
    location = / { try_files /index.html =404; }
    location = /index.html { }
    location = /app.js { }
    location = /style.css { }
    location = /status.json { add_header Cache-Control "no-store"; }
    location / { return 404; }
  }
}
NGINX
cat > /etc/init.d/edge-lite-web <<'SERVICE'
#!/sbin/openrc-run
command="/usr/sbin/nginx"
command_args="-c /etc/edge-lite/nginx.conf"
supervisor=supervise-daemon
pidfile="/run/edge-lite-web.pid"
respawn_delay=5
depend(){ need net edge-firewall; after edge-lite-status; }
SERVICE
chmod 755 /etc/init.d/edge-lite-web
# Nginx workers only need the public static root, not /etc/edge-lite.
nginx -t -c /etc/edge-lite/nginx.conf
if [[ -e /etc/init.d/edge-dashboard ]]; then
  rc-service edge-dashboard stop || true
  rc-update del edge-dashboard default || true
fi
rc-update add edge-lite-status default
rc-service edge-lite-status restart
rc-update add edge-lite-web default
rc-service edge-lite-web restart
rc-update add dbus default
rc-service dbus status >/dev/null 2>&1 || rc-service dbus start
# Use Avahi's actual host name; constrain discovery to the chosen LAN.
if grep -q '^[#[:space:]]*allow-interfaces=' /etc/avahi/avahi-daemon.conf; then
  sed -i "s/^[#[:space:]]*allow-interfaces=.*/allow-interfaces=$LAN_IF/" /etc/avahi/avahi-daemon.conf
else
  sed -i "/^\[server\]/a allow-interfaces=$LAN_IF" /etc/avahi/avahi-daemon.conf
fi
if grep -q '^[#[:space:]]*host-name=' /etc/avahi/avahi-daemon.conf; then
  sed -i "s/^[#[:space:]]*host-name=.*/host-name=$LOCAL_HOST/" /etc/avahi/avahi-daemon.conf
else
  sed -i "/^\[server\]/a host-name=$LOCAL_HOST" /etc/avahi/avahi-daemon.conf
fi
rc-update add avahi-daemon default
rc-service avahi-daemon restart
curl -fsS --max-time 5 "http://$LAN_IP/" >/dev/null || fail 'Dashboard HTTP check failed.'
printf '\nReady: http://%s.local/ or http://%s/\nBackups: %s\n' "$LOCAL_HOST" "$LAN_IP" "$BACKUP"
printf 'Remote administration: netbird ssh %s@NETBIRD_IP\n' "$ADMIN_USER"
printf 'Reserve an IP on the destination router, reboot after moving, test DNS, and only then change DHCP DNS. NetBird access policies are configured in the management console.\n'
# Low-frequency restart checks, with no reboot loops or package upgrades.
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
rc-update add crond default
rc-service crond status >/dev/null 2>&1 || rc-service crond start
# Install the same migration helper used for existing household nodes.
cat > /usr/local/sbin/edge-netbird-only <<'NETBIRD_ONLY'
#!/bin/sh
# Migrate an installed Edge Lite node without restarting NetBird.
set -eu
umask 077
[ "$(id -u)" = 0 ] && [ -f /etc/alpine-release ] || { echo 'Run as root on Alpine.' >&2; exit 1; }
state=/etc/edge-lite
[ -s "$state/dashboard.json" ] || { echo 'Edge Lite configuration not found.' >&2; exit 1; }
status=$(netbird status | sed "s/$(printf '\\033')\\[[0-9;]*[[:alpha:]]//g")
printf '%s\n' "$status" | grep -Eq '^Management: Connected[[:space:]]*$' || { echo 'NetBird is not connected. No changes made.' >&2; exit 1; }
printf '%s\n' "$status" | grep -Eiq '^[[:space:]]*SSH Server:[[:space:]]*Enabled([[:space:]]|$)' || { echo 'Could not verify NetBird SSH is enabled. No changes made.' >&2; printf '%s\n' "$status" | grep -i 'SSH Server' >&2 || true; exit 1; }
ip link show wt0 >/dev/null
echo 'Keep your existing session and physical console available.'
echo 'First verify netbird ssh USER@NETBIRD_IP and doas id from your Windows PC.'
echo 'This disables OpenSSH and LAN administration, but leaves NetBird running.'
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
lan_ports="53, 80"
# Preserve existing OpenSSH access until the owner has tested NetBird SSH.
if [ ! -e /etc/edge-lite/netbird-only ] && [ -e /etc/init.d/sshd ]; then
  lan_ports="22, 53, 80, 3000"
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
NETBIRD_ONLY
chmod 755 /usr/local/sbin/edge-netbird-only
if [[ ! -e /etc/edge-lite/netbird-only ]]; then
  info 'Test NetBird SSH and doas id from another terminal before finalising access.'
  if ! /usr/local/sbin/edge-netbird-only; then
    info 'NetBird-only finalisation deferred. Run edge-netbird-only after testing.'
  fi
fi
# Optional local pull sync. Only filtering policy by default; never clone DHCP.
if [[ $(ask 'Configure AdGuard pull-sync from House 3 over NetBird? (yes/no)' 'no') == yes ]]; then
  origin=$(ask 'Main AdGuard URL using its NetBird IPv4 (http://100.x.x.x:3000)' '')
  [[ "$origin" =~ ^https?://(100\.([0-9]+)\.[0-9]+\.[0-9]+):[0-9]+$ ]] || fail 'Use a direct NetBird IPv4 and port.'
  second="${BASH_REMATCH[2]}"
  ((10#$second >= 64 && 10#$second <= 127)) || fail 'Not a NetBird CGNAT IP.'
  origin_ip="${BASH_REMATCH[1]}"
  if ! ip route get "$origin_ip" | grep -q 'dev wt0'; then
    info 'Origin not routed through wt0. Dashboard is ready; complete NetBird policies and rerun to configure sync.'
    exit 0
  fi
  origin_user=$(ask 'Main AdGuard username' 'admin')
  origin_pass=$(secret 'Main AdGuard password')
  [[ -n "$origin_pass" ]] || fail 'Missing main AdGuard password.'
  if [[ ! -x /usr/local/bin/adguardhome-sync ]]; then
    curl -fsSL --retry 2 --max-time 120 https://github.com/bakito/adguardhome-sync/releases/download/v0.10.2/adguardhome-sync_0.10.2_linux_amd64.tar.gz -o "$WORK/sync.tgz"
    printf '%s  %s\n' '60dc3a56e480421168d5058559a4dea0c1e6a70e41a008e17c4ea6b2f971e863' "$WORK/sync.tgz" | sha256sum -c -
    mkdir "$WORK/sync"
    tar -xzf "$WORK/sync.tgz" -C "$WORK/sync"
    sync_bin=$(find "$WORK/sync" -type f -name adguardhome-sync -print -quit)
    [[ -n "$sync_bin" ]] || fail 'Sync binary not found.'
    install -m 755 "$sync_bin" /usr/local/bin/adguardhome-sync
  fi
  # Validate both endpoints before enabling one-way sync.
  export origin_pass origin_user origin AG_URL
  jq -nr '(env.origin_user+":"+env.origin_pass)|"user = "+@json' > "$WORK/origin-curl.conf"
  jq -r '(.username+":"+.password)|"user = "+@json' /etc/edge-lite/adguard-auth.json > "$WORK/local-curl.conf"
  if ! curl -fsS --max-time 10 -K "$WORK/origin-curl.conf" "$origin/control/status" | jq -e 'type=="object" and has("running")' >/dev/null ||
     ! curl -fsS --max-time 5 -K "$WORK/local-curl.conf" "$AG_URL/control/status" | jq -e 'type=="object" and has("running")' >/dev/null; then
    info 'Sync deferred: check NetBird access and both AdGuard credentials, then rerun.'
    exit 0
  fi
  rm -f "$WORK/origin-curl.conf" "$WORK/local-curl.conf"
  jq -n --slurpfile local /etc/edge-lite/adguard-auth.json '{
    cron:"*/15 * * * *",runOnStart:true,continueOnError:true,api:{port:0},
    origin:{url:env.origin,username:env.origin_user,password:env.origin_pass},
    replica:{url:env.AG_URL,username:$local[0].username,password:$local[0].password,autoSetup:false},
    features:{dns:{accessLists:false,serverConfig:false,rewrites:false},dhcp:{serverConfig:false,staticLeases:false},generalSettings:false,protectionStatus:false,queryLogConfig:false,statsConfig:false,clientSettings:false,services:true,filters:{blacklist:true,whitelist:true,userRules:true},theme:false,tlsConfig:false}
  }' > /etc/edge-lite/sync.json
  unset origin_pass origin_user
  chmod 600 /etc/edge-lite/sync.json
  cat > /etc/init.d/edge-lite-sync <<'SERVICE'
#!/sbin/openrc-run
command="/usr/local/bin/adguardhome-sync"
command_args="run --config /etc/edge-lite/sync.json"
supervisor=supervise-daemon
pidfile="/run/edge-lite-sync.pid"
respawn_delay=30
depend(){ need net; after netbird adguardhome; }
SERVICE
  chmod 755 /etc/init.d/edge-lite-sync
  rc-update add edge-lite-sync default
  rc-service edge-lite-sync restart
fi


