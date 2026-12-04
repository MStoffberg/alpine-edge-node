#!/usr/bin/env bash
# Install edge-dashboard on Alpine Linux with OpenRC
# Creates dedicated user, installs binary, config, OpenRC service, logrotate

set -Eeuo pipefail

usage() {
    cat <<'USAGE'
Usage: bash install.sh [options]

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
  --enable-discovery     Enable mDNS discovery (updates config, runs enable-discovery.sh --enable)
  --enable-firewall      Extend firewall for dashboard port (runs enable-firewall-dashboard.sh)
  --lan-interface IFACE  LAN interface for firewall/discovery (default: auto-detect)
  --dry-run              Show what would be done without making changes
  --help                 Show this help

This script:
1. Creates edge-dashboard user and group
2. Creates config directory with root:edge-dashboard 0750
3. Creates default config.yaml (root:edge-dashboard 0640)
4. Creates secrets.yaml template (root:root 0600)
5. Installs binary to /usr/local/bin/edge-dashboard
6. Installs OpenRC init script to /etc/init.d/edge-dashboard
7. Sets up log directory /var/log/edge-dashboard
8. Installs logrotate config
9. Enables and starts the service

Preserves existing config and secrets on rerun.
Does NOT install Avahi or modify firewall unless explicitly requested.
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
ENABLE_DISCOVERY=0
ENABLE_FIREWALL=0
LAN_INTERFACE=""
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
        --enable-discovery) ENABLE_DISCOVERY=1; shift ;;
        --enable-firewall) ENABLE_FIREWALL=1; shift ;;
        --lan-interface) LAN_INTERFACE=${2:?missing interface}; shift 2 ;;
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
    # For dry-run, still validate Alpine and OpenRC availability
    [[ -f /etc/alpine-release ]] || { printf 'Alpine Linux required.\n' >&2; exit 1; }
    command -v rc-update >/dev/null || { printf 'OpenRC required.\n' >&2; exit 1; }
fi

# Validate binary exists (only when not dry-run)
if [[ $DRY_RUN -eq 0 ]]; then
    [[ -f "$BINARY_PATH" ]] || { printf 'Binary not found: %s\n' "$BINARY_PATH" >&2; exit 1; }
    [[ -x "$BINARY_PATH" ]] || { printf 'Binary not executable: %s\n' "$BINARY_PATH" >&2; exit 1; }
fi

# Auto-detect LAN interface if needed
if [[ -z "$LAN_INTERFACE" ]] && [[ $ENABLE_FIREWALL -eq 1 || $ENABLE_DISCOVERY -eq 1 ]]; then
    LAN_INTERFACE=$(ip -4 route show default | awk '/^default/ {for(i=1;i<=NF;i++) if($i=="dev") print $(i+1); exit}')
    [[ -n "$LAN_INTERFACE" ]] || { printf 'ERROR: Could not detect LAN interface from default route.\n' >&2; exit 1; }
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

# Helper to update config.yaml with yq
update_config() {
    local key="$1"
    local value="$2"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '[DRY-RUN] yq -i "%s = \"%s\"" %s\n' "$key" "$value" "$CONFIG_FILE"
    else
        yq -i "$key = \"$value\"" "$CONFIG_FILE"
    fi
}

update_config_bool() {
    local key="$1"
    local value="$2"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '[DRY-RUN] yq -i "%s = %s" %s\n' "$key" "$value" "$CONFIG_FILE"
    else
        yq -i "$key = $value" "$CONFIG_FILE"
    fi
}

update_config_int() {
    local key="$1"
    local value="$2"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '[DRY-RUN] yq -i "%s = %s" %s\n' "$key" "$value" "$CONFIG_FILE"
    else
        yq -i "$key = $value" "$CONFIG_FILE"
    fi
}

echo "=== Installing edge-dashboard ==="

# 1. Create service user and group
if [[ $DRY_RUN -eq 1 ]]; then
    printf '[DRY-RUN] addgroup -S %s\n' "$SERVICE_GROUP"
    printf '[DRY-RUN] adduser -S -D -H -G %s -s /sbin/nologin %s\n' "$SERVICE_GROUP" "$SERVICE_USER"
