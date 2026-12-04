#!/bin/sh
# Commit-pinned, one-command Alpine edge-node installer.
set -eu
umask 077

usage() {
    cat <<'USAGE'
Usage: install-node.sh --repo-commit SHA --hostname NAME --admin-user USER [options]

Options:
  --house-name NAME      Display name (default: House 1)
  --ssh-key-url URL      HTTPS public-key URL (default: GitHub MStoffberg keys)
  --dashboard-port PORT  Dashboard HTTP port (default: 80)
  --no-discovery         Disable Avahi/mDNS discovery
  --help                 Show this help

Run as root on Alpine Linux. The release binary and every provisioning script
are pinned to the exact 40-character commit supplied with --repo-commit.
USAGE
}

repo_commit=
hostname_set=
admin_user=
house_name="House 1"
ssh_key_url="https://github.com/MStoffberg.keys"
dashboard_port=80
discovery_enabled=true

while [ "$#" -gt 0 ]; do
    case "$1" in
        --repo-commit) repo_commit=${2:?missing commit}; shift 2 ;;
        --hostname) hostname_set=${2:?missing hostname}; shift 2 ;;
        --admin-user) admin_user=${2:?missing admin user}; shift 2 ;;
        --house-name) house_name=${2:?missing house name}; shift 2 ;;
        --ssh-key-url) ssh_key_url=${2:?missing URL}; shift 2 ;;
        --dashboard-port) dashboard_port=${2:?missing port}; shift 2 ;;
        --no-discovery) discovery_enabled=false; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

[ "$(id -u)" -eq 0 ] || { printf 'Run as root.\n' >&2; exit 1; }
[ -f /etc/alpine-release ] || { printf 'Alpine Linux required.\n' >&2; exit 1; }
printf '%s' "$repo_commit" | grep -Eq '^[a-f0-9]{40}$' || { printf 'Invalid --repo-commit.\n' >&2; exit 2; }
printf '%s' "$hostname_set" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9-]{0,62}$' || { printf 'Invalid --hostname.\n' >&2; exit 2; }
printf '%s' "$admin_user" | grep -Eq '^[a-z_][a-z0-9_-]{0,30}$' || { printf 'Invalid --admin-user.\n' >&2; exit 2; }
[ "$admin_user" != root ] || { printf 'Administrator must be non-root.\n' >&2; exit 2; }
printf '%s' "$house_name" | grep -Eq '^[A-Za-z0-9 ._-]{1,64}$' || { printf 'Invalid --house-name.\n' >&2; exit 2; }
printf '%s' "$dashboard_port" | grep -Eq '^[0-9]+$' || { printf 'Invalid --dashboard-port.\n' >&2; exit 2; }
[ "$dashboard_port" -ge 1 ] && [ "$dashboard_port" -le 65535 ] || { printf 'Dashboard port must be 1-65535.\n' >&2; exit 2; }
case "$ssh_key_url" in https://*) ;; *) printf 'SSH key URL must use HTTPS.\n' >&2; exit 2 ;; esac

apk add --no-cache bash curl ca-certificates iproute2

arch=$(uname -m)
case "$arch" in
    x86_64) asset_arch=amd64 ;;
    *) printf 'Unsupported architecture: %s\n' "$arch" >&2; exit 1 ;;
esac

work=$(mktemp -d /root/edge-node-install.XXXXXX)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT HUP INT TERM

release_tag="edge-dashboard-$repo_commit"
release_base="https://github.com/MStoffberg/alpine-edge-node/releases/download/$release_tag"
asset="edge-dashboard-linux-$asset_arch"
printf 'Downloading commit-pinned dashboard release %s...\n' "$release_tag"
curl -fsSL --retry 3 --connect-timeout 15 --max-time 180 "$release_base/$asset" -o "$work/edge-dashboard"
curl -fsSL --retry 3 --connect-timeout 15 --max-time 60 "$release_base/$asset.sha256" -o "$work/$asset.sha256"
(
    cd "$work"
    cp edge-dashboard "$asset"
    sha256sum -c "$asset.sha256"
    rm -f "$asset"
)
chmod 700 "$work/edge-dashboard"

base="https://raw.githubusercontent.com/MStoffberg/alpine-edge-node/$repo_commit"
curl -fsSL --retry 3 --connect-timeout 15 --max-time 60 "$base/provision.sh" -o "$work/provision.sh"
bash -n "$work/provision.sh"

lan_interface=$(ip -4 route show default | awk 'NR==1 {for (i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}')
[ -n "$lan_interface" ] || { printf 'Could not detect the LAN interface.\n' >&2; exit 1; }
bind_address=$(ip -4 -o addr show dev "$lan_interface" scope global | awk 'NR==1 {split($4,a,"/"); print a[1]}')
[ -n "$bind_address" ] || { printf 'Could not detect the LAN IPv4 address.\n' >&2; exit 1; }
trusted_cidr=$(ip -4 route show dev "$lan_interface" proto kernel scope link | awk '$1 ~ /^[0-9]+\./ && $1 ~ /\// {print $1; exit}')
[ -n "$trusted_cidr" ] || { printf 'Could not detect the trusted LAN CIDR.\n' >&2; exit 1; }

cat > "$work/config.yaml" <<EOF
node:
  hostname: "$hostname_set"
  house_name: "$house_name"
dashboard:
  port: $dashboard_port
  bind: "$bind_address"
  theme: "system"
discovery:
  enabled: $discovery_enabled
  mdns_hostname: "$hostname_set"
  custom_domain: ""
  lan_interface: "$lan_interface"
  version: "1.0.0"
netbird:
  use_cli: true
adguard:
  admin_url: "http://127.0.0.1:3000"
router:
  auto_detect: true
  monitor_method: "icmp"
  detection_interval: 300
hestoria:
  api_url: ""
network:
  trusted_cidr: "$trusted_cidr"
collector_intervals:
  system: 15
  local_services: 30
  router: 60
  remote_services: 120
services: []
EOF
cat > "$work/secrets.yaml" <<'EOF'
adguard:
  password: ""
EOF

bash "$work/provision.sh" \
    --repo-commit "$repo_commit" \
    --hostname "$hostname_set" \
    --admin-user "$admin_user" \
    --ssh-key-url "$ssh_key_url" \
    --enable-firewall \
    --binary "$work/edge-dashboard" \
    --config "$work/config.yaml" \
    --secrets "$work/secrets.yaml"

printf '\nEdge node ready: http://%s.local/\n' "$hostname_set"
