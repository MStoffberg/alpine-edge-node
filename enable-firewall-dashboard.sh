#!/usr/bin/env bash
# Manage dashboard-owned rules in the canonical edge_input policy.
set -Eeuo pipefail

usage() {
    cat <<'USAGE'
Usage: bash enable-firewall-dashboard.sh (--enable|--disable) [options]
  --enable-mdns          Manage the dashboard mDNS rule too
  --config-dir DIR       Default: /etc/edge-dashboard
  --firewall-file FILE   Default: /etc/edge-node/firewall.nft
  --dry-run              Render the candidate without changing state
USAGE
}

ACTION=""
CONFIG_DIR=/etc/edge-dashboard
FIREWALL_NFT=/etc/edge-node/firewall.nft
DRY_RUN=0
ENABLE_MDNS=0
while (($#)); do
    case "$1" in
        --enable) ACTION=enable; shift ;;
        --disable) ACTION=disable; shift ;;
        --enable-mdns) ENABLE_MDNS=1; shift ;;
        --config-dir) CONFIG_DIR=${2:?missing dir}; shift 2 ;;
        --firewall-file) FIREWALL_NFT=${2:?missing file}; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done
[[ -n "$ACTION" ]] || { usage >&2; exit 2; }
if [[ $DRY_RUN -eq 0 ]]; then
    [[ $(id -u) -eq 0 ]] || { printf 'Run as root.\n' >&2; exit 1; }
fi
for command_name in nft ip yq awk; do
    command -v "$command_name" >/dev/null || { printf '%s not found.\n' "$command_name" >&2; exit 1; }
done

CONFIG_FILE="$CONFIG_DIR/config.yaml"
[[ -f "$CONFIG_FILE" ]] || { printf 'ERROR: Config not found: %s\n' "$CONFIG_FILE" >&2; exit 1; }
[[ -f "$FIREWALL_NFT" ]] || { printf 'ERROR: Canonical firewall file not found: %s\n' "$FIREWALL_NFT" >&2; exit 1; }

parse_config() { yq -r "$1 // \"\"" "$CONFIG_FILE"; }
DASHBOARD_PORT=$(parse_config '.dashboard.port')
LAN_INTERFACE=$(parse_config '.discovery.lan_interface')
TRUSTED_CIDR=$(parse_config '.network.trusted_cidr')
[[ "$DASHBOARD_PORT" =~ ^[0-9]+$ ]] && ((DASHBOARD_PORT >= 1 && DASHBOARD_PORT <= 65535)) || {
    printf 'ERROR: dashboard.port must be an integer from 1 to 65535.\n' >&2; exit 1;
}

