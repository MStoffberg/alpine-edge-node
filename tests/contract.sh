#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

pass=0
fail=0
ok() { printf 'ok - %s\n' "$1"; pass=$((pass+1)); }
not_ok() { printf 'not ok - %s\n' "$1"; fail=$((fail+1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else not_ok "$name"; fi; }

scripts=(setup-lite.sh netbird-only.sh update-ui.sh bootstrap.sh configure-netbird.sh finalize-ssh.sh enable-firewall.sh provision.sh lib/edge-lib.sh)
for script in "${scripts[@]}"; do
  check "$script has valid Bash syntax" bash -n "$script"
done

# shellcheck disable=SC2016
check 'provision help works without root' bash -c 'out=$(bash provision.sh --help); grep -q -- "--hostname" <<<"$out" && grep -q -- "--ssh-key-url" <<<"$out" && grep -q -- "--repo-commit" <<<"$out"'
check 'provision rejects an unknown option' bash -c '! bash provision.sh --definitely-invalid >/dev/null 2>&1'
check 'broad privileged-port fallback is absent' bash -c '! grep -E "ip_unprivileged_port_start" -- *.sh'
check 'scripts never flush the complete nftables ruleset' bash -c '! grep -E "^[[:space:]]*nft[[:space:]]+flush[[:space:]]+ruleset" -- *.sh'
check 'scripts contain no NetBird setup key' bash -c '! grep -E "setup-key[[:space:]]+[A-Za-z0-9]" -- *.sh'
check 'no script overwrites authorized_keys' bash -c '! grep -E ">[[:space:]]*\"?[^[:space:]]*authorized_keys" -- *.sh'
check 'NetBird unenrolled state is explicit' grep -q 'installed but not enrolled' configure-netbird.sh
check 'firewall uses an isolated table' grep -q 'table inet edge_input' enable-firewall.sh
check 'firewall allows NetBird direct-peer UDP' grep -q 'udp dport 51820 accept' enable-firewall.sh
check 'firewall never creates a forward hook' bash -c '! grep -E "hook[[:space:]]+forward" enable-firewall.sh'
check 'provision never performs same-session SSH hardening' bash -c '! grep -Eq "bash .*finalize-ssh|TESTED" provision.sh && ! grep -q -- "--harden-ssh" provision.sh'
check 'provision requires an immutable commit' grep -q '\^\[a-f0-9\]{40}\$' provision.sh
check 'checksum validation remains mandatory' grep -q 'sha256sum -c' bootstrap.sh
check 'ELF validation remains mandatory' grep -q '7f454c46' bootstrap.sh
check 'AdGuard first-run setup is automated' grep -q '/control/install/configure' bootstrap.sh
check 'AdGuard bootstrap password is root-only' bash -c 'grep -q "/root/edge-node-secrets/adguard-bootstrap-password" bootstrap.sh && grep -q "chmod 600.*adguard_secret_file" bootstrap.sh'
check 'AdGuard bootstrap web API is loopback-only' grep -q -- '--web-addr 127.0.0.1:3000' bootstrap.sh
check 'AdGuard root-only first launch is documented' grep -q 'requires administrator privileges for its first launch' bootstrap.sh
# shellcheck disable=SC2016
check 'AdGuard bootstrap cleanup matches the executable' grep -q -- '--exec "$adguard_binary" --retry' bootstrap.sh
check 'AdGuard bootstrap preserves pidfile on cleanup failure' bash -c '! grep -q "start-stop-daemon.*|| true" bootstrap.sh && grep -q "Cannot stop tracked AdGuard bootstrap" bootstrap.sh'
# shellcheck disable=SC2016
check 'AdGuard stale bootstrap recovery precedes config detection' bash -c 'recover=$(grep -n "stop_adguard_bootstrap || fail" bootstrap.sh | head -1 | cut -d: -f1); detect=$(grep -n "if \[ ! -s /etc/adguardhome/AdGuardHome.yaml" bootstrap.sh | head -1 | cut -d: -f1); [[ -n $recover && -n $detect && $recover -lt $detect ]]'
check 'AdGuard ownership repair follows first-run block' grep -q 'edge-bootstrap-complete' bootstrap.sh
check 'AdGuard runtime UID uses procfs' grep -q '/proc/.*/status' bootstrap.sh
check 'AdGuard program directory is traversable' grep -q 'chmod 755 /opt/adguardhome' bootstrap.sh
check 'firewall does not abandon partial existing state' bash -c '! grep -q "already active; refusing" enable-firewall.sh'
check 'firewall reload avoids stop/start SSH gap' bash -c '! grep -q "^rc-service edge-firewall stop" enable-firewall.sh && grep -q "rc-service edge-firewall reload" enable-firewall.sh'
check 'firewall replacement is one nft transaction file' bash -c 'grep -q "mktemp /run/edge-firewall" enable-firewall.sh && grep -q "nft -f.*transaction" enable-firewall.sh && ! grep -q "| nft -f -" enable-firewall.sh'
# shellcheck disable=SC2016
check 'firewall validates the replacement transaction' grep -q 'nft -c -f "$transaction"' enable-firewall.sh
# shellcheck disable=SC2016
check 'firewall transaction permissions fail closed' grep -q 'chmod 600 "$transaction" ||' enable-firewall.sh
# shellcheck disable=SC2016
check 'firewall boot registration follows successful activation' bash -c 'apply=$(grep -n "rc-service edge-firewall reload" enable-firewall.sh | tail -1 | cut -d: -f1); register=$(grep -n "rc-update add edge-firewall" enable-firewall.sh | tail -1 | cut -d: -f1); [[ -n $apply && -n $register && $register -gt $apply ]]'
check 'route lookup avoids pipefail SIGPIPE' bash -c '! grep -q "ip -4 route get.*awk.*exit" bootstrap.sh'

# Real append/dedupe behavior against a temporary root fixture.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/custom-home/.ssh"
printf '%s\n' 'ssh-ed25519 AAAAexisting existing@host' > "$tmp/custom-home/.ssh/authorized_keys"
# shellcheck source=lib/edge-lib.sh
source lib/edge-lib.sh
new_key='ssh-ed25519 AAAAnew nora@hela'
append_authorized_key "$tmp/custom-home" keiki keiki "$new_key"
append_authorized_key "$tmp/custom-home" keiki keiki "$new_key"
multiline_keys=$'ssh-ed25519 AAAAsecond second@host\nssh-rsa AAAAthird third@host'
append_authorized_keys "$tmp/custom-home" keiki keiki "$multiline_keys"
check 'authorized key append preserves existing entry' grep -Fxq 'ssh-ed25519 AAAAexisting existing@host' "$tmp/custom-home/.ssh/authorized_keys"
# shellcheck disable=SC2016
check 'authorized key append deduplicates new entry' bash -c '[[ $(grep -Fxc "$1" "$2") -eq 1 ]]' _ "$new_key" "$tmp/custom-home/.ssh/authorized_keys"
# shellcheck disable=SC2016
check 'authorized key list installs each key in a nonstandard home' bash -c 'grep -Fxq "ssh-ed25519 AAAAsecond second@host" "$1" && grep -Fxq "ssh-rsa AAAAthird third@host" "$1"' _ "$tmp/custom-home/.ssh/authorized_keys"

# Load only the pure LAN target validator from the one-file installer.
# Mock route lookup so the test cannot send traffic or change system routes.
# shellcheck disable=SC2034
LAN_IF=eth0
# shellcheck disable=SC2329
ip() {
  case "$4" in
    192.168.1.1|192.168.1.40|10.0.0.22) printf '%s dev eth0 src 192.168.1.2\n' "$4" ;;
    192.168.1.2) printf 'local %s dev lo src 192.168.1.2\n' "$4" ;;
    *) printf '%s via 192.168.1.1 dev eth0 src 192.168.1.2\n' "$4" ;;
  esac
}
# shellcheck disable=SC1090
source <(sed -n '/^private_lan_url(){/,/^}/p' setup-lite.sh)
invalid_lan_target() { ! private_lan_url "$1"; }
check 'router private address on the LAN is allowed' private_lan_url 'https://192.168.1.1/'
check 'NVR address with explicit port is allowed' private_lan_url 'http://192.168.1.40:8080/live'
check 'public camera URL is rejected' invalid_lan_target 'https://8.8.8.8/'
check 'URL credentials are rejected' invalid_lan_target 'http://admin@192.168.1.1/'
check 'out-of-range port is rejected' invalid_lan_target 'https://192.168.1.40:65536/'
check 'local service is rejected as a route target' invalid_lan_target 'http://192.168.1.2/'
check 'off-link destination is rejected' invalid_lan_target 'http://192.168.5.60/'
unset -f ip

