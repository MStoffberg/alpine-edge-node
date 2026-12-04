#!/usr/bin/env bash
# Update edge-dashboard binary and OpenRC service
# Preserves config, secrets, and logs

set -Eeuo pipefail

usage() {
    cat <<'USAGE'
Usage: bash update.sh [options]

Options:
  --binary PATH          Path to new edge-dashboard binary (default: ./edge-dashboard)
  --install-dir DIR      Binary install directory (default: /usr/local/bin)
  --restart              Restart service after update (default: true)
  --no-restart           Do not restart service after update
  --dry-run              Show what would be done without making changes
  --help                 Show this help

This script:
1. Backs up current binary
2. Installs new binary
3. Updates OpenRC init script if changed
4. Restarts service (unless --no-restart)

Preserves:
- /etc/edge-dashboard/config.yaml
- /etc/edge-dashboard/secrets.yaml
- /var/log/edge-dashboard/
USAGE
}

BINARY_PATH="./edge-dashboard"
INSTALL_DIR="/usr/local/bin"
RESTART=1
DRY_RUN=0

while (($#)); do
    case "$1" in
        --binary) BINARY_PATH=${2:?missing path}; shift 2 ;;
        --install-dir) INSTALL_DIR=${2:?missing dir}; shift 2 ;;
        --restart) RESTART=1; shift ;;
        --no-restart) RESTART=0; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

[[ $(id -u) -eq 0 ]] || { printf 'Run as root.\n' >&2; exit 1; }
[[ -f /etc/alpine-release ]] || { printf 'Alpine Linux required.\n' >&2; exit 1; }

BINARY_DEST="$INSTALL_DIR/edge-dashboard"

# Validate binary exists and is ELF
if [[ $DRY_RUN -eq 0 ]]; then
    [[ -f "$BINARY_PATH" ]] || { printf 'Binary not found: %s\n' "$BINARY_PATH" >&2; exit 1; }
    [[ -x "$BINARY_PATH" ]] || { printf 'Binary not executable: %s\n' "$BINARY_PATH" >&2; exit 1; }
    # Check ELF magic
    magic="$(head -c 4 "$BINARY_PATH" | od -An -tx1 | tr -d '[:space:]')"
    if [[ "$magic" != "7f454c46" ]]; then
        printf 'Binary is not a valid ELF executable: %s\n' "$BINARY_PATH" >&2
        exit 1
    fi
    # Test binary runs with --help
    if ! "$BINARY_PATH" --help >/dev/null 2>&1; then
        printf 'Binary failed --help check: %s\n' "$BINARY_PATH" >&2
        exit 1
    fi
fi

# Validate current binary exists
[[ -f "$BINARY_DEST" ]] || { printf 'Current binary not found: %s\n' "$BINARY_DEST" >&2; exit 1; }

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# Dry-run helper - executes commands directly, no eval/bash -c
run() {
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '[DRY-RUN] %s\n' "$*"
    else
        "$@"
    fi
}

echo "=== Updating edge-dashboard ==="

# Backup current binary
BACKUP="$BINARY_DEST.backup.$(date +%Y%m%d%H%M%S)"
EXISTING_CAPS=""
if command -v getcap >/dev/null 2>&1 && [[ -e "$BINARY_DEST" ]]; then
    EXISTING_CAPS=$(getcap "$BINARY_DEST" 2>/dev/null | awk '{print $2}')
fi
run cp "$BINARY_DEST" "$BACKUP"
printf 'Backed up current binary to %s\n' "$BACKUP"

# Install new binary
run cp "$BINARY_PATH" "$BINARY_DEST"
run chown root:root "$BINARY_DEST"
run chmod 755 "$BINARY_DEST"
if [[ -n "$EXISTING_CAPS" ]]; then
    command -v setcap >/dev/null || {
        printf 'setcap is required to preserve binary capabilities.\n' >&2
        exit 1
    }
    run setcap "$EXISTING_CAPS" "$BINARY_DEST"
fi
printf 'Installed new binary: %s\n' "$BINARY_DEST"

# Update OpenRC init script if present
INITD_SRC="$SCRIPT_DIR/edge-dashboard.initd"
INITD_DEST="/etc/init.d/edge-dashboard"
if [[ -f "$INITD_SRC" ]]; then
    if ! cmp -s "$INITD_SRC" "$INITD_DEST" 2>/dev/null; then
        run cp "$INITD_SRC" "$INITD_DEST"
        run chown root:root "$INITD_DEST"
        run chmod 755 "$INITD_DEST"
        printf 'Updated OpenRC service: %s\n' "$INITD_DEST"
    else
        printf 'OpenRC service unchanged\n'
    fi
fi

# Restart service if requested
if [[ $RESTART -eq 1 ]]; then
    if [[ $DRY_RUN -eq 0 ]]; then
        rc-service edge-dashboard restart || {
            printf 'WARNING: Service restart failed. Check logs.\n' >&2
        }
        printf 'Service restarted\n'
    else
        printf '[DRY-RUN] rc-service edge-dashboard restart\n'
    fi
else
    printf 'Service not restarted (use --restart or run: rc-service edge-dashboard restart)\n'
fi

printf '\n=== Update complete ===\n'
printf 'Binary: %s\n' "$BINARY_DEST"
printf 'Backup: %s\n' "$BACKUP"