valid_ipv4_cidr() {
    local cidr=$1 address prefix octet
    [[ $cidr =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$ ]] || return 1
    address=${cidr%/*}
    IFS=. read -r -a octets <<< "$address"
    for octet in "${octets[@]}"; do ((10#$octet <= 255)) || return 1; done
}

if [[ "$ACTION" == enable ]]; then
    [[ -n "$LAN_INTERFACE" && "$LAN_INTERFACE" =~ ^[A-Za-z0-9_.-]+$ ]] || {
        printf 'ERROR: discovery.lan_interface required and must be a valid interface name.\n' >&2; exit 1;
    }
    ip link show "$LAN_INTERFACE" >/dev/null 2>&1 || {
        printf 'ERROR: Interface %s not found.\n' "$LAN_INTERFACE" >&2; exit 1;
    }
    valid_ipv4_cidr "$TRUSTED_CIDR" || {
        printf 'ERROR: Invalid trusted_cidr: %s\n' "$TRUSTED_CIDR" >&2; exit 1;
    }
fi

grep -Eq '^[[:space:]]*table[[:space:]]+inet[[:space:]]+edge_input[[:space:]]*\{' "$FIREWALL_NFT" || {
    printf 'ERROR: Canonical policy does not define table inet edge_input.\n' >&2; exit 1;
}
grep -Eq 'type[[:space:]]+filter[[:space:]]+hook[[:space:]]+input[[:space:]]+priority[[:space:]]+-5;[[:space:]]+policy[[:space:]]+drop;' "$FIREWALL_NFT" || {
    printf 'ERROR: Canonical policy does not preserve priority -5 / policy drop.\n' >&2; exit 1;
}

WORKDIR=$(mktemp -d /run/edge-firewall-dashboard.XXXXXX 2>/dev/null || mktemp -d)
cleanup() { rm -rf "$WORKDIR"; }
trap cleanup EXIT HUP INT TERM
RULES_FILE="$WORKDIR/rules.nft"
CANDIDATE="$WORKDIR/firewall.nft"
TRANSACTION="$WORKDIR/transaction.nft"
ROLLBACK="$WORKDIR/rollback.nft"
: > "$RULES_FILE"

if [[ "$ACTION" == enable ]]; then
    cat >> "$RULES_FILE" <<RULES
    iifname "$LAN_INTERFACE" ip saddr $TRUSTED_CIDR tcp dport $DASHBOARD_PORT accept comment "edge-dashboard LAN dashboard"
RULES
    if ip link show wt0 >/dev/null 2>&1; then
        cat >> "$RULES_FILE" <<RULES
    iifname "wt0" tcp dport $DASHBOARD_PORT accept comment "edge-dashboard NetBird dashboard"
RULES
    fi
    if [[ $ENABLE_MDNS -eq 1 ]]; then
        cat >> "$RULES_FILE" <<RULES
    iifname "$LAN_INTERFACE" ip saddr $TRUSTED_CIDR udp dport 5353 accept comment "edge-dashboard LAN mDNS"
RULES
    fi
fi

awk -v rules="$RULES_FILE" '
function opens(s, t) { t=s; return gsub(/\{/, "", t) }
function closes(s, t) { t=s; return gsub(/\}/, "", t) }
BEGIN { in_input=0; depth=0; inserted=0 }
{
    line=$0
    if (!in_input && line ~ /^[[:space:]]*chain[[:space:]]+input[[:space:]]*\{/) {
        in_input=1
        depth=opens(line) - closes(line)
        print line
        next
    }
    if (in_input) {
        new_depth=depth + opens(line) - closes(line)
        if (new_depth == 0) {
            while ((getline rule < rules) > 0) print rule
            close(rules)
            print line
            in_input=0
            inserted=1
            next
        }
        if (line !~ /edge-dashboard/) print line
        depth=new_depth
        next
    }
    print line
}
END { if (!inserted) exit 42 }
' "$FIREWALL_NFT" > "$CANDIDATE" || {
    printf 'ERROR: Could not locate and update chain input safely.\n' >&2; exit 1;
}

# Reassert the security contract after transformation.
grep -Eq 'type[[:space:]]+filter[[:space:]]+hook[[:space:]]+input[[:space:]]+priority[[:space:]]+-5;[[:space:]]+policy[[:space:]]+drop;' "$CANDIDATE" || {
    printf 'ERROR: Candidate policy changed priority or default policy.\n' >&2; exit 1;
}

if nft list table inet edge_input >/dev/null 2>&1; then
    printf 'delete table inet edge_input\n' > "$TRANSACTION"
fi
cat "$CANDIDATE" >> "$TRANSACTION"
nft -c -f "$TRANSACTION" || {
    printf 'ERROR: Firewall validation failed; nothing changed.\n' >&2; exit 1;
}

if [[ $DRY_RUN -eq 1 ]]; then
    cat "$CANDIDATE"
    printf '[DRY-RUN] Would validate delete+replacement with nft -c.\n'
    printf '[DRY-RUN] Would apply the validated transaction.\n'
    printf '[DRY-RUN] Would persist atomically to %s.\n' "$FIREWALL_NFT"
    exit 0
fi

cp -p "$FIREWALL_NFT" "$WORKDIR/firewall.before"
PERSIST_TMP=$(mktemp "${FIREWALL_NFT}.tmp.XXXXXX")
cat "$CANDIDATE" > "$PERSIST_TMP"
chmod --reference="$FIREWALL_NFT" "$PERSIST_TMP" 2>/dev/null || chmod 600 "$PERSIST_TMP"
chown --reference="$FIREWALL_NFT" "$PERSIST_TMP" 2>/dev/null || true
mv -f "$PERSIST_TMP" "$FIREWALL_NFT"

if ! nft -f "$TRANSACTION"; then
    cp -p "$WORKDIR/firewall.before" "$FIREWALL_NFT"
    if nft list table inet edge_input >/dev/null 2>&1; then
        printf 'delete table inet edge_input\n' > "$ROLLBACK"
    fi
    cat "$FIREWALL_NFT" >> "$ROLLBACK"
    nft -f "$ROLLBACK" || true
    printf 'ERROR: Applying candidate failed; persistent and live policy rolled back.\n' >&2
    exit 1
fi

printf 'Updated %s atomically; priority -5 / policy drop preserved.\n' "$FIREWALL_NFT"
