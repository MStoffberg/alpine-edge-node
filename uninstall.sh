#!/usr/bin/env bash
# Uninstall edge-dashboard from Alpine Linux
# Preserves config, secrets, and logs by default
# Does NOT touch AdGuard Home or NetBird

set -Eeuo pipefail

usage() {
    cat <<'USAGE'
Usage: bash uninstall.sh [options]

Options:
  --purge                Remove config, secrets, and logs (DANGEROUS)
  --keep-service         Keep OpenRC service (only remove binary)
  --install-dir DIR      Binary install directory (default: /usr/local/bin)
  --config-dir DIR       Config directory (default: /etc/edge-dashboard)
  --dry-run              Show what would be done without making changes
  --help                 Show this help

By default (no flags):
- Stops and disables edge-dashboard service
- Removes binary from /usr/local/bin
- Removes OpenRC init script
- Removes logrotate config
- PRESERVES: config.yaml, secrets.yaml, logs
- Does NOT touch: AdGuard Home, NetBird, avahi-daemon, firewall

With --purge:
- Also removes config directory, secrets, and logs
- Removes dashboard-owned Avahi service file (/etc/avahi/services/edge-dashboard.service)
- Removes dashboard-owned Avahi confinement config (/etc/avahi/avahi-daemon.conf.d/edge-dashboard.conf)
- Removes dashboard-owned nftables rules (edge_input chain rules with "edge-dashboard" comment)

NEVER removes AdGuard Home or NetBird regardless of flags.
USAGE
}

PURGE=0
KEEP_SERVICE=0
INSTALL_DIR="/usr/local/bin"
CONFIG_DIR="/etc/edge-dashboard"
DRY_RUN=0

while (($#)); do
    case "$1" in
        --purge) PURGE=1; shift ;;
        --keep-service) KEEP_SERVICE=1; shift ;;
        --install-dir) INSTALL_DIR=${2:?missing dir}; shift 2 ;;
        --config-dir) CONFIG_DIR=${2:?missing dir}; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

# Dry-run is informational only - does not require root
if [[ $DRY_RUN -eq 0 ]]; then
    [[ $(id -u) -eq 0 ]] || { printf 'Run as root.\n' >&2; exit 1; }
    [[ -f /etc/alpine-release ]] || { printf 'Alpine Linux required.\n' >&2; exit 1; }
else
    # For dry-run, still validate Alpine availability
    [[ -f /etc/alpine-release ]] || { printf 'Alpine Linux required.\n' >&2; exit 1; }
fi

BINARY_DEST="$INSTALL_DIR/edge-dashboard"
INITD_DEST="/etc/init.d/edge-dashboard"
LOGROTATE_FILE="/etc/logrotate.d/edge-dashboard"
LOG_DIR="/var/log/edge-dashboard"
RUN_DIR="/run/edge-dashboard"

# Dashboard-owned state files
AVAHI_SERVICE="/etc/avahi/services/edge-dashboard.service"
AVAHI_CONF="/etc/avahi/avahi-daemon.conf.d/edge-dashboard.conf"
NFTABLES_TABLE="inet edge_input"
NFTABLES_CHAIN="input"
# Marker to identify dashboard-owned nftables rules
NFT_DASHBOARD_COMMENT="edge-dashboard"

# Function to run or show command - dry-run is strictly informational
run() {
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '[DRY-RUN] %s\n' "$*"
    else
        "$@"
    fi
}

echo "=== Uninstalling edge-dashboard ==="

# Stop and disable service (unless --keep-service)
if [[ $KEEP_SERVICE -eq 0 ]]; then
    run rc-service edge-dashboard stop >/dev/null 2>&1 || true
    run rc-update del edge-dashboard default >/dev/null 2>&1 || true
    printf 'Service stopped and disabled\n'
else
    printf 'Keeping service (--keep-service)\n'
fi

# Remove binary
if [[ -f "$BINARY_DEST" ]]; then
    run rm -f "$BINARY_DEST"
    printf 'Removed binary: %s\n' "$BINARY_DEST"
else
    printf 'Binary not found: %s\n' "$BINARY_DEST"
fi

# Remove OpenRC init script (unless --keep-service)
if [[ $KEEP_SERVICE -eq 0 && -f "$INITD_DEST" ]]; then
    run rm -f "$INITD_DEST"
    printf 'Removed OpenRC service: %s\n' "$INITD_DEST"
fi

# Remove logrotate config
if [[ -f "$LOGROTATE_FILE" ]]; then
    run rm -f "$LOGROTATE_FILE"
    printf 'Removed logrotate config: %s\n' "$LOGROTATE_FILE"
fi

# Remove run directory
if [[ -d "$RUN_DIR" ]]; then
    run rm -rf "$RUN_DIR"
    printf 'Removed run directory: %s\n' "$RUN_DIR"
fi

