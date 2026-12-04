#!/usr/bin/env bash
# Remove edge-dashboard without touching AdGuard, NetBird, or unrelated policy.
set -Eeuo pipefail

usage() {
    cat <<'USAGE'
Usage: bash uninstall.sh [options]
  --purge                Also remove dashboard config, secrets, and logs
  --keep-service         Keep the OpenRC service definition
  --install-dir DIR      Default: /usr/local/bin
  --config-dir DIR       Default: /etc/edge-dashboard
  --avahi-service FILE   Default: /etc/avahi/services/edge-dashboard.service
  --avahi-daemon-conf FILE Default: /etc/avahi/avahi-daemon.conf
  --firewall-file FILE   Default: /etc/edge-node/firewall.nft
  --dry-run              Show actions only
USAGE
}

PURGE=0
KEEP_SERVICE=0
INSTALL_DIR=/usr/local/bin
CONFIG_DIR=/etc/edge-dashboard
AVAHI_SERVICE=/etc/avahi/services/edge-dashboard.service
AVAHI_DAEMON_CONF=/etc/avahi/avahi-daemon.conf
FIREWALL_NFT=/etc/edge-node/firewall.nft
DRY_RUN=0
while (($#)); do
    case "$1" in
        --purge) PURGE=1; shift ;;
        --keep-service) KEEP_SERVICE=1; shift ;;
        --install-dir) INSTALL_DIR=${2:?missing dir}; shift 2 ;;
        --config-dir) CONFIG_DIR=${2:?missing dir}; shift 2 ;;
        --avahi-service) AVAHI_SERVICE=${2:?missing file}; shift 2 ;;
        --avahi-daemon-conf) AVAHI_DAEMON_CONF=${2:?missing file}; shift 2 ;;
        --firewall-file) FIREWALL_NFT=${2:?missing file}; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done
if [[ $DRY_RUN -eq 0 ]]; then
    [[ $(id -u) -eq 0 ]] || { printf 'Run as root.\n' >&2; exit 1; }
    [[ -f /etc/alpine-release ]] || { printf 'Alpine Linux required.\n' >&2; exit 1; }
fi

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

printf '=== Uninstalling edge-dashboard ===\n'
if [[ $KEEP_SERVICE -eq 0 ]]; then
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '[DRY-RUN] rc-service edge-dashboard stop; rc-update del edge-dashboard default\n'
    else
        rc-service edge-dashboard stop >/dev/null 2>&1 || true
        rc-update del edge-dashboard default >/dev/null 2>&1 || true
    fi
fi

# Close only comment-owned dashboard/mDNS access through the canonical policy.
if [[ -f "$CONFIG_DIR/config.yaml" && -f "$FIREWALL_NFT" && -x "$SCRIPT_DIR/enable-firewall-dashboard.sh" ]]; then
    args=(--disable --enable-mdns --config-dir "$CONFIG_DIR" --firewall-file "$FIREWALL_NFT")
    [[ $DRY_RUN -eq 1 ]] && args+=(--dry-run)
    "$SCRIPT_DIR/enable-firewall-dashboard.sh" "${args[@]}"
elif [[ $DRY_RUN -eq 0 ]]; then
    printf 'WARNING: Firewall helper or config is missing; dashboard-owned policy was not changed.\n' >&2
else
    printf '[DRY-RUN] Firewall cleanup skipped because canonical file is absent: %s\n' "$FIREWALL_NFT"
fi

# Remove only our service advertisement and restore the prior Avahi directive.
if [[ -f "$CONFIG_DIR/config.yaml" && -x "$SCRIPT_DIR/enable-discovery.sh" ]]; then
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '[DRY-RUN] rm -f %s\n' "$AVAHI_SERVICE"
        printf '[DRY-RUN] Would clear allow-interfaces in %s or restore its prior value\n' "$AVAHI_DAEMON_CONF"
    else
        AVAHI_SERVICE_FILE="$AVAHI_SERVICE" AVAHI_DAEMON_CONF="$AVAHI_DAEMON_CONF" \
            "$SCRIPT_DIR/enable-discovery.sh" --disable --config-dir "$CONFIG_DIR"
    fi
elif [[ $DRY_RUN -eq 0 ]]; then
    rm -f "$AVAHI_SERVICE" /etc/avahi/avahi-daemon.conf.d/edge-dashboard.conf
fi

if [[ $KEEP_SERVICE -eq 0 ]]; then
    if [[ $DRY_RUN -eq 1 ]]; then printf '[DRY-RUN] rm -f /etc/init.d/edge-dashboard\n';
    else rm -f /etc/init.d/edge-dashboard; fi
fi
if [[ $DRY_RUN -eq 1 ]]; then
    printf '[DRY-RUN] rm -f %s/edge-dashboard /etc/logrotate.d/edge-dashboard\n' "$INSTALL_DIR"
else
    rm -f "$INSTALL_DIR/edge-dashboard" /etc/logrotate.d/edge-dashboard
    rm -rf /run/edge-dashboard
fi

if [[ $PURGE -eq 1 ]]; then
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '[DRY-RUN] rm -rf %s /var/log/edge-dashboard /var/lib/edge-dashboard\n' "$CONFIG_DIR"
    else
        rm -rf "$CONFIG_DIR" /var/log/edge-dashboard /var/lib/edge-dashboard
    fi
else
    printf 'Preserved config/secrets in %s and logs in /var/log/edge-dashboard.\n' "$CONFIG_DIR"
fi

printf 'Untouched: AdGuard Home, NetBird, unrelated nftables tables/rules, and unrelated Avahi settings.\n'
printf '=== Uninstall complete ===\n'
