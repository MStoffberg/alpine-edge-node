#!/usr/bin/env bash
# Manage edge-dashboard mDNS publication and Avahi LAN confinement.
set -Eeuo pipefail

usage() {
    cat <<'USAGE'
Usage: bash enable-discovery.sh (--enable|--disable) [options]
  --config-dir DIR       Default: /etc/edge-dashboard
  --dry-run              Show changes without writing or restarting
USAGE
}

ACTION=""
CONFIG_DIR=/etc/edge-dashboard
DRY_RUN=0
while (($#)); do
    case "$1" in
        --enable) ACTION=enable; shift ;;
        --disable) ACTION=disable; shift ;;
        --config-dir) CONFIG_DIR=${2:?missing dir}; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done
[[ -n "$ACTION" ]] || { usage >&2; exit 2; }
if [[ $DRY_RUN -eq 0 ]]; then
    [[ $(id -u) -eq 0 ]] || { printf 'Run as root.\n' >&2; exit 1; }
fi
for command_name in ip yq awk; do
    command -v "$command_name" >/dev/null || { printf '%s not found.\n' "$command_name" >&2; exit 1; }
done

CONFIG_FILE="$CONFIG_DIR/config.yaml"
[[ -f "$CONFIG_FILE" ]] || { printf 'ERROR: Config not found: %s\n' "$CONFIG_FILE" >&2; exit 1; }
parse_config() { yq -r "$1 // \"\"" "$CONFIG_FILE"; }
DISCOVERY_ENABLED=$(parse_config '.discovery.enabled')
MDNS_HOSTNAME=$(parse_config '.discovery.mdns_hostname')
CUSTOM_DOMAIN=$(parse_config '.discovery.custom_domain')
LAN_INTERFACE=$(parse_config '.discovery.lan_interface')
VERSION=$(parse_config '.discovery.version')
HOUSE_NAME=$(parse_config '.node.house_name')
PORT=$(parse_config '.dashboard.port')
TRUSTED_CIDR=$(parse_config '.network.trusted_cidr')
[[ -n "$MDNS_HOSTNAME" ]] || MDNS_HOSTNAME=edge
[[ -n "$VERSION" ]] || VERSION=1.0.0
[[ -n "$HOUSE_NAME" ]] || HOUSE_NAME='Edge node'

AVAHI_SERVICE_FILE=${AVAHI_SERVICE_FILE:-/etc/avahi/services/edge-dashboard.service}
AVAHI_DAEMON_CONF=${AVAHI_DAEMON_CONF:-/etc/avahi/avahi-daemon.conf}
OBSOLETE_FRAGMENT=${OBSOLETE_FRAGMENT:-/etc/avahi/avahi-daemon.conf.d/edge-dashboard.conf}
STATE_DIR=${STATE_DIR:-/var/lib/edge-dashboard}
ALLOW_STATE="$STATE_DIR/avahi-allow-interfaces.before-dashboard"

