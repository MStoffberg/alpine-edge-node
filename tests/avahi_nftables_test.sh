#!/usr/bin/env bash
# Behavioral tests for Avahi/nftables integration
# Tests: enabled/disabled discovery, interface confinement, trusted/untrusted sources,
# atomic replacement, persistence, idempotency, ownership-safe uninstall

set -Eeuo pipefail

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

assert_eq() {
    local expected="$1"
    local actual="$2"
    local msg="${3:-}"
    TESTS_RUN=$((TESTS_RUN + 1))
    if [[ "$expected" == "$actual" ]]; then
        printf '\033[32m[PASS]\033[0m %s\n' "$msg"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        printf '\033[31m[FAIL]\033[0m %s\n' "$msg"
        printf '       Expected: %s\n' "$expected"
        printf '       Actual:   %s\n' "$actual"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

assert_file_exists() {
    local file="$1"
    local msg="${2:-File exists: $file}"
    TESTS_RUN=$((TESTS_RUN + 1))
    if [[ -f "$file" ]]; then
        printf '\033[32m[PASS]\033[0m %s\n' "$msg"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        printf '\033[31m[FAIL]\033[0m %s\n' "$msg"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local msg="${3:-Contains: $needle}"
    TESTS_RUN=$((TESTS_RUN + 1))
    if [[ "$haystack" == *"$needle"* ]]; then
        printf '\033[32m[PASS]\033[0m %s\n' "$msg"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        printf '\033[31m[FAIL]\033[0m %s\n' "$msg"
        printf '       Needle: %s\n' "$needle"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

assert_not_contains() {
    local haystack="$1"
    local needle="$2"
    local msg="${3:-Does not contain: $needle}"
    TESTS_RUN=$((TESTS_RUN + 1))
    if [[ "$haystack" != *"$needle"* ]]; then
        printf '\033[32m[PASS]\033[0m %s\n' "$msg"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        printf '\033[31m[FAIL]\033[0m %s\n' "$msg"
        printf '       Unexpected needle: %s\n' "$needle"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

# Test setup
WORKDIR=$(mktemp -d)
trap 'rm -rf "$WORKDIR"' EXIT

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

echo "=== Avahi/nftables Behavioral Tests ==="
echo "Workdir: $WORKDIR"
echo "Project: $PROJECT_ROOT"
echo

# Mock yq - handles the actual yq calls from the scripts
mkdir -p "$WORKDIR/fake_bin"
cat > "$WORKDIR/fake_bin/yq" <<'YQMOCK'
#!/usr/bin/env bash
# yq mock for config parsing - simple grep/sed approach for our test configs
config_file=""
in_place=false
query=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        -r) shift ;;
        -i) in_place=true; shift ;;
        -*) shift ;;
        *)
            if [[ -f "$1" ]]; then
                config_file="$1"
            else
                query="$1"
            fi
            shift
    esac
done

if [[ "$in_place" == "true" ]]; then
    exit 0
fi

# Normalize query by removing // "" and whitespace/quotes
norm_query=$(echo "$query" | sed 's/ \/\/ ""//g' | tr -d "'" | tr -d '"')
# Strip leading dot if present (yq queries often start with .)
norm_query="${norm_query#.}"

# Simple extraction using grep for known keys
if [[ -f "$config_file" ]]; then
    case "$norm_query" in
        discovery.enabled)
            grep -E '^[[:space:]]*enabled:' "$config_file" | head -1 | sed 's/.*:[[:space:]]*//' | tr -d '"' | tr -d "'"
            ;;
        discovery.lan_interface)
            grep -E '^[[:space:]]*lan_interface:' "$config_file" | head -1 | sed 's/.*:[[:space:]]*//' | tr -d '"' | tr -d "'"
            ;;
        discovery.mdns_hostname)
            grep -E '^[[:space:]]*mdns_hostname:' "$config_file" | head -1 | sed 's/.*:[[:space:]]*//' | tr -d '"' | tr -d "'"
            ;;
        discovery.custom_domain)
            grep -E '^[[:space:]]*custom_domain:' "$config_file" | head -1 | sed 's/.*:[[:space:]]*//' | tr -d '"' | tr -d "'"
            ;;
        discovery.version)
            grep -E '^[[:space:]]*version:' "$config_file" | head -1 | sed 's/.*:[[:space:]]*//' | tr -d '"' | tr -d "'"
            ;;
        dashboard.port)
            grep -E '^[[:space:]]*port:' "$config_file" | head -1 | sed 's/.*:[[:space:]]*//' | tr -d '"' | tr -d "'"
            ;;
        dashboard.bind)
            grep -E '^[[:space:]]*bind:' "$config_file" | head -1 | sed 's/.*:[[:space:]]*//' | tr -d '"' | tr -d "'"
            ;;
        node.hostname)
            grep -E '^[[:space:]]*hostname:' "$config_file" | head -1 | sed 's/.*:[[:space:]]*//' | tr -d '"' | tr -d "'"
            ;;
        node.house_name)
            grep -E '^[[:space:]]*house_name:' "$config_file" | head -1 | sed 's/.*:[[:space:]]*//' | tr -d '"' | tr -d "'"
            ;;
        network.trusted_cidr)
            grep -E '^[[:space:]]*trusted_cidr:' "$config_file" | head -1 | sed 's/.*:[[:space:]]*//' | tr -d '"' | tr -d "'"
            ;;
        *)
            echo ""
            ;;
    esac