# Exercise the repair path without touching a daemon. Check the operator gate,
# invocation of the in-place repair, and identity verification after reconnect.
# shellcheck disable=SC1090
source <(sed -n '/^repair_netbird(){/,/^}/p' setup-lite.sh)
initial_peer='{"netbirdIp":"100.119.1.8/16","publicKey":"fixture-key"}'
new_peer='{"netbirdIp":"100.119.1.9/16","publicKey":"fixture-key"}'
reconnected_peer="$initial_peer"
approval=no
calls="$tmp/netbird-calls"
# shellcheck disable=SC2034
netbird_flags=(--disable-dns --allow-server-ssh --disable-ssh-auth=false --enable-ssh-root=false)
# shellcheck disable=SC2329
ask() { printf '%s' "$approval"; }
# shellcheck disable=SC2329
info() { :; }
# shellcheck disable=SC2329
fail() { exit 1; }
# shellcheck disable=SC2329
timeout() { printf '%s\n' "$*" >> "$calls"; }
# shellcheck disable=SC2329
configure_host_dns() { :; }
# shellcheck disable=SC2034
BACKUP="$tmp"
# shellcheck disable=SC2329
wait_for_netbird() { printf '%s\n' "$reconnected_peer"; }
repair_without_approval() {
  : > "$calls"
  repair_netbird "$initial_peer" >/dev/null && [[ ! -s "$calls" ]]
}
repair_with_approval() {
  approval=REPAIR
  : > "$calls"
  repair_netbird "$initial_peer" >/dev/null &&
    grep -Fxq '20 netbird down' "$calls" &&
    grep -Fxq '90 env -u NB_SETUP_KEY -u NB_SETUP_KEY_FILE netbird up --disable-dns --allow-server-ssh --disable-ssh-auth=false --enable-ssh-root=false --no-browser' "$calls"
}
repair_changed_identity_rejected() {
  reconnected_peer="$new_peer"
  if (repair_netbird "$initial_peer" >/dev/null); then return 1; fi
}
check 'existing peer remains connected without repair approval' repair_without_approval
check 'repair uses existing credentials with JWT and root lockdown' repair_with_approval
check 'repair rejects changed peer identity' repair_changed_identity_rejected
# The normal entry point must leave both a connected existing peer and an
# offline, previously enrolled peer alone. A fresh node takes the enrol path.
# shellcheck disable=SC1090
source <(sed -n '/^reconcile_netbird(){/,/^}/p' setup-lite.sh)
# shellcheck disable=SC2034
REPAIR_NETBIRD=false
# shellcheck disable=SC2034
netbird_preinstalled=true
# shellcheck disable=SC2329
netbird_snapshot() { printf '%s\n' "$fixture_state"; }
# shellcheck disable=SC2329
enrol_netbird() { printf 'enrol\n' >> "$calls"; }
test_existing_profiles() {
  : > "$calls"
  fixture_state='{"management":{"connected":true}}'
  reconcile_netbird &&
    fixture_state='{"management":{"connected":false},"daemonStatus":"NeedsLogin"}' &&
    reconcile_netbird && [[ ! -s "$calls" ]]
}
test_fresh_profile() {
  : > "$calls"
  # shellcheck disable=SC2034
  netbird_preinstalled=false
  fixture_state='{"management":{"connected":false},"daemonStatus":"NeedsLogin"}'
  reconcile_netbird && grep -Fxq enrol "$calls"
}
check 'ordinary rerun does not reconnect or re-enrol an existing peer' test_existing_profiles
check 'fresh install takes the enrolment path' test_fresh_profile
unset -f ask info fail timeout wait_for_netbird configure_host_dns netbird_snapshot enrol_netbird