xml_escape() {
    local value=$1
    value=${value//&/&amp;}
    value=${value//</&lt;}
    value=${value//>/&gt;}
    value=${value//\"/&quot;}
    value=${value//\'/&apos;}
    printf '%s' "$value"
}

render_avahi_conf() {
    local mode=$1 interface=${2:-} original=${3:-} had_original=${4:-0}
    awk -v mode="$mode" -v iface="$interface" -v original="$original" -v had_original="$had_original" '
    BEGIN { in_server=0; seen_server=0; handled=0 }
    function managed_line() {
        if (mode == "enable") return "allow-interfaces=" iface
        if (had_original == "1") return original
        return ""
    }
    /^[[:space:]]*\[server\][[:space:]]*$/ {
        in_server=1; seen_server=1; print; next
    }
    /^[[:space:]]*\[[^]]+\][[:space:]]*$/ && in_server {
        if (!handled) { line=managed_line(); if (line != "") print line; handled=1 }
        in_server=0
    }
    in_server && /^[[:space:]]*#?[[:space:]]*allow-interfaces[[:space:]]*=/ {
        if (!handled) { line=managed_line(); if (line != "") print line; handled=1 }
        next
    }
    { print }
    END {
        if (!seen_server && mode == "enable") {
            print ""
            print "[server]"
            print "allow-interfaces=" iface
        } else if (in_server && !handled) {
            line=managed_line(); if (line != "") print line
        }
    }
    ' "$AVAHI_DAEMON_CONF"
}

record_original_allow_state() {
    [[ -f "$ALLOW_STATE" ]] && return 0
    install -d -m 0700 "$STATE_DIR"
    local original
    original=$(awk '
        /^[[:space:]]*\[server\][[:space:]]*$/ { in_server=1; next }
        /^[[:space:]]*\[[^]]+\][[:space:]]*$/ && in_server { exit }
        in_server && /^[[:space:]]*#?[[:space:]]*allow-interfaces[[:space:]]*=/ { print; exit }
    ' "$AVAHI_DAEMON_CONF")
    if [[ -n "$original" ]]; then
        { printf '1\n'; printf '%s\n' "$original"; } > "$ALLOW_STATE"
    else
        printf '0\n' > "$ALLOW_STATE"
    fi
    chmod 0600 "$ALLOW_STATE"
}

replace_avahi_conf() {
    local mode=$1 interface=${2:-} had_original=0 original="" temp
    if [[ "$mode" == disable && -f "$ALLOW_STATE" ]]; then
        IFS= read -r had_original < "$ALLOW_STATE"
        if [[ "$had_original" == 1 ]]; then original=$(sed -n '2p' "$ALLOW_STATE"); fi
    fi
    temp=$(mktemp "${AVAHI_DAEMON_CONF}.tmp.XXXXXX")
    render_avahi_conf "$mode" "$interface" "$original" "$had_original" > "$temp"
    chmod --reference="$AVAHI_DAEMON_CONF" "$temp" 2>/dev/null || chmod 0644 "$temp"
    chown --reference="$AVAHI_DAEMON_CONF" "$temp" 2>/dev/null || true
    mv -f "$temp" "$AVAHI_DAEMON_CONF"
}

if [[ "$ACTION" == enable ]]; then
    [[ "$DISCOVERY_ENABLED" == true ]] || {
        printf 'Discovery not enabled in config; no Avahi state was changed.\n'; exit 0;
    }
    [[ "$MDNS_HOSTNAME" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] || {
        printf 'ERROR: Invalid discovery.mdns_hostname.\n' >&2; exit 1;
    }
    [[ "$LAN_INTERFACE" =~ ^[A-Za-z0-9_.-]+$ ]] || {
        printf 'ERROR: discovery.lan_interface required in config when discovery.enabled=true.\n' >&2; exit 1;
    }
    ip link show "$LAN_INTERFACE" >/dev/null 2>&1 || {
        printf 'ERROR: Interface %s not found.\n' "$LAN_INTERFACE" >&2; exit 1;
    }
    [[ "$PORT" =~ ^[0-9]+$ ]] && ((PORT >= 1 && PORT <= 65535)) || {
        printf 'ERROR: dashboard.port must be an integer from 1 to 65535.\n' >&2; exit 1;
    }
    [[ -n "$TRUSTED_CIDR" ]] || {
        printf 'ERROR: network.trusted_cidr required in config when discovery.enabled=true.\n' >&2; exit 1;
    }
    if [[ $DRY_RUN -eq 0 ]]; then
        command -v avahi-daemon >/dev/null || { printf 'ERROR: avahi-daemon is not installed.\n' >&2; exit 1; }
        [[ -f "$AVAHI_DAEMON_CONF" ]] || { printf 'ERROR: Missing %s.\n' "$AVAHI_DAEMON_CONF" >&2; exit 1; }
    fi

    hostname_xml=$(xml_escape "$MDNS_HOSTNAME")
    house_xml=$(xml_escape "$HOUSE_NAME")
    domain_xml=$(xml_escape "${CUSTOM_DOMAIN:-local}")
    version_xml=$(xml_escape "$VERSION")
    if [[ $DRY_RUN -eq 1 ]]; then
        printf 'Would publish %s.local on %s:%s for %s.\n' "$hostname_xml" "$LAN_INTERFACE" "$PORT" "$house_xml"
        printf 'Would set allow-interfaces=%s in %s and retain its prior value for cleanup.\n' "$LAN_INTERFACE" "$AVAHI_DAEMON_CONF"
        exit 0
    fi

    install -d -m 0755 "$(dirname "$AVAHI_SERVICE_FILE")"
    service_tmp=$(mktemp "${AVAHI_SERVICE_FILE}.tmp.XXXXXX")
    cat > "$service_tmp" <<EOF
<?xml version="1.0" standalone='no'?>
<!DOCTYPE service-group SYSTEM "avahi-service.dtd">
<service-group>
  <name replace-wildcards="yes">$hostname_xml</name>
  <service>
    <type>_edge-dashboard._tcp</type>
    <port>$PORT</port>
    <txt-record>house=$house_xml</txt-record>
    <txt-record>domain=$domain_xml</txt-record>
    <txt-record>version=$version_xml</txt-record>
  </service>
</service-group>
EOF
    chmod 0644 "$service_tmp"
    mv -f "$service_tmp" "$AVAHI_SERVICE_FILE"
    record_original_allow_state
    replace_avahi_conf enable "$LAN_INTERFACE"
    rm -f "$OBSOLETE_FRAGMENT"
    rc-update add avahi-daemon default >/dev/null
    rc-service avahi-daemon restart
    rc-service avahi-daemon status >/dev/null
    printf 'mDNS discovery enabled for %s.local on %s:%s.\n' "$MDNS_HOSTNAME" "$LAN_INTERFACE" "$PORT"
else
    if [[ $DRY_RUN -eq 1 ]]; then
        printf 'Would remove %s and clear allow-interfaces or restore its prior value from %s.\n' "$AVAHI_SERVICE_FILE" "$ALLOW_STATE"
        exit 0
    fi
    rm -f "$AVAHI_SERVICE_FILE" "$OBSOLETE_FRAGMENT"
    if [[ -f "$ALLOW_STATE" && -f "$AVAHI_DAEMON_CONF" ]]; then
        replace_avahi_conf disable
        rm -f "$ALLOW_STATE"
    fi
    if rc-service avahi-daemon status >/dev/null 2>&1; then
        rc-service avahi-daemon restart
    fi
    printf 'mDNS discovery disabled; prior Avahi interface policy restored.\n'
fi
