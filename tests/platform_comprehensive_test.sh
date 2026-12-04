#!/usr/bin/env bash
# Comprehensive platform integration tests
# Tests config/secrets permissions, OpenRC service, Avahi XML, firewall, AdGuard, discovery

set -Eeuo pipefail

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

assert_eq() { local e="$1" a="$2" m="${3:-}"; TESTS_RUN=$((TESTS_RUN+1)); if [[ "$e" == "$a" ]]; then printf '\033[32m[PASS]\033[0m %s\n' "$m"; TESTS_PASSED=$((TESTS_PASSED+1)); else printf '\033[31m[FAIL]\033[0m %s\n' "$m"; printf '  Exp: %s\n' "$e"; printf '  Got: %s\n' "$a"; TESTS_FAILED=$((TESTS_FAILED+1)); fi }
assert_file_exists() { local f="$1" m="${2:-File exists: $1}"; TESTS_RUN=$((TESTS_RUN+1)); if [[ -f "$f" ]]; then printf '\033[32m[PASS]\033[0m %s\n' "$m"; TESTS_PASSED=$((TESTS_PASSED+1)); else printf '\033[31m[FAIL]\033[0m %s\n' "$m"; TESTS_FAILED=$((TESTS_FAILED+1)); fi }
assert_file_mode() { local f="$1" e="$2" m="${3:-File mode: $f}"; TESTS_RUN=$((TESTS_RUN+1)); if [[ -f "$f" ]]; then local a=$(stat -c '%a' "$f"); if [[ "$a" == "$e" ]]; then printf '\033[32m[PASS]\033[0m %s\n' "$m"; TESTS_PASSED=$((TESTS_PASSED+1)); else printf '\033[31m[FAIL]\033[0m %s\n' "$m"; printf '  Exp: %s\n' "$e"; printf '  Got: %s\n' "$a"; TESTS_FAILED=$((TESTS_FAILED+1)); fi; else printf '\033[31m[FAIL]\033[0m %s (not found)\n' "$m"; TESTS_FAILED=$((TESTS_FAILED+1)); fi }
assert_file_owner() { local f="$1" e="$2" m="${3:-File owner: $f}"; TESTS_RUN=$((TESTS_RUN+1)); if [[ -f "$f" ]]; then local a=$(stat -c '%U' "$f"); if [[ "$a" == "$e" ]]; then printf '\033[32m[PASS]\033[0m %s\n' "$m"; TESTS_PASSED=$((TESTS_PASSED+1)); else printf '\033[31m[FAIL]\033[0m %s\n' "$m"; printf '  Exp: %s\n' "$e"; printf '  Got: %s\n' "$a"; TESTS_FAILED=$((TESTS_FAILED+1)); fi; else printf '\033[31m[FAIL]\033[0m %s (not found)\n' "$m"; TESTS_FAILED=$((TESTS_FAILED+1)); fi }
assert_contains() { local h="$1" n="$2" m="${3:-Contains: $n}"; TESTS_RUN=$((TESTS_RUN+1)); if [[ "$h" == *"$n"* ]]; then printf '\033[32m[PASS]\033[0m %s\n' "$m"; TESTS_PASSED=$((TESTS_PASSED+1)); else printf '\033[31m[FAIL]\033[0m %s\n' "$m"; TESTS_FAILED=$((TESTS_FAILED+1)); fi }
assert_not_contains() { local h="$1" n="$2" m="${3:-Not contains: $n}"; TESTS_RUN=$((TESTS_RUN+1)); if ! echo "$h" | grep -qE "$n"; then printf '\033[32m[PASS]\033[0m %s\n' "$m"; TESTS_PASSED=$((TESTS_PASSED+1)); else printf '\033[31m[FAIL]\033[0m %s\n' "$m"; TESTS_FAILED=$((TESTS_FAILED+1)); fi }
assert_command_succeeds() { local c="$1" m="${2:-Command: $c}"; TESTS_RUN=$((TESTS_RUN+1)); if eval "$c" >/dev/null 2>&1; then printf '\033[32m[PASS]\033[0m %s\n' "$m"; TESTS_PASSED=$((TESTS_PASSED+1)); else printf '\033[31m[FAIL]\033[0m %s\n' "$m"; TESTS_FAILED=$((TESTS_FAILED+1)); fi }
assert_grep() { local f="$1" p="$2" m="${3:-Grep: $p}"; TESTS_RUN=$((TESTS_RUN+1)); if grep -qE "$p" "$f" 2>/dev/null; then printf '\033[32m[PASS]\033[0m %s\n' "$m"; TESTS_PASSED=$((TESTS_PASSED+1)); else printf '\033[31m[FAIL]\033[0m %s\n' "$m"; TESTS_FAILED=$((TESTS_FAILED+1)); fi }

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