# Purge config, secrets, logs if requested
if [[ $PURGE -eq 1 ]]; then
    printf '\n!!! PURGE MODE: Removing config, secrets, logs, and dashboard-owned network state !!!\n'
    if [[ -d "$CONFIG_DIR" ]]; then
        run rm -rf "$CONFIG_DIR"
        printf 'Removed config directory: %s\n' "$CONFIG_DIR"
    fi
    if [[ -d "$LOG_DIR" ]]; then
        run rm -rf "$LOG_DIR"
        printf 'Removed log directory: %s\n' "$LOG_DIR"
    fi

    # Remove dashboard-owned Avahi service file
    if [[ -f "$AVAHI_SERVICE" ]]; then
        run rm -f "$AVAHI_SERVICE"
        printf 'Removed Avahi service: %s\n' "$AVAHI_SERVICE"
        # Reload avahi-daemon if running
        if run rc-service avahi-daemon status >/dev/null 2>&1; then
            run rc-service avahi-daemon reload >/dev/null 2>&1 || true
            printf 'Reloaded avahi-daemon\n'
        fi
    else
        printf 'Avahi service not found: %s\n' "$AVAHI_SERVICE"
    fi

    # Remove dashboard-owned Avahi confinement config
    if [[ -f "$AVAHI_CONF" ]]; then
        run rm -f "$AVAHI_CONF"
        printf 'Removed Avahi confinement config: %s\n' "$AVAHI_CONF"
        # Remove dir if empty
        run rmdir "$(dirname "$AVAHI_CONF")" 2>/dev/null || true
        # Reload avahi-daemon if running
        if run rc-service avahi-daemon status >/dev/null 2>&1; then
            run rc-service avahi-daemon reload >/dev/null 2>&1 || true
            printf 'Reloaded avahi-daemon\n'
        fi
    else
        printf 'Avahi confinement config not found: %s\n' "$AVAHI_CONF"
    fi

    # Remove dashboard-owned nftables rules from edge_input chain
    # Only removes rules with the "edge-dashboard" comment marker
    if command -v nft >/dev/null 2>&1; then
        # List rules in edge_input chain with handles
        mapfile -t RULE_HANDLES < <(run nft -a list chain "$NFTABLES_TABLE" "$NFTABLES_CHAIN" 2>/dev/null | grep -E "$NFT_DASHBOARD_COMMENT" | sed -E 's/.* handle ([0-9]+).*/\1/' || true)
        if [[ ${#RULE_HANDLES[@]} -gt 0 ]]; then
            for handle in "${RULE_HANDLES[@]}"; do
                run nft delete rule "$NFTABLES_TABLE" "$NFTABLES_CHAIN" handle "$handle" 2>/dev/null || true
            done
            printf 'Removed %d dashboard-owned nftables rule(s) from %s %s\n' "${#RULE_HANDLES[@]}" "$NFTABLES_TABLE" "$NFTABLES_CHAIN"
        else
            printf 'No dashboard-owned nftables rules found in %s %s\n' "$NFTABLES_TABLE" "$NFTABLES_CHAIN"
        fi
    else
        printf 'nft command not found, skipping firewall cleanup\n'
    fi

    # Migration/cleanup: remove obsolete enable-firewall-dashboard.sh state if present
    # (This script was used in older versions and created transient rules)
    if [[ -f "/usr/local/bin/enable-firewall-dashboard.sh" ]]; then
        run rm -f "/usr/local/bin/enable-firewall-dashboard.sh"
        printf 'Removed obsolete enable-firewall-dashboard.sh\n'
    fi
    if [[ -f "/usr/local/bin/enable-discovery.sh" ]]; then
        run rm -f "/usr/local/bin/enable-discovery.sh"
        printf 'Removed obsolete enable-discovery.sh\n'
    fi

else
    printf '\nPreserved (use --purge to remove):\n'
    [[ -d "$CONFIG_DIR" ]] && printf '  Config:  %s\n' "$CONFIG_DIR"
    [[ -d "$LOG_DIR" ]] && printf '  Logs:    %s\n' "$LOG_DIR"
    printf '  Avahi service: %s\n' "$AVAHI_SERVICE"
    printf '  Avahi confinement: %s\n' "$AVAHI_CONF"
    printf '  Dashboard nftables rules in %s %s\n' "$NFTABLES_TABLE" "$NFTABLES_CHAIN"
fi

# Explicitly state what we do NOT touch
printf '\n=== Untouched (by design) ===\n'
printf 'AdGuard Home:     /opt/adguardhome/, /etc/adguardhome/, /var/lib/adguard/\n'
printf 'NetBird:          /etc/netbird/, /var/lib/netbird/\n'
printf 'Avahi daemon:     /etc/avahi/, service unchanged (except dashboard service/conf if --purge)\n'
printf 'Firewall:         inet edge_input table unchanged (except dashboard rules if --purge)\n'

printf '\n=== Uninstall complete ===\n'