else
    addgroup -S "$SERVICE_GROUP" 2>/dev/null || true
    adduser -S -D -H -G "$SERVICE_GROUP" -s /sbin/nologin "$SERVICE_USER" 2>/dev/null || true
    if grep -q '^netbird:' /etc/group; then
        addgroup "$SERVICE_USER" netbird 2>/dev/null || true
    fi
    service_gid=$(getent group "$SERVICE_GROUP" | cut -d: -f3)
    ping_low=$(awk '{print $1}' /proc/sys/net/ipv4/ping_group_range)
    ping_high=$(awk '{print $2}' /proc/sys/net/ipv4/ping_group_range)
    [[ $ping_low =~ ^[0-9]+$ ]] || ping_low=$service_gid
    [[ $ping_high =~ ^[0-9]+$ ]] || ping_high=59999
    ((service_gid < ping_low)) && ping_low=$service_gid
    install -d -m 0755 /etc/sysctl.d
    printf 'net.ipv4.ping_group_range = %s %s\n' "$ping_low" "$ping_high" > /etc/sysctl.d/90-edge-dashboard.conf
    chmod 0644 /etc/sysctl.d/90-edge-dashboard.conf
    sysctl -w "net.ipv4.ping_group_range=$ping_low $ping_high" >/dev/null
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
# edge-dashboard configuration
# Public config - root:edge-dashboard 0640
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
  custom_domain: ""
  version: "1.0.0"

netbird:
  use_cli: true

adguard:
  admin_url: "http://localhost:3000"

router:
  auto_detect: true
  monitor_method: "icmp"
  detection_interval: 300

hestoria:
  api_url: ""

network:
  trusted_cidr: "$TRUSTED_CIDR"  # e.g., 192.168.1.0/24 - required for firewall rules

collector_intervals:
  system: 30
  local_services: 60
  router: 60
  remote_services: 120

services: []
EOF
    else
        printf '[DRY-RUN] cat > %s <<EOF\n# edge-dashboard configuration\n# Public config - root:edge-dashboard 0640\nnode:\n  hostname: "%s"\n  house_name: "%s"\n\ndashboard:\n  port: %d\n  bind: "%s"\n\ndiscovery:\n  enabled: false\n  mdns_hostname: "edge"\n  lan_interface: ""\n  custom_domain: ""\n  version: "1.0.0"\n\nnetbird:\n  use_cli: true\n\nadguard:\n  admin_url: "http://localhost:3000"\n\nrouter:\n  auto_detect: true\n  monitor_method: "icmp"\n  detection_interval: 300\n\nhestoria:\n  api_url: ""\n\nnetwork:\n  trusted_cidr: "%s"\n\ncollector_intervals:\n  system: 30\n  local_services: 60\n  router: 60\n  remote_services: 120\n\nservices: []\nEOF\n' "$CONFIG_FILE" "$HOSTNAME" "$HOUSE_NAME" "$PORT" "$BIND" "$TRUSTED_CIDR"
    fi
    run chown root:"$SERVICE_GROUP" "$CONFIG_FILE"
    run chmod 640 "$CONFIG_FILE"
    printf 'Created config: %s\n' "$CONFIG_FILE"
fi

# If --enable-discovery, update config with discovery settings
if [[ $ENABLE_DISCOVERY -eq 1 ]]; then
    [[ -n "$LAN_INTERFACE" ]] || { printf 'ERROR: --lan-interface required when --enable-discovery is used\n' >&2; exit 1; }
    [[ -n "$TRUSTED_CIDR" ]] || { printf 'ERROR: --trusted-cidr required when --enable-discovery is used\n' >&2; exit 1; }
    
    # Update config.yaml with discovery settings
    update_config '.node.hostname' "$HOSTNAME"
    update_config '.node.house_name' "$HOUSE_NAME"
    update_config_int '.dashboard.port' "$PORT"
    update_config '.dashboard.bind' "$BIND"
    update_config_bool '.discovery.enabled' true
    update_config '.discovery.mdns_hostname' "edge"
    update_config '.discovery.lan_interface' "$LAN_INTERFACE"
    update_config '.discovery.custom_domain' ""
    update_config '.discovery.version' "1.0.0"
    update_config '.network.trusted_cidr' "$TRUSTED_CIDR"
    
    printf 'Updated config.yaml with discovery settings (enabled=true, lan_interface=%s, trusted_cidr=%s)\n' "$LAN_INTERFACE" "$TRUSTED_CIDR"