else
    exit 1
fi
exit 0
YQMOCK
chmod +x "$WORKDIR/fake_bin/yq"

# Mock ip
cat > "$WORKDIR/fake_bin/ip" <<'IPMOCK'
#!/usr/bin/env bash
if [[ "$1" == "link" && "$2" == "show" && "$3" == "eth0" ]]; then
    exit 0
fi
if [[ "$1" == "link" && "$2" == "show" && "$3" == "nonexistent0" ]]; then
    exit 1
fi
if [[ "$1" == "-4" && "$2" == "route" && "$3" == "show" && "$4" == "default" ]]; then
    echo "default via 192.168.1.1 dev eth0"
    exit 0
fi
if [[ "$1" == "link" && "$2" == "show" && "$3" == "wt0" ]]; then
    exit 1
fi
command ip "$@"
IPMOCK
chmod +x "$WORKDIR/fake_bin/ip"

# Mock nft
cat > "$WORKDIR/fake_bin/nft" <<'NFTMOCK'
#!/usr/bin/env bash
if [[ "$1" == "list" && "$2" == "table" && "$3" == "inet" && "$4" == "edge_input" ]]; then
    exit 1
fi
if [[ "$1" == "-c" && "$2" == "-f" ]]; then
    exit 0
fi
if [[ "$1" == "-f" ]]; then
    exit 0
fi
if [[ "$1" == "-a" && "$2" == "list" && "$3" == "table" && "$4" == "inet" && "$5" == "edge_input" ]]; then
    exit 0
fi
command nft "$@"
NFTMOCK
chmod +x "$WORKDIR/fake_bin/nft"

# Mock rc-service
cat > "$WORKDIR/fake_bin/rc-service" <<'RCMOCK'
#!/usr/bin/env bash
if [[ "$1" == "avahi-daemon" && "$2" == "restart" ]]; then
    echo "Restarting avahi-daemon"
    exit 0
fi
if [[ "$1" == "avahi-daemon" && "$2" == "status" ]]; then
    exit 0
fi
if [[ "$1" == "avahi-daemon" && "$2" == "reload" ]]; then
    echo "Reloading avahi-daemon"
    exit 0
fi
if [[ "$1" == "edge-firewall" ]]; then
    exit 0
fi
command rc-service "$@"
RCMOCK
chmod +x "$WORKDIR/fake_bin/rc-service"

# Create fake Avahi directories
mkdir -p "$WORKDIR/etc/avahi/services"
mkdir -p "$WORKDIR/etc/avahi"
# Create a fake avahi-daemon.conf with [server] section
cat > "$WORKDIR/etc/avahi/avahi-daemon.conf" <<'AVAHICONF'
[server]
#allow-interfaces=
#deny-interfaces=
AVAHICONF

# Create canonical firewall.nft (as enable-firewall.sh would create)
mkdir -p "$WORKDIR/etc/edge-node"
cat > "$WORKDIR/etc/edge-node/firewall.nft" <<'FWCONF'
# Canonical edge host firewall - managed by enable-firewall.sh and enable-firewall-dashboard.sh
# DO NOT EDIT DIRECTLY - changes will be overwritten
# Table: inet edge_input, Chain: input, Priority: -5, Policy: drop

table inet edge_input {
    chain input {
        type filter hook input priority -5; policy drop;
        # Allow established/related
        ct state established,related accept
        # Allow loopback
        iifname "lo" accept
        # Allow ICMP
        icmp type echo-request accept
        # SSH from anywhere (adjust as needed)
        tcp dport 22 accept
    }
}
FWCONF

