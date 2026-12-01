#!/usr/bin/env bash
# Enable or disable mDNS discovery for edge-dashboard
# Manages Avahi service XML, avahi-daemon.conf confinement, and firewall rules
# Reads configuration from /etc/edge-dashboard/config.yaml

set -Eeuo pipefail

usage() {
    cat <<'USAGE'
Usage: bash enable-discovery.sh [options]

Options:
  --enable               Enable mDNS discovery (install Avahi service, confine Avahi, open firewall)
  --disable              Disable mDNS discovery (remove Avahi service, restore Avahi, close firewall)
  --config-dir DIR       Config directory (default: /etc/edge-dashboard)
  --dry-run              Show what would be done without making changes
  --help                 Show this help

When enabling (honors discovery.enabled in config):
  - Reads config.yaml for: mdns_hostname, custom_domain, lan_interface, version, house_name
  - Auto-detects LAN interface from default route if not specified in config
  - Installs /etc/avahi/services/edge-dashboard.service (from config)
  - Confines avahi-daemon to LAN interface via /etc/avahi/avahi-daemon.conf.d/edge-dashboard.conf
  - Opens firewall UDP 5353 on LAN interface restricted to trusted CIDR
  - Restarts avahi-daemon to pick up new service and confinement

When disabling:
  - Removes /etc/avahi/services/edge-dashboard.service
  - Removes /etc/avahi/avahi-daemon.conf.d/edge-dashboard.conf (restores default)
  - Closes firewall UDP 5353 rule
  - Restarts avahi-daemon

Requires: avahi-daemon, iproute2, yq (for YAML parsing), nftables
USAGE
}

ACTION=""
CONFIG_DIR="/etc/edge-dashboard"
DRY_RUN=0

while (($#)); do
    case "$1" in
        --enable) ACTION="enable"; shift ;;
        --disable) ACTION="disable"; shift ;;
        --config-dir) CONFIG_DIR=${2:?missing dir}; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

[[ -n "$ACTION" ]] || { printf 'ERROR: Must specify --enable or --disable\n' >&2; usage >&2; exit 2; }

# Allow dry-run without root; real operations need root
if [[ $DRY_RUN -eq 0 ]]; then
    [[ $(id -u) -eq 0 ]] || { printf 'Run as root.\n' >&2; exit 1; }
fi

command -v ip >/dev/null || { printf 'ip not found. Install iproute2.\n' >&2; exit 1; }
command -v rc-service >/dev/null || { printf 'rc-service not found. OpenRC required.\n' >&2; exit 1; }
command -v yq >/dev/null || { printf 'yq not found. Install yq (Go version).\n' >&2; exit 1; }

CONFIG_FILE="$CONFIG_DIR/config.yaml"
[[ -f "$CONFIG_FILE" ]] || { printf 'ERROR: Config not found: %s\n' "$CONFIG_FILE" >&2; exit 1; }

# Parse config using yq
parse_config() {
    local key="$1"
    yq -r "$key // \"\"" "$CONFIG_FILE"
}

DISCOVERY_ENABLED=$(parse_config '.discovery.enabled')
MDNS_HOSTNAME=$(parse_config '.discovery.mdns_hostname')
CUSTOM_DOMAIN=$(parse_config '.discovery.custom_domain')
LAN_INTERFACE=$(parse_config '.discovery.lan_interface')
VERSION=$(parse_config '.discovery.version')
HOUSE_NAME=$(parse_config '.node.house_name')
PORT=$(parse_config '.dashboard.port')

# Defaults
[[ -n "$MDNS_HOSTNAME" ]] || MDNS_HOSTNAME="edge"
[[ -n "$HOUSE_NAME" ]] || HOUSE_NAME="House 1"
[[ -n "$VERSION" ]] || VERSION="1.0.0"
[[ -n "$PORT" ]] || PORT=8080