fi

# 4. Create secrets.yaml template (preserve if exists)
SECRETS_FILE="$CONFIG_DIR/secrets.yaml"
if [[ -f "$SECRETS_FILE" && $DRY_RUN -eq 0 ]]; then
    printf 'Preserving existing secrets: %s\n' "$SECRETS_FILE"
else
    if [[ $DRY_RUN -eq 0 ]]; then
        cat > "$SECRETS_FILE" <<EOF
# edge-dashboard secrets
# Root-only 0600 or root:edge-dashboard 0640
# Fill in sensitive values and set permissions accordingly

adguard:
  password: ""  # AdGuard admin password

router:
  # snmp_community: ""  # SNMP community string (if using SNMP monitoring)

# hestoria:
#   api_url: ""  # Can override public config
EOF
    else
        printf '[DRY-RUN] cat > %s <<EOF\n# edge-dashboard secrets\n# Root-only 0600 or root:edge-dashboard 0640\n# Fill in sensitive values and set permissions accordingly\n\nadguard:\n  password: ""  # AdGuard admin password\n\nrouter:\n  # snmp_community: ""  # SNMP community string (if using SNMP monitoring)\n\n# hestoria:\n#   api_url: ""  # Can override public config\nEOF\n' "$SECRETS_FILE"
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

# 9. Optional: Enable discovery (Avahi service + confinement)
if [[ $ENABLE_DISCOVERY -eq 1 ]]; then
    if [[ -f "$SCRIPT_DIR/enable-discovery.sh" ]]; then
        DISCOVERY_ARGS=("--enable" "--config-dir" "$CONFIG_DIR")
        [[ $DRY_RUN -eq 1 ]] && DISCOVERY_ARGS+=("--dry-run")
        run bash "$SCRIPT_DIR/enable-discovery.sh" "${DISCOVERY_ARGS[@]}"
    else
        printf 'WARNING: enable-discovery.sh not found\n' >&2
    fi
fi

# 10. Optional: Extend firewall (dashboard TCP + mDNS UDP)
if [[ $ENABLE_FIREWALL -eq 1 ]]; then
    if [[ -f "$SCRIPT_DIR/enable-firewall-dashboard.sh" ]]; then
        FIREWALL_ARGS=("--enable" "--config-dir" "$CONFIG_DIR")
        [[ $ENABLE_DISCOVERY -eq 1 ]] && FIREWALL_ARGS+=("--enable-mdns")
        [[ $DRY_RUN -eq 1 ]] && FIREWALL_ARGS+=("--dry-run")
        run bash "$SCRIPT_DIR/enable-firewall-dashboard.sh" "${FIREWALL_ARGS[@]}"
    else
        printf 'WARNING: enable-firewall-dashboard.sh not found\n' >&2
    fi
fi

# 11. Enable and start only after firewall/discovery converge.
if [[ $DRY_RUN -eq 0 ]]; then
    rc-update add edge-dashboard default >/dev/null
    rc-service edge-dashboard restart
    rc-service edge-dashboard status >/dev/null
    printf 'Service enabled and started\n'
else
    printf '[DRY-RUN] rc-update add edge-dashboard default\n'
    printf '[DRY-RUN] rc-service edge-dashboard restart\n'
    printf '[DRY-RUN] rc-service edge-dashboard status\n'
fi

printf '\n=== Installation complete ===\n'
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
if [[ $ENABLE_DISCOVERY -eq 1 ]]; then
    if ((PORT == 80)); then
        printf 'mDNS:       http://%s.local/\n' "$HOSTNAME"
    else
        printf 'mDNS:       http://%s.local:%d/\n' "$HOSTNAME" "$PORT"
    fi
fi