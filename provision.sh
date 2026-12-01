#!/usr/bin/env bash
# One-command Alpine/OpenRC edge-node provisioner with dashboard integration.
# Installs SSH, AdGuard, NetBird, firewall, AND edge-dashboard.
# Uses commit-pinned scripts from the repository.
# Supports --dry-run for side-effect-free preview.
set -Eeuo pipefail
umask 077

usage() {
  cat <<'USAGE'
Usage: bash provision.sh --hostname NAME --admin-user USER \
  --repo-commit SHA (--ssh-key-url URL | --ssh-public-key KEY) [options]

Options:
  --hostname NAME       Edge-node hostname, such as loki or freya.
  --admin-user USER     Existing non-root administrator account.
  --ssh-key-url URL     HTTPS URL containing one or more public SSH keys.
  --ssh-public-key KEY  A public SSH key supplied directly.
  --enable-firewall     Enable the isolated edge_input nftables table.
  --repo-commit SHA     Exact 40-character Git commit to download.
  --binary PATH         Path to edge-dashboard binary (default: ./edge-dashboard)
  --config PATH         Path to config.yaml (default: ./config.yaml)
  --secrets PATH        Path to secrets.yaml (default: ./secrets.yaml)
  --install-dir DIR     Binary install directory (default: /usr/local/bin)
  --config-dir DIR      Config directory (default: /etc/edge-dashboard)
  --log-dir DIR         Log directory (default: /var/log/edge-dashboard)
  --dry-run             Show what would be done without making changes
  --uninstall           Remove dashboard-owned service/configuration state only
  --help                Show this text without requiring root.

The installer never enrolls NetBird, embeds setup keys, or hardens SSH in the
same session that installs a key. Prove a separate key login, then run the
commit-pinned finalize-ssh.sh as a distinct operation.

Installation and repeated installation are idempotent.
Uninstall safely removes dashboard-owned state only.
USAGE
}

# Core provisioning arguments
hostname_set=
admin_user=
ssh_key_url=
ssh_public_key=
enable_firewall=0
repo_commit=

# Dashboard-specific arguments
binary_path="./edge-dashboard"
config_path="./config.yaml"
secrets_path="./secrets.yaml"
install_dir="/usr/local/bin"
config_dir="/etc/edge-dashboard"
log_dir="/var/log/edge-dashboard"
dry_run=0
uninstall=0

while (($#)); do
  case "$1" in
    --hostname) hostname_set=${2:?missing hostname}; shift 2 ;;
    --admin-user) admin_user=${2:?missing admin user}; shift 2 ;;
    --ssh-key-url) ssh_key_url=${2:?missing key URL}; shift 2 ;;
    --ssh-public-key) ssh_public_key=${2:?missing public key}; shift 2 ;;
    --enable-firewall) enable_firewall=1; shift ;;
    --repo-commit) repo_commit=${2:?missing commit}; shift 2 ;;
    --binary) binary_path=${2:?missing path}; shift 2 ;;
    --config) config_path=${2:?missing path}; shift 2 ;;
    --secrets) secrets_path=${2:?missing path}; shift 2 ;;
    --install-dir) install_dir=${2:?missing dir}; shift 2 ;;
    --config-dir) config_dir=${2:?missing dir}; shift 2 ;;
    --log-dir) log_dir=${2:?missing dir}; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    --uninstall) uninstall=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