# Auto-detect LAN interface from default route if not specified in config
# auto-detect default route
detect_lan_interface() {
    if [[ -n "$LAN_INTERFACE" ]]; then
        return 0
    fi
    # Get the interface used for the default route
    local iface
    iface=$(ip -4 route show default 2>/dev/null | awk '/default/ {print $5; exit}')
    if [[ -n "$iface" && -d "/sys/class/net/$iface" ]]; then
        LAN_INTERFACE="$iface"
        printf 'Auto-detected LAN interface: %s\n' "$LAN_INTERFACE"
        return 0
    fi
    return 1
}

# Validate LAN interface when enabling
if [[ "$ACTION" == "enable" && "$DISCOVERY_ENABLED" == "true" ]]; then
    if ! detect_lan_interface; then
        printf 'ERROR: discovery.lan_interface required in config when discovery.enabled=true (auto-detection failed)\n' >&2
        exit 1
    fi
    ip link show "$LAN_INTERFACE" >/dev/null 2>&1 || { printf 'ERROR: Interface %s not found.\n' "$LAN_INTERFACE" >&2; exit 1; }
fi

AVAHI_SERVICE_FILE="/etc/avahi/services/edge-dashboard.service"
AVAHI_CONF_DIR="/etc/avahi/avahi-daemon.conf.d"
AVAHI_CONF_FILE="$AVAHI_CONF_DIR/edge-dashboard.conf"

run() {
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '[DRY-RUN] %s\n' "$*"
    else
        "$@"
    fi
}

if [[ "$ACTION" == "enable" ]]; then
    # Check if discovery is enabled in config
    if [[ "$DISCOVERY_ENABLED" != "true" ]]; then
        printf 'Discovery not enabled in config (discovery.enabled=false). Nothing to do.\n'
        exit 0
    fi

    echo "=== Enabling mDNS discovery ==="
    printf 'Hostname: %s.local\n' "$MDNS_HOSTNAME"
    printf 'LAN Interface: %s\n' "$LAN_INTERFACE"
    printf 'House Name: %s\n' "$HOUSE_NAME"
    printf 'Custom Domain: %s\n' "${CUSTOM_DOMAIN:-<none>}"
    printf 'Version: %s\n' "$VERSION"
    printf 'Port: %d\n' "$PORT"

    # Ensure avahi-daemon is installed
    if ! command -v avahi-daemon >/dev/null 2>&1; then
        printf 'Installing avahi-daemon...\n'
        run apk add avahi avahi-dbus 2>/dev/null || true
    fi

    # Ensure avahi-daemon is enabled
    run rc-update add avahi-daemon default >/dev/null 2>&1 || true

    # 1. Create Avahi service XML with config values
    if [[ $DRY_RUN -eq 1 ]]; then
        printf 'Would create %s:\n' "$AVAHI_SERVICE_FILE"
        cat <<EOF
<?xml version="1.0" standalone='no'?>
<service-group>
  <name replace-wildcards="yes">$MDNS_HOSTNAME</name>
  <service>
    <type>_edge-dashboard._tcp.local</type>
    <port>$PORT</port>
    <txt-record>house=$HOUSE_NAME</txt-record>
    <txt-record>domain=${CUSTOM_DOMAIN:-local}</txt-record>
    <txt-record>version=$VERSION</txt-record>
  </service>
</service-group>
EOF
    else
        cat > "$AVAHI_SERVICE_FILE" <<EOF
<?xml version="1.0" standalone='no'?>
<service-group>
  <name replace-wildcards="yes">$MDNS_HOSTNAME</name>
  <service>
    <type>_edge-dashboard._tcp.local</type>
    <port>$PORT</port>
    <txt-record>house=$HOUSE_NAME</txt-record>
    <txt-record>domain=${CUSTOM_DOMAIN:-local}</txt-record>
    <txt-record>version=$VERSION</txt-record>
  </service>
</service-group>
EOF
        chmod 644 "$AVAHI_SERVICE_FILE"
        printf 'Created %s\n' "$AVAHI_SERVICE_FILE"
    fi

    # 2. Confine avahi-daemon to LAN interface (allow-interfaces + deny-interfaces)
    if [[ $DRY_RUN -eq 1 ]]; then
        printf 'Would create %s:\n' "$AVAHI_CONF_FILE"
        cat <<EOF