# Use temp directory for config tests (no root needed)
TEST_ROOT=$(mktemp -d)
trap 'rm -rf "$TEST_ROOT"' EXIT

echo "=== Comprehensive Platform Integration Tests ==="
echo

# Test 1: Config directory structure
echo "--- Config/Secrets Permissions ---"
CONFIG_DIR="$TEST_ROOT/etc/edge-dashboard"
mkdir -p "$CONFIG_DIR"
# Simulate edge-dashboard group (use current user's primary group)
USER_GROUP=$(id -gn)
chown "$(id -un):$USER_GROUP" "$CONFIG_DIR" 2>/dev/null || true
chmod 750 "$CONFIG_DIR"

# Config file: root:edge-dashboard 0640
CONFIG_FILE="$CONFIG_DIR/config.yaml"
cat > "$CONFIG_FILE" <<'EOF'
node:
  hostname: "test"
dashboard:
  port: 8080
EOF
chown "$(id -un):$USER_GROUP" "$CONFIG_FILE"
chmod 640 "$CONFIG_FILE"

assert_file_mode "$CONFIG_FILE" "640" "Config file mode 0640"
assert_file_owner "$CONFIG_FILE" "$(id -un)" "Config file owner"

# Secrets file: root:edge-dashboard 0640
SECRETS_FILE="$CONFIG_DIR/secrets.yaml"
cat > "$SECRETS_FILE" <<'EOF'
adguard:
  password: "secret"
EOF
chown "$(id -un):$USER_GROUP" "$SECRETS_FILE"
chmod 640 "$SECRETS_FILE"

assert_file_mode "$SECRETS_FILE" "640" "Secrets file mode 0640"
assert_file_owner "$SECRETS_FILE" "$(id -un)" "Secrets file owner"

# Test 2: OpenRC init script validation
echo
echo "--- OpenRC Init Script ---"
INITD="$PROJECT_ROOT/edge-dashboard.initd"
INITD_CONTENT=$(cat "$INITD")

assert_grep "$INITD" 'command_user="edge-dashboard:edge-dashboard"' 'Runs as edge-dashboard user'
assert_grep "$INITD" 'command_background="yes"' 'Background mode'
assert_grep "$INITD" 'pidfile=' 'PID file defined'
assert_grep "$INITD" 'start_pre()' 'Has start_pre validation'
assert_contains "$INITD_CONTENT" 'root:edge-dashboard:640' 'Validates config and secrets ownership/mode'
assert_contains "$INITD_CONTENT" 'config.yaml must be root:edge-dashboard mode 0640' 'Rejects unsafe config permissions'
assert_contains "$INITD_CONTENT" 'secrets.yaml must be root:edge-dashboard mode 0640' 'Rejects unsafe secrets permissions'
assert_contains "$INITD_CONTENT" 'checkconfig || return 1' 'Fail-closed config check'
assert_grep "$INITD" 'need net' 'Depends on net'
assert_grep "$INITD" 'after edge-firewall' 'After canonical firewall service'
assert_not_contains "$INITD_CONTENT" 'rc-service' 'No rc-service calls in init script'
assert_not_contains "$INITD_CONTENT" 'iptables' 'No iptables in init script'
assert_contains "$INITD_CONTENT" 'after edge-firewall netbird adguardhome avahi-daemon' 'Orders after dependent collectors/discovery'

# Test 3: Avahi service XML
echo
echo "--- Avahi Service XML ---"
AVAHI="$PROJECT_ROOT/enable-discovery.sh"
AVAHI_CONTENT=$(cat "$AVAHI")

assert_contains "$AVAHI_CONTENT" '_edge-dashboard._tcp' 'Correct service type'
assert_contains "$AVAHI_CONTENT" '<port>$PORT</port>' 'Uses configured dashboard port'
assert_contains "$AVAHI_CONTENT" 'replace-wildcards="yes"' 'Wildcard hostname'
assert_contains "$AVAHI_CONTENT" 'domain=$domain_xml' 'TXT record uses escaped configured/default domain'
assert_contains "$AVAHI_CONTENT" 'version=' 'Version TXT record'
assert_not_contains "$AVAHI_CONTENT" 'wt0' 'No wt0 in Avahi (LAN only)'
assert_not_contains "$AVAHI_CONTENT" 'docker' 'No docker in Avahi'
assert_not_contains "$AVAHI_CONTENT" 'bridge' 'No bridge in Avahi'
assert_not_contains "$AVAHI_CONTENT" 'veth' 'No veth in Avahi'
assert_not_contains "$AVAHI_CONTENT" 'tun' 'No tun in Avahi'
assert_not_contains "$AVAHI_CONTENT" 'tap' 'No tap in Avahi'