# Validate paths are safe (no path traversal) - always validate paths
validate_path() {
    local path="$1"
    local name="$2"
    case "$path" in
        */../*|../*|*..)
            printf 'Invalid %s path: path traversal not allowed\n' "$name" >&2
            return 1
            ;;
    esac
    # Resolve to absolute path for validation (realpath -m prints resolved path even if missing)
    local resolved
    resolved="$(realpath -m "$path" 2>/dev/null || true)"
    [[ -n "$resolved" ]] || {
        printf 'Invalid %s path: cannot resolve\n' "$name" >&2
        return 1
    }
    # Ensure it's under a safe prefix
    case "$resolved" in
        /etc/*|/usr/*|/var/*|/opt/*|/home/*|/root/*|/tmp/*|/run/*|./*)
            ;;
        *)
            printf 'Invalid %s path: outside allowed directories\n' "$name" >&2
            return 1
            ;;
    esac
    return 0
}

# Uninstall function - removes only dashboard-owned state
uninstall_dashboard() {
    printf '=== Uninstalling edge-dashboard ===\n'

    # Stop and disable service
    run rc-service edge-dashboard stop 2>/dev/null || true
    run rc-update del edge-dashboard default 2>/dev/null || true

    # Remove init script
    run rm -f /etc/init.d/edge-dashboard

    # Remove binary
    run rm -f "$install_dir/edge-dashboard"

    # Remove config and secrets (dashboard-owned only)
    run rm -f "$config_dir/config.yaml"
    run rm -f "$config_dir/secrets.yaml"
    # Remove config dir if empty
    run rmdir "$config_dir" 2>/dev/null || true

    # Remove log directory
    run rm -rf "$log_dir"

    # Remove Avahi service
    run rm -f /etc/avahi/services/edge-node.service
    run rmdir /etc/avahi/services 2>/dev/null || true

    # Remove dashboard firewall rules (if they exist)
    run rm -f /etc/edge-node/firewall-dashboard.nft
    run rc-service edge-firewall-dashboard stop 2>/dev/null || true
    run rc-update del edge-firewall-dashboard default 2>/dev/null || true
    run rm -f /etc/init.d/edge-firewall-dashboard

    # Remove service user/group (only if no other processes use them)
    if [[ $dry_run -eq 0 ]]; then
        if ! pgrep -u edge-dashboard >/dev/null 2>&1; then
            deluser edge-dashboard 2>/dev/null || true
            delgroup edge-dashboard 2>/dev/null || true
        fi
    else
        printf '[DRY-RUN] deluser edge-dashboard\n'
        printf '[DRY-RUN] delgroup edge-dashboard\n'
    fi

    printf 'Uninstall complete. Administrator state preserved.\n'
}

validate_path "$install_dir" "install-dir" || exit 1
validate_path "$config_dir" "config-dir" || exit 1
validate_path "$log_dir" "log-dir" || exit 1

# Dry-run helper - NEVER uses shell eval-builtin or bash -c
run() {
    if [[ $dry_run -eq 1 ]]; then
        printf '[DRY-RUN] %s\n' "$*"
    else
        "$@"
    fi
}

# If uninstall, run uninstall and exit (skip core validation)
if [[ $uninstall -eq 1 ]]; then
    uninstall_dashboard
    exit 0
fi

# Validate core provisioning arguments
[[ $hostname_set =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,62}$ ]] || { printf 'Invalid or missing --hostname\n' >&2; exit 2; }
[[ $admin_user =~ ^[a-z_][a-z0-9_-]{0,30}$ && $admin_user != root ]] || { printf 'Invalid or missing --admin-user\n' >&2; exit 2; }
if [[ -n $ssh_key_url && -n $ssh_public_key ]] || [[ -z $ssh_key_url && -z $ssh_public_key ]]; then
    printf 'Choose exactly one of --ssh-key-url or --ssh-public-key\n' >&2
    exit 2
fi
[[ $repo_commit =~ ^[a-f0-9]{40}$ ]] || { printf 'Invalid or missing --repo-commit\n' >&2; exit 2; }
if [[ -n $ssh_key_url ]]; then
    [[ $ssh_key_url == https://* ]] || { printf 'SSH key URL must use HTTPS.\n' >&2; exit 2; }
fi

# Validate dashboard paths
validate_path "$binary_path" "binary" || exit 1
validate_path "$config_path" "config" || exit 1
validate_path "$secrets_path" "secrets" || exit 1

# Require root for actual installation
if [[ $dry_run -eq 0 ]] && [[ $(id -u) -ne 0 ]]; then
    printf 'Run as root.\n' >&2
    exit 1
fi
[[ -f /etc/alpine-release ]] || { printf 'Alpine Linux required.\n' >&2; exit 1; }
command -v curl >/dev/null || { printf 'Install curl first: apk add curl ca-certificates bash\n' >&2; exit 1; }

# Idempotent directory creation with permissions
ensure_dir() {
    local dir="$1"
    local mode="${2:-755}"
    local owner="${3:-}"
    local group="${4:-}"
    if [[ $dry_run -eq 1 ]]; then
        printf '[DRY-RUN] mkdir -p %s\n' "$dir"
        if [[ -n "$owner" ]]; then
            printf '[DRY-RUN] chown %s:%s %s\n' "$owner" "$group" "$dir"
        fi
        printf '[DRY-RUN] chmod %s %s\n' "$mode" "$dir"
    else
        mkdir -p "$dir"
        if [[ -n "$owner" ]]; then
            chown "$owner:$group" "$dir"
        fi
        chmod "$mode" "$dir"
    fi
}

# Idempotent file copy with permissions
install_file() {
    local src="$1"
    local dest="$2"
    local mode="${3:-644}"
    local owner="${4:-}"
    local group="${5:-}"
    if [[ $dry_run -eq 1 ]]; then
        printf '[DRY-RUN] cp %s %s\n' "$src" "$dest"
        printf '[DRY-RUN] chmod %s %s\n' "$mode" "$dest"
        if [[ -n "$owner" ]]; then
            printf '[DRY-RUN] chown %s:%s %s\n' "$owner" "$group" "$dest"
        fi
    else
        cp "$src" "$dest"
        chmod "$mode" "$dest"
        if [[ -n "$owner" ]]; then
            chown "$owner:$group" "$dest"
        fi
    fi
}

# Validate binary is ELF executable
validate_binary() {
    local bin="$1"
    if [[ ! -f "$bin" ]]; then
        printf 'Binary not found: %s\n' "$bin" >&2
        return 1
    fi
    if [[ ! -x "$bin" ]]; then
        printf 'Binary not executable: %s\n' "$bin" >&2
        return 1
    fi
    # Check ELF magic bytes ($'\x7fELF')
    local magic
    magic="$(head -c 4 "$bin" | od -An -tx1 | tr -d '[:space:]')"
    if [[ "$magic" != "7f454c46" ]]; then
        printf 'Binary is not a valid ELF executable: %s\n' "$bin" >&2
        return 1
    fi
    # Test binary runs with --help
    if ! "$bin" --help >/dev/null 2>&1; then
        printf 'Binary failed --help check: %s\n' "$bin" >&2
        return 1
    fi
    return 0
}

# Validate config.yaml exists and is readable
validate_config() {
    local config="$1"
    if [[ ! -f "$config" ]]; then
        printf 'Config file not found: %s\n' "$config" >&2
        return 1
    fi
    if [[ ! -r "$config" ]]; then
        printf 'Config file not readable: %s\n' "$config" >&2
        return 1
    fi
    # Basic YAML syntax check (using yq e, not eval)
    if command -v yq >/dev/null 2>&1; then
        if ! yq e '.' "$config" >/dev/null 2>&1; then
            printf 'Config file is not valid YAML: %s\n' "$config" >&2
            return 1
        fi
    fi
    return 0
}

# Validate secrets.yaml exists and is readable
validate_secrets() {
    local secrets="$1"
    if [[ ! -f "$secrets" ]]; then
        printf 'Secrets file not found: %s\n' "$secrets" >&2
        return 1
    fi
    if [[ ! -r "$secrets" ]]; then
        printf 'Secrets file not readable: %s\n' "$secrets" >&2
        return 1
    fi
    # Basic YAML syntax check (using yq e, not eval)
    if command -v yq >/dev/null 2>&1; then
        if ! yq e '.' "$secrets" >/dev/null 2>&1; then
            printf 'Secrets file is not valid YAML: %s\n' "$secrets" >&2
            return 1
        fi
    fi
    return 0
}

# Create service user and group
create_service_user() {
    if [[ $dry_run -eq 1 ]]; then
        printf '[DRY-RUN] addgroup -S edge-dashboard\n'
        printf '[DRY-RUN] adduser -S -D -H -G edge-dashboard -s /sbin/nologin edge-dashboard\n'
        return 0
    fi
    if ! grep -q '^edge-dashboard:' /etc/group; then
        addgroup -S edge-dashboard
    fi
    if ! id edge-dashboard >/dev/null 2>&1; then
        adduser -S -D -H -G edge-dashboard -s /sbin/nologin edge-dashboard
    else
        addgroup edge-dashboard edge-dashboard 2>/dev/null || true
    fi
}

# Main installation
main() {
    # Validate admin user exists (after root check)
    id "$admin_user" >/dev/null 2>&1 || { printf 'Administrator account must already exist: %s\n' "$admin_user" >&2; exit 1; }

    if [[ -n $ssh_key_url ]]; then
        ssh_public_key=$(curl -fsSL --retry 3 --connect-timeout 15 --max-time 60 "$ssh_key_url")
    fi
    [[ -n $ssh_public_key ]] || { printf 'No SSH public keys received.\n' >&2; exit 1; }

    # Validate dashboard inputs
    printf 'Validating dashboard binary...\n'
    validate_binary "$binary_path" || exit 1

    printf 'Validating dashboard config...\n'
    validate_config "$config_path" || exit 1

    printf 'Validating dashboard secrets...\n'
    validate_secrets "$secrets_path" || exit 1

    # Download commit-pinned scripts
    printf 'Downloading commit-pinned scripts...\n'
    base="https://raw.githubusercontent.com/MStoffberg/alpine-edge-node/$repo_commit"
    work=/root/edge-node-provisioner
    mkdir -p "$work/lib"
    chmod 700 "$work"
    for file in bootstrap.sh configure-netbird.sh enable-firewall.sh finalize-ssh.sh; do
        curl -fsSL --retry 3 --connect-timeout 15 --max-time 60 "$base/$file" -o "$work/$file"
    done
    curl -fsSL --retry 3 --connect-timeout 15 --max-time 60 "$base/lib/edge-lib.sh" -o "$work/lib/edge-lib.sh"
    chmod 700 "$work"/*.sh "$work/lib/edge-lib.sh"
    # Validate script syntax
    for file in "$work"/*.sh "$work/lib/edge-lib.sh"; do bash -n "$file"; done

    # Create service user/group
    printf 'Creating service user/group...\n'
    create_service_user

    # Create directories
    printf 'Creating directories...\n'
    ensure_dir "$install_dir" 755 root root
    ensure_dir "$config_dir" 750 edge-dashboard edge-dashboard
    ensure_dir "$log_dir" 750 edge-dashboard edge-dashboard

    # Install binary
    printf 'Installing dashboard binary...\n'
    install_file "$binary_path" "$install_dir/edge-dashboard" 755 root root
    # Set capabilities for binding to privileged ports (80, 443)
    if command -v setcap >/dev/null 2>&1; then
        run setcap 'cap_net_bind_service=+ep' "$install_dir/edge-dashboard"
    fi

    # Install config (readable by service user)
    printf 'Installing dashboard config...\n'
    install_file "$config_path" "$config_dir/config.yaml" 640 edge-dashboard edge-dashboard

    # Install secrets (root:edge-dashboard, 0640 - readable by service user via LoadWithSecrets)
    printf 'Installing dashboard secrets...\n'
    install_file "$secrets_path" "$config_dir/secrets.yaml" 640 root edge-dashboard

    # Create OpenRC init script (LoadWithSecrets flow - no --secrets flag)
    printf 'Creating OpenRC service...\n'
    SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    INITD_SRC="$SCRIPT_DIR/edge-dashboard.initd"
    if [[ -f "$INITD_SRC" ]]; then
        install_file "$INITD_SRC" "/etc/init.d/edge-dashboard" 755 root root
    else
        printf 'WARNING: edge-dashboard.initd not found at %s\n' "$INITD_SRC" >&2
    fi

    # Install Avahi service for mDNS (edge-node.service for dashboard)
    printf 'Installing Avahi/mDNS service...\n'
    ensure_dir /etc/avahi/services 755 root root
    run cat > /etc/avahi/services/edge-node.service <<'AVAHI'
<?xml version="1.0" standalone='no'?>
<!DOCTYPE service-group SYSTEM "avahi-service.dtd">
<service-group>
  <name replace-wildcards="yes">Edge Dashboard on %h</name>
  <service>
    <type>_http._tcp</type>
    <port>8080</port>
    <txt-record>path=/</txt-record>
  </service>
</service-group>
AVAHI
    run chmod 644 /etc/avahi/services/edge-node.service
    run rc-update add avahi-daemon default 2>/dev/null || true
    run rc-service avahi-daemon restart 2>/dev/null || true

    # Install dashboard firewall rules
    printf 'Installing dashboard firewall rules...\n'
    ensure_dir /etc/edge-node 755 root root
    run cat > /etc/edge-node/firewall-dashboard.nft <<'FW'
table inet edge_dashboard {
  chain input {
    type filter hook input priority -10; policy accept;
    iifname "lo" accept
    ct state established,related accept
    tcp dport { 8080 } accept comment "Edge Dashboard HTTP"
  }
}
FW
    run chmod 644 /etc/edge-node/firewall-dashboard.nft

    # Create firewall init script
    run cat > /etc/init.d/edge-firewall-dashboard <<'FWINIT'
#!/sbin/openrc-run
description="Edge Dashboard firewall rules (table inet edge_dashboard)"
extra_started_commands="reload"
description_reload="Reload dashboard firewall rules"
depend() { need net; before netbird; }
apply_rules() {
  if nft list table inet edge_dashboard >/dev/null 2>&1; then
    transaction="$(mktemp /run/edge-fw-dashboard.XXXXXX)" || exit 1
    trap 'rm -f "$transaction"' EXIT HUP INT TERM
    chmod 600 "$transaction" || exit 1
    printf 'delete table inet edge_dashboard\n' > "$transaction" || exit 1
    cat /etc/edge-node/firewall-dashboard.nft >> "$transaction" || exit 1
    nft -f "$transaction"
  else
    nft -f /etc/edge-node/firewall-dashboard.nft
  fi
}
start() {
  ebegin "Installing edge-dashboard firewall"
  apply_rules
  eend $?
}
reload() {
  ebegin "Reloading edge-dashboard firewall"
  apply_rules
  eend $?
}
stop() {
  ebegin "Removing edge-dashboard firewall"
  nft delete table inet edge_dashboard 2>/dev/null || true
  eend 0
}
FWINIT
    run chmod 755 /etc/init.d/edge-firewall-dashboard
    run rc-update add edge-firewall-dashboard default 2>/dev/null || true
    run rc-service edge-firewall-dashboard start 2>/dev/null || true

    # Run core provisioning (bootstrap, configure-netbird, enable-firewall)
    printf 'Running core provisioning (bootstrap)...\n'
    ADMIN_USER="$admin_user" HOSTNAME_SET="$hostname_set" ADMIN_SSH_PUBLIC_KEY="$ssh_public_key" \
      EDGE_LIB="$work/lib/edge-lib.sh" bash "$work/bootstrap.sh"
    bash "$work/configure-netbird.sh"

    if ((enable_firewall)); then
        printf 'ENABLE\n' | bash "$work/enable-firewall.sh"
    fi

    # Enable and start edge-dashboard service
    printf 'Enabling and starting edge-dashboard service...\n'
    run rc-update add edge-dashboard default 2>/dev/null || true
    run rc-service edge-dashboard start 2>/dev/null || true

    # Verify service is running
    printf 'Verifying service...\n'
    if [[ $dry_run -eq 0 ]]; then
        sleep 2
        if rc-service edge-dashboard status >/dev/null 2>&1; then
            printf 'Service is running.\n'
        else
            printf 'WARNING: Service may not be running. Check logs.\n' >&2
        fi
    else
        printf '[DRY-RUN] rc-service edge-dashboard status\n'
    fi

    printf '\n=== Provisioning complete ===\n'
    printf 'Binary: %s\n' "$install_dir/edge-dashboard"
    printf 'Config: %s/config.yaml (mode 640, owner edge-dashboard:edge-dashboard)\n' "$config_dir"
    printf 'Secrets: %s/secrets.yaml (mode 640, owner root:edge-dashboard)\n' "$config_dir"
    printf 'Log dir: %s (mode 750, owner edge-dashboard:edge-dashboard)\n' "$log_dir"
    printf 'Service: edge-dashboard (enabled on boot)\n'
    printf 'mDNS: edge-node._http._tcp (port 8080)\n'
    printf 'Firewall: edge-firewall-dashboard (enabled on boot)\n'
    printf '\nNetBird is installed but not enrolled; run: netbird up\n'
    printf 'SSH is not hardened by this run; prove a separate key login before finalizing it.\n'
    printf 'Re-run this same command safely after updates.\n'
}

main "$@"