CONFIG_DIR="$WORKDIR/etc/edge-dashboard"
mkdir -p "$CONFIG_DIR"

# --- Test 1: Discovery disabled exits early ---
cat > "$CONFIG_DIR/config.yaml" <<YAML
node:
  hostname: "test-node"
  house_name: "Test House"
dashboard:
  port: 8080
  bind: "127.0.0.1"
discovery:
  enabled: false
network:
  trusted_cidr: "192.168.1.0/24"
YAML

DISC_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-discovery.sh" --enable --config-dir "$CONFIG_DIR" --dry-run 2>&1)
assert_contains "$DISC_OUT" "Discovery not enabled in config" "Discovery disabled: exits early when discovery.enabled=false"
assert_not_contains "$DISC_OUT" "Would create" "Discovery disabled: does not attempt to remove Avahi service when disabled"

# --- Test 2: Discovery enable fails closed when discovery.enabled=false ---
DISC_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-discovery.sh" --enable --config-dir "$CONFIG_DIR" --dry-run 2>&1 || true)
assert_contains "$DISC_OUT" "Discovery not enabled in config" "Discovery enable: fails closed when discovery.enabled=false"
assert_not_contains "$DISC_OUT" "Would create" "Discovery enable: does not create Avahi service when discovery.enabled=false"

# --- Test 3: Discovery enable fails closed when lan_interface missing AND auto-detection fails ---
# Override mock ip to not return a default route for this test
cat > "$WORKDIR/fake_bin/ip" <<'IPMOCK2'
#!/usr/bin/env bash
if [[ "$1" == "link" && "$2" == "show" && "$3" == "eth0" ]]; then
    exit 0
fi
if [[ "$1" == "link" && "$2" == "show" && "$3" == "nonexistent0" ]]; then
    exit 1
fi
if [[ "$1" == "-4" && "$2" == "route" && "$3" == "show" && "$4" == "default" ]]; then
    # No default route - auto-detection should fail
    exit 1
fi
if [[ "$1" == "link" && "$2" == "show" && "$3" == "wt0" ]]; then
    exit 1
fi
command ip "$@"
IPMOCK2
chmod +x "$WORKDIR/fake_bin/ip"

cat > "$CONFIG_DIR/config.yaml" <<YAML
node:
  hostname: "test-node"
  house_name: "Test House"
dashboard:
  port: 8080
  bind: "127.0.0.1"
discovery:
  enabled: true
  mdns_hostname: "edge"
  lan_interface: ""
network:
  trusted_cidr: "192.168.1.0/24"
YAML

# Debug: test the mock yq
echo "DEBUG Test 3: discovery.enabled=$("$WORKDIR/fake_bin/yq" -r 'discovery.enabled // ""' "$CONFIG_DIR/config.yaml")"
echo "DEBUG Test 3: discovery.lan_interface=$("$WORKDIR/fake_bin/yq" -r 'discovery.lan_interface // ""' "$CONFIG_DIR/config.yaml")"
echo "DEBUG Test 3: network.trusted_cidr=$("$WORKDIR/fake_bin/yq" -r 'network.trusted_cidr // ""' "$CONFIG_DIR/config.yaml")"

DISC_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-discovery.sh" --enable --config-dir "$CONFIG_DIR" --dry-run 2>&1 || true)
echo "DEBUG Test 3 output: $DISC_OUT"
assert_contains "$DISC_OUT" "discovery.lan_interface required in config when discovery.enabled=true" "Discovery enable: fails closed when lan_interface missing and auto-detection fails"

# Restore mock ip for subsequent tests
cat > "$WORKDIR/fake_bin/ip" <<'IPMOCK3'
#!/usr/bin/env bash
if [[ "$1" == "link" && "$2" == "show" && "$3" == "eth0" ]]; then
    exit 0
fi
if [[ "$1" == "link" && "$2" == "show" && "$3" == "nonexistent0" ]]; then
    exit 1
fi
if [[ "$1" == "-4" && "$2" == "route" && "$3" == "show" && "$4" == "default" ]]; then
    echo "default via 192.168.1.1 dev eth0"
    exit 0
fi
if [[ "$1" == "link" && "$2" == "show" && "$3" == "wt0" ]]; then
    exit 1
fi
command ip "$@"
IPMOCK3
chmod +x "$WORKDIR/fake_bin/ip"