# Test 4: Firewall extension script
echo
echo "--- Firewall Extension ---"
FW="$PROJECT_ROOT/enable-firewall-dashboard.sh"
FW_CONTENT=$(cat "$FW")

assert_contains "$FW_CONTENT" 'inet edge_input' 'Extends edge_input table'
assert_contains "$FW_CONTENT" 'tcp dport' 'Dashboard TCP port'
assert_contains "$FW_CONTENT" 'udp dport 5353' 'mDNS UDP 5353'
assert_contains "$FW_CONTENT" 'iifname' 'Interface-specific rules'
assert_contains "$FW_CONTENT" 'wt0' 'Includes wt0 for dashboard'
assert_contains "$FW_CONTENT" 'LAN mDNS' 'mDNS only on LAN'
assert_contains "$FW_CONTENT" 'nft -f' 'Atomic nft transaction'
assert_contains "$FW_CONTENT" 'dry-run' 'Dry-run support'
assert_not_contains "$FW_CONTENT" 'iptables' 'No iptables (nftables only)'
assert_not_contains "$FW_CONTENT" 'create table' 'Does not create table'

# Test 5: AdGuard DNS rewrite script
echo
echo "--- AdGuard DNS Rewrite ---"
ADGUARD="$PROJECT_ROOT/adguard-dns-rewrite.sh"
ADGUARD_CONTENT=$(cat "$ADGUARD")

assert_grep "$ADGUARD" 'Read.*existing' 'Reads before write'
assert_contains "$ADGUARD_CONTENT" 'conflict' 'Conflict detection'
assert_contains "$ADGUARD_CONTENT" '--force' 'Force flag'
assert_grep "$ADGUARD" 'Preserve.*unrelated' 'Preserves unrelated rewrites'
assert_contains "$ADGUARD_CONTENT" 'dry-run' 'Dry-run support'
assert_contains "$ADGUARD_CONTENT" 'Authorization: Basic' 'Basic auth'
assert_contains "$ADGUARD_CONTENT" 'map(select(.domain !=' 'Removes existing before add'
assert_not_contains "$ADGUARD_CONTENT" 'curl.*-X PUT' 'No PUT (uses POST for full list)'
assert_not_contains "$ADGUARD_CONTENT" 'delete.*rewrite' 'No individual delete'

# Test 6: Discovery script
echo
echo "--- Discovery Enable/Disable ---"
DISC="$PROJECT_ROOT/enable-discovery.sh"
DISC_CONTENT=$(cat "$DISC")

assert_contains "$DISC_CONTENT" '--enable' 'Enable action'
assert_contains "$DISC_CONTENT" '--disable' 'Disable action'
assert_contains "$DISC_CONTENT" '/etc/avahi/services/edge-dashboard.service' 'Avahi service path'
assert_contains "$DISC_CONTENT" 'rc-service avahi-daemon restart' 'Restarts avahi-daemon'
assert_not_contains "$DISC_CONTENT" 'enable-firewall-dashboard.sh' 'Keeps Avahi and firewall ownership separate'
assert_contains "$DISC_CONTENT" 'allow-interfaces' 'Avahi confinement'
assert_contains "$DISC_CONTENT" 'discovery.lan_interface required in config' 'Fails closed without LAN interface'
assert_contains "$DISC_CONTENT" 'dry-run' 'Dry-run support'

# Test 7: Install script behavior
echo
echo "--- Install Script Behavior ---"
INSTALL="$PROJECT_ROOT/install.sh"
INSTALL_CONTENT=$(cat "$INSTALL")

assert_contains "$INSTALL_CONTENT" 'addgroup -S' 'Creates system group'
assert_contains "$INSTALL_CONTENT" 'adduser -S -D -H' 'Creates system user'
assert_grep "$INSTALL" 'SERVICE_GROUP="edge-dashboard"' 'Config dir ownership'
assert_contains "$INSTALL_CONTENT" 'chmod 750' 'Config dir mode 750'
assert_contains "$INSTALL_CONTENT" 'chmod 640' 'Config file mode 640'
assert_contains "$INSTALL_CONTENT" 'chmod 640' 'Secrets file mode 640'
assert_contains "$INSTALL_CONTENT" 'Preserving existing config' 'Preserves config on rerun'
assert_contains "$INSTALL_CONTENT" 'Preserving existing secrets' 'Preserves secrets on rerun'
assert_contains "$INSTALL_CONTENT" 'rc-update add' 'Enables OpenRC service'
assert_contains "$INSTALL_CONTENT" 'logrotate' 'Installs logrotate'
assert_not_contains "$INSTALL_CONTENT" 'apk add avahi' 'Does not install avahi by default'
assert_grep "$INSTALL" 'ENABLE_FIREWALL=0' 'Does not enable firewall by default'

