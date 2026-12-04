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
apk add --no-cache curl ca-certificates jq iproute2 openssh doas nftables libcap-setcap libcap-getcap bind-tools avahi avahi-tools dbus nginx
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
ADMIN_USER=$(ask 'Existing SSH administrator' 'keiki')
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
admin_home=$(awk -F: -v u="$ADMIN_USER" '$1==u{print $6}' /etc/passwd)
admin_group=$(id -gn "$ADMIN_USER")
# Default to the owner's public keys; set EDGE_SSH_KEY_URL="" to keep existing keys only.
key_url="${EDGE_SSH_KEY_URL-https://github.com/MStoffberg.keys}"
if [[ -n "$key_url" ]]; then info "Importing SSH public keys from $key_url"; fi
if [[ -n "$key_url" ]]; then
  [[ "$key_url" == https://* ]] || fail 'HTTPS public key URL required.'
  curl -fsSL --max-time 30 "$key_url" -o "$WORK/keys"
  [[ -s "$WORK/keys" ]] || fail 'No keys downloaded.'
  while IFS= read -r key || [[ -n "$key" ]]; do
    [[ -z "$key" ]] || printf '%s\n' "$key" | ssh-keygen -lf - >/dev/null || fail 'Invalid public key.'
  done < "$WORK/keys"
  install -d -m 700 -o "$ADMIN_USER" -g "$admin_group" "$admin_home/.ssh"
  touch "$admin_home/.ssh/authorized_keys"
  while IFS= read -r key || [[ -n "$key" ]]; do
    [[ -z "$key" ]] || grep -Fxq -- "$key" "$admin_home/.ssh/authorized_keys" || printf '%s\n' "$key" >> "$admin_home/.ssh/authorized_keys"
  done < "$WORK/keys"
  chown "$ADMIN_USER:$admin_group" "$admin_home/.ssh/authorized_keys"
  chmod 600 "$admin_home/.ssh/authorized_keys"
fi
rc-update add sshd default
rc-service sshd status >/dev/null 2>&1 || rc-service sshd start

# Install the staged hardening helper before applying the firewall.
cat > /usr/local/sbin/edge-harden <<'EDGE_HARDEN'
#!/bin/sh
# Staged hardening: keep the existing session and verify a second OpenSSH login.
set -eu
umask 077
[ "$(id -u)" = 0 ] || { echo 'Run as root.' >&2; exit 1; }
state=/etc/edge-lite
pending="$state/hardening-pending"
confirmed="$state/hardened"
backup="$state/sshd_config.before-hardening"
config=/etc/ssh/sshd_config
live=/run/edge-hardening-active
guard=edge_admin_guard
remove_guard(){
  if nft list table inet "$guard" >/dev/null 2>&1; then nft delete table inet "$guard"; fi
}
apply_guard(){
  if [ ! -e "$confirmed" ] && [ ! -e "$pending" ]; then remove_guard; return; fi
  port=3000
  if [ -s "$state/dashboard.json" ]; then
    port=$(jq -r '.adguardApi | split(":") | last' "$state/dashboard.json")
  fi
  case "$port" in ''|*[!0-9]*) echo 'Invalid AdGuard admin port.' >&2; return 1;; esac
  [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || return 1
  adminports="22, 3000"
  case "$port" in 22|80|3000) ;; *) adminports="$adminports, $port";; esac
  [ "$port" != 80 ] || { echo 'AdGuard admin must not share the public family dashboard port 80.' >&2; return 1; }
  tmp=$(mktemp /run/edge-guard.XXXXXX)
  if nft list table inet "$guard" >/dev/null 2>&1; then echo "delete table inet $guard" > "$tmp"; fi
  cat >> "$tmp" <<RULES
table inet $guard {
 chain input {
  type filter hook input priority 10; policy accept;
  iifname "lo" accept
  ct state invalid drop
  ct state established,related accept
  iifname "wt0" accept comment "NetBird manages trusted peer access"
  iifname != "wt0" tcp dport { $adminports } drop
 }
}
RULES
  if nft -c -f "$tmp" && nft -f "$tmp"; then rm -f "$tmp"; else rm -f "$tmp"; return 1; fi
}
reload_ssh(){
  /usr/sbin/sshd -t && { rc-service sshd reload || rc-service sshd restart; }
}
rollback(){
  # Atomic claim prevents a simultaneous confirmation and timed rollback.
  if [ "$#" -gt 0 ] && [ "$(cat "$pending" 2>/dev/null || true)" != "$1" ]; then return 0; fi
  if ! mv "$pending" "$state/hardening-rolling-back" 2>/dev/null; then return 0; fi
  cp -p "$backup" "$config"
  rm -f "$confirmed" "$live"
  remove_guard
  reload_ssh
  rm -f "$state/hardening-rolling-back"
  logger -t edge-harden 'Hardening rolled back'
  echo 'Previous SSH and firewall access restored.'
}
case "${1:-}" in
  apply)
    # Reboot during an unconfirmed change restores the previous SSH settings.
    if [ -e "$pending" ] && [ ! -e "$live" ]; then rollback; fi
    apply_guard
    ;;
  start)
    [ ! -e "$confirmed" ] || { echo 'Already hardened.'; apply_guard; exit 0; }
    [ ! -e "$pending" ] && [ ! -e "$state/hardening-rolling-back" ] || { echo 'An earlier attempt is pending. Use rollback first.'; exit 1; }
    user="${2:-keiki}"
    id "$user" >/dev/null 2>&1 && [ "$user" != root ] || { echo 'Specify an existing non-root administrator.'; exit 1; }
    home=$(awk -F: -v u="$user" '$1==u{print $6}' /etc/passwd)
    [ -s "$home/.ssh/authorized_keys" ] || { echo 'No administrator authorized_keys; configure a key first.'; exit 1; }
    ip link show wt0 >/dev/null 2>&1 || { echo 'NetBird interface is not up.'; exit 1; }
    netbird status --json | jq -e '.management.connected == true' >/dev/null || { echo 'NetBird management not connected.'; exit 1; }
    echo "Before proceeding, test OpenSSH from a separate NetBird-connected computer: ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no $user@NETBIRD_IP"
    echo 'Keep your current session open. You have 5 minutes to confirm from a fresh key-based SSH session. Do not reboot while testing.'
    printf 'Type HARDEN after testing: '
    read -r answer
    [ "$answer" = HARDEN ] || exit 0
    # Reject custom Match sections rather than silently ignoring their overrides.
    if grep -Eiq '^[[:space:]]*Match[[:space:]]' "$config" /etc/ssh/sshd_config.d/*.conf 2>/dev/null; then
      echo 'Custom SSH Match rules found; review manually before hardening.' >&2; exit 1
    fi
    cp -p "$config" "$backup"
    candidate=$(mktemp /etc/ssh/edge-sshd.XXXXXX)
    {
      printf '%s\n' '# Edge Lite managed hardening' 'PermitRootLogin no' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'PubkeyAuthentication yes' 'AuthenticationMethods publickey' 'PermitEmptyPasswords no' 'MaxAuthTries 3'
      cat "$config"
    } > "$candidate"
    if ! /usr/sbin/sshd -t -f "$candidate"; then rm -f "$candidate"; exit 1; fi
    effective=$(/usr/sbin/sshd -T -f "$candidate")
    for rule in 'permitrootlogin no' 'passwordauthentication no' 'kbdinteractiveauthentication no' 'pubkeyauthentication yes' 'authenticationmethods publickey'; do
      if ! printf '%s\n' "$effective" | grep -Fxq "$rule"; then rm -f "$candidate"; echo "Effective SSH setting mismatch: $rule" >&2; exit 1; fi
    done
    chmod 600 "$candidate"
    token=$(od -An -N16 -tx1 /dev/urandom | tr -d '[:space:]')
    printf '%s\n' "$token" > "$pending"
    touch "$live"
    # Arm the independent rollback before changing access.
    nohup /bin/sh -c 'sleep 300; /usr/local/sbin/edge-harden rollback "$1"' edge-rollback "$token" </dev/null >> /var/log/edge-harden.log 2>&1 &
    if ! mv "$candidate" "$config" || ! reload_ssh || ! apply_guard; then rollback; exit 1; fi
    echo 'Temporary hardened policy active.'
    echo 'Open a NEW NetBird OpenSSH session using your public key, then run:'
    echo '  doas /usr/local/sbin/edge-harden confirm'
    echo 'If it fails, leave the existing session open and wait for rollback, or run edge-harden rollback.'
    ;;
  confirm)
    [ -e "$pending" ] || { echo 'No pending hardening.'; exit 1; }
    echo 'Confirm only from a newly tested OpenSSH public-key session over NetBird.'
    printf 'Type CONFIRM: '
    read -r answer
    [ "$answer" = CONFIRM ] || exit 0
    mv "$pending" "$confirmed"
    rm -f "$live"
    apply_guard
    echo 'Hardening is now persistent.'
    ;;
  rollback) shift; rollback "$@" ;;
  disable)
    if [ -e "$pending" ]; then rollback; exit; fi
    [ -e "$confirmed" ] || exit 0
    cp -p "$backup" "$config"
    rm -f "$confirmed" "$live"
    remove_guard
    reload_ssh
    echo 'Hardening disabled.'
    ;;
  *) echo 'Usage: edge-harden start [admin-user] | confirm | rollback | disable | apply'; exit 2 ;;
esac
EDGE_HARDEN
chmod 755 /usr/local/sbin/edge-harden

# Firewall rebuilt from the current LAN on every boot, no fixed address.
cat > /usr/local/sbin/edge-lite-firewall <<'FIREWALL'
#!/bin/sh
set -eu
iface=$(ip -4 route show default | awk 'NR==1{for(i=1;i<=NF;i++)if($i=="dev"){print $(i+1);exit}}')
subnet=$(ip -4 route show dev "$iface" scope link | awk '$1 ~ /^[0-9.]+\/[0-9]+$/ {print $1;exit}')
[ -n "$subnet" ] || exit 1
case "$iface" in *[!a-zA-Z0-9_.-]*|'') exit 1;; esac
case "$subnet" in *[!0-9./]*|'') exit 1;; esac
tmp=$(mktemp /run/edge-lite-nft.XXXXXX)
trap 'rm -f "$tmp"' EXIT
if nft list table inet edge_input >/dev/null 2>&1; then echo 'delete table inet edge_input' > "$tmp"; fi
cat >> "$tmp" <<RULES
table inet edge_input {
 chain input {
  type filter hook input priority -5; policy drop;
  iifname "lo" accept
  ct state established,related accept
  ct state invalid drop
  ip protocol icmp accept
  meta l4proto ipv6-icmp accept
  iifname "$iface" udp sport 67 udp dport 68 accept
  udp dport 51820 accept
  iifname "$iface" ip saddr $subnet tcp dport { 22, 53, 80, 3000 } accept
  iifname "$iface" ip saddr $subnet udp dport { 53, 5353 } accept
  iifname "wt0" accept comment "NetBird manages trusted peer access"
 }
}
RULES
nft -c -f "$tmp"
nft -f "$tmp"
/usr/local/sbin/edge-harden apply
FIREWALL
chmod 755 /usr/local/sbin/edge-lite-firewall
cat > /etc/init.d/edge-firewall <<'SERVICE'
#!/sbin/openrc-run
description="Edge node LAN/VPN host firewall"
depend(){ need net; before netbird edge-lite-web; }
start(){ ebegin "Applying edge firewall"; /usr/local/sbin/edge-lite-firewall; eend $?; }
stop(){ ebegin "Removing edge firewall"; nft delete table inet edge_input 2>/dev/null || true; nft delete table inet edge_admin_guard 2>/dev/null || true; eend 0; }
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
  netbird up --dns-resolver-address "$NB_DNS_RESOLVER" || fail 'Could not reconfigure NetBird DNS; existing enrolment preserved.'
  for _ in $(seq 1 20); do
    if ! netbird_owns_dns53; then break; fi
    sleep 1
  done
  if netbird_owns_dns53; then
    fail 'NetBird still holds port 53. From local console or LAN SSH, run: netbird down && netbird up --dns-resolver-address 127.0.0.1:5053; then rerun this installer.'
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
    printf '\nManual fallback: open a NEW terminal on your PC and run:\n'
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
      netbird up --setup-key-file "$WORK/netbird-key" --hostname "$HOSTNAME_SET" --dns-resolver-address "$NB_DNS_RESOLVER" || info 'NetBird enrolment failed; retry later.'
    else
      NB_SETUP_KEY="$(cat "$WORK/netbird-key")" netbird up --hostname "$HOSTNAME_SET" --dns-resolver-address "$NB_DNS_RESOLVER" || info 'NetBird enrolment failed; retry later.'
    fi
    rm -f "$WORK/netbird-key"
  fi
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
/usr/local/sbin/edge-harden apply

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
if [ -e /etc/edge-lite/hardened ] || [ -e /etc/edge-lite/hardening-pending ]; then hardened=true; fi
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

cat > /var/www/edge-lite/index.html <<'HTML'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Home</title><link rel="stylesheet" href="/style.css"><script defer src="/app.js"></script></head>
<body><main><header><div><p class="eyebrow">YOUR HOME · LOCAL NETWORK</p><h1 id="house">Welcome home</h1><p id="updated" role="status">Connecting to your home…</p></div><span id="online" class="pill">Checking</span></header>
<section aria-label="Quick links" class="links"><a id="home" class="card link" hidden><span>⌂</span><strong>Homelab Home</strong><small>Family apps and services</small></a><a id="camera" class="card link" hidden><span>◉</span><strong>Home cameras</strong><small>Open your local recorder</small></a><a id="adguard" class="card link" hidden><span>◇</span><strong>AdGuard Home</strong><small>DNS and protection settings</small></a></section>
<h2>House status</h2><section class="stats"><article class="card"><small>Router</small><strong id="router">—</strong><small id="gateway"></small></article><article class="card"><small>DNS protection</small><strong id="dns">—</strong></article><article class="card"><small>Private network</small><strong id="vpn">—</strong></article><article class="card"><small>DNS queries</small><strong id="queries">—</strong></article><article class="card"><small>Blocked queries</small><strong id="blocked">—</strong></article><article class="card"><small>Sync service</small><strong id="sync">—</strong><small>Service status, not last sync result</small></article></section>
<footer id="device">Waiting for device status</footer></main></body></html>
HTML
cat > /var/www/edge-lite/style.css <<'CSS'
:root{color-scheme:light dark;--bg:#f4f6f4;--card:#fff;--ink:#17271e;--muted:#65736b;--line:#dde5df;--accent:#24794a}*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.5 system-ui,sans-serif}main{max-width:950px;margin:auto;padding:clamp(20px,5vw,52px)}header{display:flex;justify-content:space-between;align-items:flex-start;gap:15px;margin-bottom:32px}.eyebrow{font-size:11px;letter-spacing:.13em;font-weight:700;color:var(--accent)}h1{font-size:clamp(30px,6vw,48px);line-height:1.12;margin:8px 0}h2{font-size:18px;margin:32px 0 12px}p,small,footer{color:var(--muted)}.links,.stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(165px,1fr));gap:12px}.card{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:20px;min-width:0}.card strong,.card small{display:block}.card strong{font-size:21px;margin:6px 0;overflow-wrap:anywhere}.link{text-decoration:none;color:inherit;transition:border-color .15s}.link:hover,.link:focus-visible{border-color:var(--accent)}.link span{display:block;color:var(--accent);font-size:26px}.link[hidden]{display:none}.pill{white-space:nowrap;border:1px solid var(--line);background:var(--card);padding:6px 12px;border-radius:30px;font-size:12px}.good{color:var(--accent)}footer{margin-top:25px;font-size:12px}@media(prefers-color-scheme:dark){:root{--bg:#121b16;--card:#1d2921;--ink:#eff6f0;--muted:#a8b7ae;--line:#34443a;--accent:#85d5a2}}@media(max-width:420px){header{display:block}.links,.stats{grid-template-columns:repeat(2,minmax(0,1fr))}.card{padding:14px}.card strong{font-size:17px}}
CSS
cat > /var/www/edge-lite/app.js <<'JS'
'use strict';
const el=id=>document.getElementById(id);
const set=(id,v)=>{el(id).textContent=v;};
function link(id,url){const a=el(id);try{const u=new URL(url);if(!['http:','https:'].includes(u.protocol))throw Error();a.href=u.href;a.hidden=false;}catch{a.hidden=true;}}
function state(id,value,yes,no){set(id,value?yes:no);el(id).classList.toggle('good',!!value);}
async function refresh(){try{
 const r=await fetch('/status.json',{cache:'no-store'});if(!r.ok)throw Error();const s=await r.json();
 if(!s.timestamp||Date.now()-Date.parse(s.timestamp)>120000)throw Error('stale');
 set('house',s.house);set('updated','Updated '+new Date(s.timestamp).toLocaleTimeString());state('online',true,'Node online','Offline');
 link('home',s.homeUrl);link('camera',s.nvrUrl);const ag=new URL(location.href);ag.port=s.adguardPort;ag.pathname='/';ag.search='';ag.hash='';if(!s.hardened || /^100\.(6[4-9]|[789][0-9]|1[01][0-9]|12[0-7])\./.test(location.hostname) || location.hostname.endsWith('.netbird.cloud')){link('adguard',ag.href);}else{el('adguard').hidden=true;}
 state('router',s.router,'Reachable','No ping reply');set('gateway',s.routerIP||'Unknown');
 state('dns',s.dns,'Responding','Unavailable');state('vpn',s.vpn,'Connected','Offline');
 const num=v=>typeof v==='number'?v.toLocaleString():'Unavailable';
 set('queries',num(s.adguard?.queries));set('blocked',num(s.adguard?.blocked));state('sync',s.syncRunning,'Running','Not running');
 set('device',s.host+' · Uptime '+Math.floor(s.uptime/3600)+'h · RAM '+s.memory+'% · Disk '+s.disk+'%');
 }catch{set('online','Status unavailable');el('online').classList.remove('good');set('updated','No fresh data. Retrying automatically.');for(const id of ['router','dns','vpn','queries','blocked','sync']){set(id,'—');el(id).classList.remove('good');}}}
refresh();setInterval(refresh,30000);
JS
chmod 644 /var/www/edge-lite/{index.html,style.css,app.js}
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
printf '\nReady: http://%s.local/ or http://%s/\nSSH: ssh %s@%s.local\nBackups: %s\n' "$LOCAL_HOST" "$LAN_IP" "$ADMIN_USER" "$LOCAL_HOST" "$BACKUP"
printf 'After testing OpenSSH through NetBird, run: /usr/local/sbin/edge-harden start %s\n' "$ADMIN_USER"
printf 'Reserve an IP on the destination router, reboot after moving, test DNS, and only then change DHCP DNS. NetBird access policies are configured in the management console.\n'
# Low-frequency restart checks, with no reboot loops or package upgrades.
cat > /etc/periodic/15min/edge-lite-health <<'HEALTH'
#!/bin/sh
for service in sshd adguardhome netbird edge-lite-web edge-lite-status avahi-daemon; do
  rc-service "$service" status >/dev/null 2>&1 || rc-service "$service" start >/dev/null 2>&1 || logger -t edge-lite "Could not restart $service"
done
if [ -s /etc/edge-lite/sync.json ]; then
  rc-service edge-lite-sync status >/dev/null 2>&1 || rc-service edge-lite-sync start >/dev/null 2>&1 || logger -t edge-lite 'Could not restart sync'
fi
HEALTH
chmod 755 /etc/periodic/15min/edge-lite-health
rc-update add crond default
rc-service crond status >/dev/null 2>&1 || rc-service crond start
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