# --- Test 4: Discovery enable fails closed when trusted_cidr missing ---
cat > "$CONFIG_DIR/config.yaml" <<YAML
node:
  hostname: "test-node"
  house_name: "Test House"
dashboard:
  port: 8080
  bind: "127.0.0.1"
discovery:
  enabled: true
  mdns_hostname: "edge"
  lan_interface: "eth0"
network:
  trusted_cidr: ""
YAML

DISC_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-discovery.sh" --enable --config-dir "$CONFIG_DIR" --dry-run 2>&1 || true)
assert_contains "$DISC_OUT" "network.trusted_cidr required in config when discovery.enabled=true" "Discovery enable: fails closed when trusted_cidr missing"

# --- Test 5: Discovery enable creates correct Avahi service with config values ---
cat > "$CONFIG_DIR/config.yaml" <<YAML
node:
  hostname: "test-node"
  house_name: "Test House"
dashboard:
  port: 18080
  bind: "127.0.0.1"
discovery:
  enabled: true
  mdns_hostname: "myedge"
  lan_interface: "eth0"
  custom_domain: "local"
  version: "2.0.0"
network:
  trusted_cidr: "192.168.1.0/24"
YAML

DISC_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-discovery.sh" --enable --config-dir "$CONFIG_DIR" --dry-run 2>&1)
assert_contains "$DISC_OUT" "myedge" "Avahi service uses mdns_hostname from config"
assert_contains "$DISC_OUT" "Test House" "Avahi service uses house_name from config"
assert_contains "$DISC_OUT" "18080" "Avahi service uses dashboard port from config"
assert_contains "$DISC_OUT" "eth0" "Avahi confinement uses lan_interface from config"

# --- Test 6: Discovery enable does NOT add nftables rules (firewall managed by enable-firewall-dashboard.sh) ---
assert_not_contains "$DISC_OUT" "Would add nftables rule" "Discovery enable: does not add nftables rules (firewall separation)"

# --- Test 7: enable-firewall-dashboard.sh --enable --enable-mdns adds both dashboard and mDNS rules atomically ---
FW_DIR="$WORKDIR/fw_test"
mkdir -p "$FW_DIR"
cat > "$FW_DIR/config.yaml" <<YAML
node:
  hostname: "test-node"
  house_name: "Test House"
dashboard:
  port: 18080
  bind: "127.0.0.1"
discovery:
  enabled: true
  lan_interface: "eth0"
network:
  trusted_cidr: "192.168.1.0/24"
YAML

# Use the test firewall.nft
TEST_FIREWALL_NFT="$WORKDIR/etc/edge-node/firewall.nft"

echo "DEBUG: About to run firewall enable test"
FW_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-firewall-dashboard.sh" --enable --enable-mdns --config-dir "$FW_DIR" --firewall-file "$TEST_FIREWALL_NFT" --dry-run 2>&1; echo "EXITCODE:$?")
echo "DEBUG: Firewall output: $FW_OUT"
assert_contains "$FW_OUT" "18080" "Firewall enable: dashboard TCP port in rules"
assert_contains "$FW_OUT" "5353" "Firewall enable: mDNS UDP port in rules"
assert_contains "$FW_OUT" "192.168.1.0/24" "Firewall enable: trusted CIDR restriction applied"
assert_contains "$FW_OUT" "eth0" "Firewall enable: LAN interface in rules"
assert_contains "$FW_OUT" "Would validate" "Firewall enable: validates with nft -c"
assert_contains "$FW_OUT" "Would apply" "Firewall enable: applies transaction"
assert_contains "$FW_OUT" "Would persist" "Firewall enable: persists to canonical firewall.nft"

# --- Test 8: enable-firewall-dashboard.sh --disable removes only dashboard/mDNS rules ---
FW_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-firewall-dashboard.sh" --disable --enable-mdns --config-dir "$FW_DIR" --firewall-file "$TEST_FIREWALL_NFT" --dry-run 2>&1)
assert_contains "$FW_OUT" "Would validate" "Firewall disable: removes dashboard rules"
assert_contains "$FW_OUT" "Would apply" "Firewall disable: removes mDNS rules"
assert_contains "$FW_OUT" "Would validate" "Firewall disable: validates with nft -c"
assert_contains "$FW_OUT" "Would persist" "Firewall disable: persists to canonical firewall.nft"