[server]
allow-interfaces=$LAN_INTERFACE
deny-interfaces=
EOF
    else
        run mkdir -p "$AVAHI_CONF_DIR"
        cat > "$AVAHI_CONF_FILE" <<EOF
[server]
allow-interfaces=$LAN_INTERFACE
deny-interfaces=
EOF
        chmod 644 "$AVAHI_CONF_FILE"
        printf 'Created %s (confined Avahi to %s)\n' "$AVAHI_CONF_FILE" "$LAN_INTERFACE"
    fi

    # 3. Restart avahi-daemon to pick up new service and confinement
    if [[ $DRY_RUN -eq 1 ]]; then
        printf 'Would restart avahi-daemon\n'
    else
        run rc-service avahi-daemon restart >/dev/null 2>&1 || true
        printf 'Restarted avahi-daemon\n'
    fi

    # 4. Open firewall UDP 5353 on LAN interface restricted to trusted CIDR
    if [[ $DRY_RUN -eq 1 ]]; then
        printf 'Would add nftables rule for UDP 5353 on %s\n' "$LAN_INTERFACE"
    else
        # Get trusted CIDR from config
        local trusted_cidr
        trusted_cidr=$(yq -r '.network.trusted_cidr // "192.168.0.0/16"' "$CONFIG_FILE" 2>/dev/null || echo "192.168.0.0/16")
        
        # Ensure edge_input chain exists (created by enable-firewall.sh)
        run nft add chain inet filter edge_input '{ type filter hook input priority 10; }' 2>/dev/null || true
        
        # Add rule for mDNS (UDP 5353) restricted to trusted CIDR
        run nft add rule inet filter edge_input iifname "$LAN_INTERFACE" ip saddr "$trusted_cidr" udp dport 5353 accept
        printf 'Opened firewall UDP 5353 on %s for %s\n' "$LAN_INTERFACE" "$trusted_cidr"
    fi

    printf '\nmDNS discovery enabled for %s.local on %s:%d\n' "$MDNS_HOSTNAME" "$LAN_INTERFACE" "$PORT"

elif [[ "$ACTION" == "disable" ]]; then
    echo "=== Disabling mDNS discovery ==="

    # 1. Remove Avahi service XML
    if [[ $DRY_RUN -eq 1 ]]; then
        printf 'Would remove %s\n' "$AVAHI_SERVICE_FILE"
    else
        if [[ -f "$AVAHI_SERVICE_FILE" ]]; then
            run rm -f "$AVAHI_SERVICE_FILE"
            printf 'Removed %s\n' "$AVAHI_SERVICE_FILE"
        else
            printf '%s not found\n' "$AVAHI_SERVICE_FILE"
        fi
    fi

    # 2. Remove Avahi confinement config (restore default)
    if [[ $DRY_RUN -eq 1 ]]; then
        printf 'Would remove %s\n' "$AVAHI_CONF_FILE"
    else
        if [[ -f "$AVAHI_CONF_FILE" ]]; then
            run rm -f "$AVAHI_CONF_FILE"
            printf 'Removed %s (Avahi restored to listen on all interfaces)\n' "$AVAHI_CONF_FILE"
        else
            printf '%s not found\n' "$AVAHI_CONF_FILE"
        fi
        # Remove dir if empty
        run rmdir "$AVAHI_CONF_DIR" 2>/dev/null || true
    fi

    # 3. Restart avahi-daemon
    if [[ $DRY_RUN -eq 1 ]]; then
        printf 'Would restart avahi-daemon\n'
    else
        run rc-service avahi-daemon restart >/dev/null 2>&1 || true
        printf 'Restarted avahi-daemon\n'
    fi

    # 4. Close firewall UDP 5353 rule
    if [[ $DRY_RUN -eq 1 ]]; then
        printf 'Would remove nftables rule for UDP 5353\n'
    else
        # Remove the mDNS rule (match by interface and port)
        run nft delete rule inet filter edge_input iifname "$LAN_INTERFACE" udp dport 5353 accept 2>/dev/null || true
        printf 'Closed firewall UDP 5353\n'
    fi

    printf '\nmDNS discovery disabled\n'
fi