# Run the DNS routine with POSIX sh, independently of the Alpine installer.
sed -n '/^configure_host_dns() (/,/^)/p' setup-lite.sh > "$tmp/node-dns.sh"
test_node_dns() {
  local config="$tmp/node-etc" backup="$tmp/dns-backup"
  mkdir -p "$config/udhcpc" "$backup"
  printf 'nameserver 192.168.1.1\n' > "$config/resolver-from-router"
  ln -s resolver-from-router "$config/resolv.conf"
  printf 'NO_GATEWAY=eth1\nRESOLV_CONF=/etc/resolv.conf\n' > "$config/udhcpc/udhcpc.conf"
  printf 'interface eth0\nstatic ip_address=192.168.1.5/24\n' > "$config/dhcpcd.conf"
  sh -ec '. "$1"; configure_host_dns "$2" "$3"; configure_host_dns "$2" "$3"' sh "$tmp/node-dns.sh" "$config" "$backup" &&
    cmp -s <(printf '1.1.1.1\n8.8.8.8\n') <(awk '$1=="nameserver"{print $2}' "$config/resolv.conf") &&
    cmp -s <(printf 'NO_GATEWAY=eth1\nRESOLV_CONF=no\n') "$config/udhcpc/udhcpc.conf" &&
    cmp -s <(printf 'nohook resolv.conf\ninterface eth0\nstatic ip_address=192.168.1.5/24\n') "$config/dhcpcd.conf" &&
    [[ $(readlink "$backup/resolv.conf") == resolver-from-router ]] &&
    grep -Fxq 'nameserver 192.168.1.1' "$config/resolver-from-router"
}
check 'host resolver is pinned, persists through reruns, and preserves DHCP address settings' test_node_dns