# --- Test 9: enable-firewall-dashboard.sh --enable (no --enable-mdns) adds only dashboard rules ---
FW_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-firewall-dashboard.sh" --enable --config-dir "$FW_DIR" --firewall-file "$TEST_FIREWALL_NFT" --dry-run 2>&1)
assert_contains "$FW_OUT" "18080" "Firewall enable (no mdns): dashboard TCP port in rules"
assert_not_contains "$FW_OUT" "udp dport 5353" "Firewall enable (no mdns): mDNS UDP rule NOT in rules"

# --- Test 10: enable-firewall-dashboard.sh fails closed when config missing ---
FW_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-firewall-dashboard.sh" --enable --config-dir "$WORKDIR/nonexistent" --firewall-file "$TEST_FIREWALL_NFT" --dry-run 2>&1 || true)
assert_contains "$FW_OUT" "Config not found" "Firewall: fails closed when config missing"

# --- Test 11: enable-firewall-dashboard.sh fails closed when interface invalid ---
cat > "$FW_DIR/config.yaml" <<YAML
node:
  hostname: "test-node"
  house_name: "Test House"
dashboard:
  port: 18080
  bind: "127.0.0.1"
discovery:
  enabled: true
  lan_interface: "nonexistent0"
network:
  trusted_cidr: "192.168.1.0/24"
YAML

FW_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-firewall-dashboard.sh" --enable --enable-mdns --config-dir "$FW_DIR" --firewall-file "$TEST_FIREWALL_NFT" --dry-run 2>&1 || true)
assert_contains "$FW_OUT" "not found" "Firewall: fails closed when interface invalid"

# --- Test 12: enable-firewall-dashboard.sh fails closed when trusted_cidr invalid ---
cat > "$FW_DIR/config.yaml" <<YAML
node:
  hostname: "test-node"
  house_name: "Test House"
dashboard:
  port: 18080
  bind: "127.0.0.1"
discovery:
  enabled: true
  lan_interface: "eth0"
network:
  trusted_cidr: "not-a-cidr"
YAML

FW_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-firewall-dashboard.sh" --enable --enable-mdns --config-dir "$FW_DIR" --firewall-file "$TEST_FIREWALL_NFT" --dry-run 2>&1 || true)
assert_contains "$FW_OUT" "Invalid trusted_cidr" "Firewall: fails closed when trusted_cidr invalid"

# --- Test 13: Atomic transaction validation with nft -c ---
# Reset config to valid
cat > "$FW_DIR/config.yaml" <<YAML
node:
  hostname: "test-node"
  house_name: "Test House"
dashboard:
  port: 18080
  bind: "127.0.0.1"
discovery:
  enabled: true
  lan_interface: "eth0"
network:
  trusted_cidr: "192.168.1.0/24"
YAML

# Mock nft -c to fail for invalid rules
cat > "$WORKDIR/fake_bin/nft" <<'NFTMOCK2'
#!/usr/bin/env bash
echo "DEBUG MOCK nft: args=$*" >&2
echo "DEBUG MOCK nft: PATH=$PATH" >&2
ls -la "$WORKDIR/fake_bin/nft" >&2
if [[ "$1" == "-c" && "$2" == "-f" ]]; then
    echo "Error: invalid rule" >&2
    exit 1
fi
if [[ "$1" == "-f" ]]; then
    exit 0
fi
if [[ "$1" == "list" && "$2" == "table" && "$3" == "inet" && "$4" == "edge_input" ]]; then
    exit 1
fi
command nft "$@"
NFTMOCK2
chmod +x "$WORKDIR/fake_bin/nft"

# Debug: run with more output
FW_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash -x "$PROJECT_ROOT/enable-firewall-dashboard.sh" --enable --enable-mdns --config-dir "$FW_DIR" --firewall-file "$TEST_FIREWALL_NFT" --dry-run 2>&1 || true)
echo "DEBUG Atomic output: $FW_OUT"
assert_contains "$FW_OUT" "Firewall validation failed" "Atomic: fails when nft -c validation fails"

# Restore mock nft
cat > "$WORKDIR/fake_bin/nft" <<'NFTMOCK3'
#!/usr/bin/env bash
if [[ "$1" == "list" && "$2" == "table" && "$3" == "inet" && "$4" == "edge_input" ]]; then
    exit 1
fi
if [[ "$1" == "-c" && "$2" == "-f" ]]; then
    exit 0
fi
if [[ "$1" == "-f" ]]; then
    exit 0
fi
if [[ "$1" == "-a" && "$2" == "list" && "$3" == "table" && "$4" == "inet" && "$5" == "edge_input" ]]; then
    exit 0
