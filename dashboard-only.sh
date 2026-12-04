#!/usr/bin/env bash
# Install edge-dashboard ONLY (no Avahi, no firewall, no NetBird config)
# Minimal dashboard for environments where discovery/firewall managed elsewhere

set -Eeuo pipefail

usage() {
    cat <<'USAGE'
Usage: bash dashboard-only.sh [options]

Options:
  --binary PATH          Path to edge-dashboard binary (default: ./edge-dashboard)
  --config-dir DIR       Config directory (default: /etc/edge-dashboard)
  --install-dir DIR      Binary install directory (default: /usr/local/bin)
  --user USER            Service user (default: edge-dashboard)
  --group GROUP          Service group (default: edge-dashboard)
  --port PORT            Dashboard port (default: 80)
  --bind ADDRESS         Bind address (default: 127.0.0.1)
  --hostname NAME        Node hostname (default: edge-node)
  --house-name NAME      House name (default: House 1)
  --trusted-cidr CIDR    Trusted CIDR for firewall rules (e.g., 192.168.1.0/24)
  --dry-run              Show what would be done without making changes
  --help                 Show this help

This script installs ONLY the dashboard:
- Creates edge-dashboard user/group
- Creates config/secrets with proper permissions
- Installs binary and OpenRC service
- Sets up logging and logrotate
- Does NOT: install Avahi, configure firewall, install NetBird, configure AdGuard

Use this when:
- Running in a container/VM without mDNS
- Firewall managed by external system
- Discovery handled by another mechanism
USAGE
}

BINARY_PATH="./edge-dashboard"
CONFIG_DIR="/etc/edge-dashboard"
INSTALL_DIR="/usr/local/bin"
SERVICE_USER="edge-dashboard"
SERVICE_GROUP="edge-dashboard"
PORT=80
BIND="127.0.0.1"
HOSTNAME="edge-node"
HOUSE_NAME="House 1"
TRUSTED_CIDR=""
DRY_RUN=0

while (($#)); do
    case "$1" in
        --binary) BINARY_PATH=${2:?missing path}; shift 2 ;;
        --config-dir) CONFIG_DIR=${2:?missing dir}; shift 2 ;;
        --install-dir) INSTALL_DIR=${2:?missing dir}; shift 2 ;;
        --user) SERVICE_USER=${2:?missing user}; shift 2 ;;
        --group) SERVICE_GROUP=${2:?missing group}; shift 2 ;;
        --port) PORT=${2:?missing port}; shift 2 ;;
        --bind) BIND=${2:?missing address}; shift 2 ;;
        --hostname) HOSTNAME=${2:?missing name}; shift 2 ;;
        --house-name) HOUSE_NAME=${2:?missing name}; shift 2 ;;
        --trusted-cidr) TRUSTED_CIDR=${2:?missing cidr}; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

# Dry-run is informational only - does not require root
if [[ $DRY_RUN -eq 0 ]]; then
    [[ $(id -u) -eq 0 ]] || { printf 'Run as root.\n' >&2; exit 1; }
    [[ -f /etc/alpine-release ]] || { printf 'Alpine Linux required.\n' >&2; exit 1; }
    command -v rc-update >/dev/null || { printf 'OpenRC required.\n' >&2; exit 1; }
else
    # For dry-run, still validate Alpine and OpenRC availability (informational)
    [[ -f /etc/alpine-release ]] || { printf 'Alpine Linux required.\n' >&2; exit 1; }
fi

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# Function to run or show command - dry-run is strictly informational
run() {
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '[DRY-RUN] %s\n' "$*"
    else
        "$@"
    fi
}

echo "=== Installing edge-dashboard (dashboard-only) ==="

# 1. Create service user and group
if [[ $DRY_RUN -eq 1 ]]; then
    printf '[DRY-RUN] addgroup -S %s\n' "$SERVICE_GROUP"
    printf '[DRY-RUN] adduser -S -D -H -G %s -s /sbin/nologin %s\n' "$SERVICE_GROUP" "$SERVICE_USER"
else
    addgroup -S "$SERVICE_GROUP" 2>/dev/null || true
    adduser -S -D -H -G "$SERVICE_GROUP" -s /sbin/nologin "$SERVICE_USER" 2>/dev/null || true
fi

# 2. Create config directory
run mkdir -p "$CONFIG_DIR"
run chown root:"$SERVICE_GROUP" "$CONFIG_DIR"
run chmod 750 "$CONFIG_DIR"

# 3. Create default config.yaml (preserve if exists)
CONFIG_FILE="$CONFIG_DIR/config.yaml"
if [[ -f "$CONFIG_FILE" && $DRY_RUN -eq 0 ]]; then
    printf 'Preserving existing config: %s\n' "$CONFIG_FILE"
else
    if [[ $DRY_RUN -eq 0 ]]; then
        cat > "$CONFIG_FILE" <<EOF
# edge-dashboard configuration (dashboard-only)
node:
  hostname: "$HOSTNAME"
  house_name: "$HOUSE_NAME"

dashboard:
  port: $PORT
  bind: "$BIND"

discovery:
  enabled: false
  mdns_hostname: "edge"
  lan_interface: ""

netbird:
  use_cli: true

adguard:
  admin_url: "http://localhost:3000"

router: {}

hestoria:
  api_url: ""

network:
  trusted_cidr: "$TRUSTED_CIDR"  # e.g., 192.168.1.0/24 - required for firewall rules

collector_intervals:
  system: 15
  local_services: 30
  router: 60
  remote_services: 120