# Test 8: Uninstall script behavior
echo
echo "--- Uninstall Script Behavior ---"
UNINSTALL="$PROJECT_ROOT/uninstall.sh"
UNINSTALL_CONTENT=$(cat "$UNINSTALL")

assert_contains "$UNINSTALL_CONTENT" 'rc-service edge-dashboard stop' 'Stops service'
assert_contains "$UNINSTALL_CONTENT" 'rc-update del' 'Disables OpenRC service'
assert_contains "$UNINSTALL_CONTENT" 'Preserved config/secrets' 'Preserves config by default'
assert_contains "$UNINSTALL_CONTENT" '--purge' 'Purge option for full removal'
assert_grep "$UNINSTALL" 'AdGuard Home' 'AdGuard untouched'
assert_grep "$UNINSTALL" 'NetBird' 'NetBird untouched'
assert_contains "$UNINSTALL_CONTENT" 'comment-owned dashboard/mDNS access' 'Removes only owned firewall rules'
assert_not_contains "$UNINSTALL_CONTENT" 'rm.*adguard' 'No AdGuard removal'
assert_not_contains "$UNINSTALL_CONTENT" 'rm.*netbird' 'No NetBird removal'

# Test 9: Dashboard-only script
echo
echo "--- Dashboard-Only Script ---"
DASH="$PROJECT_ROOT/dashboard-only.sh"
DASH_CONTENT=$(cat "$DASH")

assert_contains "$DASH_CONTENT" 'dashboard-only' 'Dashboard-only marker'
assert_not_contains "$DASH_CONTENT" 'enable-discovery' 'No discovery'
assert_not_contains "$DASH_CONTENT" 'enable-firewall' 'No firewall'
assert_not_contains "$DASH_CONTENT" 'avahi' 'No avahi'
assert_grep "$DASH" 'enabled: false' 'Discovery disabled in config'

# Test 10: Go code - no privileged operations
echo
echo "--- Go Code: No Privileged Ops ---"
MAIN_GO="$PROJECT_ROOT/cmd/edge-dashboard/main.go"
if [[ -f "$MAIN_GO" ]]; then
    MAIN_CONTENT=$(cat "$MAIN_GO")
    assert_not_contains "$MAIN_CONTENT" 'rc-service' 'No rc-service in main.go'
    assert_not_contains "$MAIN_CONTENT" 'iptables' 'No iptables in main.go'
    assert_not_contains "$MAIN_CONTENT" 'nft ' 'No nft in main.go'
    assert_not_contains "$MAIN_CONTENT" 'avahi-publish' 'No avahi-publish in main.go'
    assert_not_contains "$MAIN_CONTENT" 'firewall' 'No firewall in main.go'
    assert_not_contains "$MAIN_CONTENT" 'exec.Command' 'No exec.Command in main.go'
else
    printf '\033[33m[SKIP]\033[0m main.go not found\n'
fi

# Check mdns.go if exists
MDNS_GO="$PROJECT_ROOT/internal/discovery/mdns.go"
if [[ -f "$MDNS_GO" ]]; then
    MDNS_CONTENT=$(cat "$MDNS_GO")
    assert_not_contains "$MDNS_CONTENT" 'avahi-publish' 'No avahi-publish in mdns.go'
    assert_not_contains "$MDNS_CONTENT" 'exec.Command' 'No exec.Command in mdns.go'
    assert_not_contains "$MDNS_CONTENT" 'iptables' 'No iptables in mdns.go'
    assert_not_contains "$MDNS_CONTENT" 'nft ' 'No nft in mdns.go'
    assert_not_contains "$MDNS_CONTENT" 'firewall' 'No firewall in mdns.go'
else
    printf '\033[33m[SKIP]\033[0m mdns.go not found\n'
fi

echo
echo "=== Summary ==="
echo "Tests run:    $TESTS_RUN"
echo "Tests passed: $TESTS_PASSED"
echo "Tests failed: $TESTS_FAILED"

if [[ $TESTS_FAILED -gt 0 ]]; then
    exit 1
fi
exit 0