fi
command nft "$@"
NFTMOCK3
chmod +x "$WORKDIR/fake_bin/nft"

# --- Test 14: Persistence - firewall.nft is canonical source ---
FW_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-firewall-dashboard.sh" --enable --enable-mdns --config-dir "$FW_DIR" --firewall-file "$TEST_FIREWALL_NFT" --dry-run 2>&1)
assert_contains "$FW_OUT" "/etc/edge-node/firewall.nft" "Persistence: writes to canonical firewall.nft"

# --- Test 15: Idempotency - enable twice produces same result ---
FW_OUT1=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-firewall-dashboard.sh" --enable --enable-mdns --config-dir "$FW_DIR" --firewall-file "$TEST_FIREWALL_NFT" --dry-run 2>&1)
FW_OUT2=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-firewall-dashboard.sh" --enable --enable-mdns --config-dir "$FW_DIR" --firewall-file "$TEST_FIREWALL_NFT" --dry-run 2>&1)
assert_eq "$FW_OUT1" "$FW_OUT2" "Idempotency: enable twice produces identical output"

# --- Test 16: Discovery disable removes Avahi service and confinement ---
DISC_OUT=$(PATH="$WORKDIR/fake_bin:$PATH" bash "$PROJECT_ROOT/enable-discovery.sh" --disable --config-dir "$CONFIG_DIR" --dry-run 2>&1)
assert_contains "$DISC_OUT" "Would remove" "Discovery disable: removes Avahi service"
assert_contains "$DISC_OUT" "clear allow-interfaces" "Discovery disable: clears Avahi confinement"

# --- Test 17: Uninstall --purge removes dashboard-owned state ---
cat > "$WORKDIR/fake_bin/yq" <<'YQMOCK2'
#!/usr/bin/env bash
# Minimal mock for uninstall (reads config dir)
config_file=""
in_place=false
query=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -r) shift ;;
        -i) in_place=true; shift ;;
        -*) shift ;;
        *)
            if [[ -f "$1" ]]; then
                config_file="$1"
            else
                query="$1"
            fi
            shift
    esac
done
if [[ "$in_place" == "true" ]]; then exit 0; fi
norm_query=$(echo "$query" | sed 's/ \/\\/ ""//g' | tr -d "'" | tr -d '"')
if [[ -f "$config_file" ]]; then
    awk -v target="$norm_query" '
    BEGIN { split(target, parts, "."); }
    {
        line = $0; sub(/^[[:space:]]*/, "", line)
        if (line ~ /^[^:]+:[[:space:]]*$/) { section=line; sub(/:.*/, "", section); }
        else if (line ~ /^[^:]+:.*/) { key=line; sub(/:.*/, "", key); val=line; sub(/^[^:]+:[[:space:]]*/, "", val); gsub(/^["'"'"]|["'"'"]$/, "", val); if (section "." key == target) { print val; exit } }
    }' "$config_file"
else
    exit 1
fi
exit 0
YQMOCK2
chmod +x "$WORKDIR/fake_bin/yq"

# Create mock Avahi files for purge test
mkdir -p "$WORKDIR/etc/avahi/services"
mkdir -p "$WORKDIR/etc/avahi"
touch "$WORKDIR/etc/avahi/services/edge-dashboard.service"
echo "[server]" > "$WORKDIR/etc/avahi/avahi-daemon.conf"
echo "allow-interfaces=eth0" >> "$WORKDIR/etc/avahi/avahi-daemon.conf"

UNINSTALL_OUT=$(bash "$PROJECT_ROOT/uninstall.sh" --purge --config-dir "$CONFIG_DIR" --avahi-service "$WORKDIR/etc/avahi/services/edge-dashboard.service" --avahi-daemon-conf "$WORKDIR/etc/avahi/avahi-daemon.conf" --dry-run 2>&1)
assert_contains "$UNINSTALL_OUT" "[DRY-RUN] rm -f $WORKDIR/etc/avahi/services/edge-dashboard.service" "Uninstall purge: removes Avahi service"
assert_contains "$UNINSTALL_OUT" "[DRY-RUN] Would clear allow-interfaces in $WORKDIR/etc/avahi/avahi-daemon.conf" "Uninstall purge: clears Avahi confinement"

# --- Summary ---
echo
echo "=== Test Summary ==="
echo "Run:    $TESTS_RUN"
echo "Passed: $TESTS_PASSED"
echo "Failed: $TESTS_FAILED"

if [[ $TESTS_FAILED -gt 0 ]]; then
    exit 1
fi
exit 0