# shellcheck disable=SC1090
source <(sed -n '/^dns_has_answer(){/,/^}/p' setup-lite.sh)
no_dns_answer() { ! dns_has_answer "$1"; }
check 'AdGuard DNS accepts an actual IPv4 answer' dns_has_answer $';; ->>HEADER<<- status: NOERROR, id: 9\nexample.com. 300 IN A 192.0.2.10'
check 'AdGuard DNS rejects SERVFAIL' no_dns_answer ';; ->>HEADER<<- status: SERVFAIL, id: 9'
check 'AdGuard DNS rejects an empty NOERROR reply' no_dns_answer ';; ->>HEADER<<- status: NOERROR, id: 9'
check 'AdGuard DNS rejects a blocked response' no_dns_answer $';; ->>HEADER<<- status: NOERROR, id: 9\nexample.com. 300 IN A 0.0.0.0'

# NetBird can redirect loopback DNS. Match the installer calls and use a mocked
# dig so no real queries are sent by the contract tests.
# shellcheck disable=SC1090
source <(sed -n '/^probe_adguard_dns(){/,/^}/p' setup-lite.sh)
# shellcheck disable=SC2329
dig() { printf '%s\n' "$*"; }
test_adguard_probe_address() {
  # These are literal patterns checked against the installer source.
  # shellcheck disable=SC2016
  grep -Fq 'probe_adguard_dns "$LAN_IP" +notcp' setup-lite.sh &&
    grep -Fq 'probe_adguard_dns "$LAN_IP" +tcp' setup-lite.sh &&
    grep -Fq 'nslookup example.com "$lan_ip"' setup-lite.sh &&
    [[ $(probe_adguard_dns 192.168.50.23 +notcp) == '-r @192.168.50.23 example.com A +notcp +time=6 +tries=1 +noall +comments +answer' ]] &&
    [[ $(probe_adguard_dns 192.168.50.23 +tcp) == '-r @192.168.50.23 example.com A +tcp +time=6 +tries=1 +noall +comments +answer' ]]
}
check 'installer and dashboard check AdGuard on the household LAN address' test_adguard_probe_address
unset -f dig

printf '\n%d passed; %d failed\n' "$pass" "$fail"
(( fail == 0 ))