services: []
EOF
    else
        printf '[DRY-RUN] cat > %s <<EOF\n# edge-dashboard configuration (dashboard-only)\nnode:\n  hostname: "%s"\n  house_name: "%s"\n\ndashboard:\n  port: %d\n  bind: "%s"\n\ndiscovery:\n  enabled: false\n  mdns_hostname: "edge"\n  lan_interface: ""\n\nnetbird:\n  use_cli: true\n\nadguard:\n  admin_url: "http://localhost:3000"\n\nrouter: {}\n\nhestoria:\n  api_url: ""\n\nnetwork:\n  trusted_cidr: "%s"  # e.g., 192.168.1.0/24 - required for firewall rules\n\ncollector_intervals:\n  system: 15\n  local_services: 30\n  router: 60\n  remote_services: 120\n\nservices: []\nEOF\n' "$CONFIG_FILE" "$HOSTNAME" "$HOUSE_NAME" "$PORT" "$BIND" "$TRUSTED_CIDR"
    fi
    run chown root:"$SERVICE_GROUP" "$CONFIG_FILE"
    run chmod 640 "$CONFIG_FILE"
    printf 'Created config: %s\n' "$CONFIG_FILE"
fi

# 4. Create secrets.yaml template (preserve if exists)
SECRETS_FILE="$CONFIG_DIR/secrets.yaml"
if [[ -f "$SECRETS_FILE" && $DRY_RUN -eq 0 ]]; then
    printf 'Preserving existing secrets: %s\n' "$SECRETS_FILE"
else
    if [[ $DRY_RUN -eq 0 ]]; then
        cat > "$SECRETS_FILE" <<EOF
# edge-dashboard secrets
adguard:
  password: ""
router:
  snmp_community: ""
EOF
    else
        printf '[DRY-RUN] cat > %s <<EOF\n# edge-dashboard secrets\nadguard:\n  password: ""\nrouter:\n  snmp_community: ""\nEOF\n' "$SECRETS_FILE"
    fi
    run chown root:"$SERVICE_GROUP" "$SECRETS_FILE"
    run chmod 640 "$SECRETS_FILE"
    printf 'Created secrets template: %s (mode 0640)\n' "$SECRETS_FILE"
fi

# 5. Install binary
BINARY_DEST="$INSTALL_DIR/edge-dashboard"
run cp "$BINARY_PATH" "$BINARY_DEST"
run chown root:root "$BINARY_DEST"
run chmod 755 "$BINARY_DEST"
if ((PORT < 1024)); then
    command -v setcap >/dev/null || {
        printf 'setcap is required for privileged port %d (install libcap-setcap).\n' "$PORT" >&2
        exit 1
    }
    run setcap 'cap_net_bind_service=+ep' "$BINARY_DEST"
fi
printf 'Installed binary: %s\n' "$BINARY_DEST"

# 6. Install OpenRC init script
INITD_SRC="$SCRIPT_DIR/edge-dashboard.initd"
INITD_DEST="/etc/init.d/edge-dashboard"
if [[ -f "$INITD_SRC" ]]; then
    run cp "$INITD_SRC" "$INITD_DEST"
    run chown root:root "$INITD_DEST"
    run chmod 755 "$INITD_DEST"
    printf 'Installed OpenRC service: %s\n' "$INITD_DEST"
else
    printf 'WARNING: OpenRC init script not found at %s\n' "$INITD_SRC" >&2
fi

# 7. Create log directory
run mkdir -p /var/log/edge-dashboard
run chown "$SERVICE_USER:$SERVICE_GROUP" /var/log/edge-dashboard
run chmod 750 /var/log/edge-dashboard

# 8. Install logrotate config
LOGROTATE_FILE="/etc/logrotate.d/edge-dashboard"
if [[ $DRY_RUN -eq 0 ]]; then
    cat > "$LOGROTATE_FILE" <<EOF
/var/log/edge-dashboard/*.log {
    daily
    rotate 14
    compress
    delaycompress
    missingok
    notifempty
    create 0640 edge-dashboard edge-dashboard
    sharedscripts
    postrotate
        rc-service edge-dashboard reload >/dev/null 2>&1 || true
    endscript
}
EOF
    chown root:root "$LOGROTATE_FILE"
    chmod 644 "$LOGROTATE_FILE"
else
    printf '[DRY-RUN] write %s\n' "$LOGROTATE_FILE"
fi
printf 'Installed logrotate config: %s\n' "$LOGROTATE_FILE"

# 9. Enable and start service
if [[ $DRY_RUN -eq 0 ]]; then
    rc-update add edge-dashboard default >/dev/null 2>&1 || true
    rc-service edge-dashboard start || {
        printf 'WARNING: Service start failed. Check logs: /var/log/edge-dashboard/\n' >&2
    }
    printf 'Service enabled and started\n'
else
    printf '[DRY-RUN] rc-update add edge-dashboard default\n'
    printf '[DRY-RUN] rc-service edge-dashboard start\n'
fi

printf '\n=== Dashboard-only installation complete ===\n'
printf 'Config:     %s\n' "$CONFIG_FILE"
printf 'Secrets:    %s (edit and set permissions)\n' "$SECRETS_FILE"
printf 'Binary:     %s\n' "$BINARY_DEST"
printf 'Service:    edge-dashboard (OpenRC)\n'
printf 'Logs:       /var/log/edge-dashboard/\n'
if ((PORT == 80)); then
    printf 'Dashboard:  http://%s/\n' "$BIND"
else
    printf 'Dashboard:  http://%s:%d/\n' "$BIND" "$PORT"
fi
printf '\nNOTE: No mDNS, no firewall rules, no NetBird/AdGuard integration.\n'