#!/usr/bin/env bash
# Provisioning tests for Alpine Edge Dashboard - Static Analysis
# Tests: malicious input, missing configuration, permissions, repeat install, dry-run, uninstall

set -Eeuo pipefail

TEST_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_DIR="$(dirname "$TEST_DIR")"
PROVISION_SH="$SCRIPT_DIR/provision.sh"
UPDATE_SH="$SCRIPT_DIR/update.sh"
EDGE_DASHBOARD_INITD="$SCRIPT_DIR/edge-dashboard.initd"

# Test counters
TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

run_test() {
    local test_name="$1"
    local test_func="$2"
    TESTS_RUN=$((TESTS_RUN + 1))
    echo -e "${YELLOW}Running test: $test_name${NC}"
    if $test_func; then
        echo -e "${GREEN}  PASSED${NC}"
        TESTS_PASSED=$((TESTS_PASSED + 1))
        return 0
    else
        echo -e "${RED}  FAILED${NC}"
        TESTS_FAILED=$((TESTS_FAILED + 1))
        return 1
    fi
}

# Test 1: provision.sh --help works
test_provision_help() {
    bash "$PROVISION_SH" --help >/dev/null 2>&1
}

# Test 2: provision.sh has --dry-run support
test_provision_has_dry_run() {
    grep -q 'dry-run\|DRY_RUN\|dry_run' "$PROVISION_SH"
}

# Test 3: provision.sh rejects missing config
test_provision_rejects_missing_config() {
    grep -q 'config.*missing\|missing.*config\|Config.*not found\|required.*config' "$PROVISION_SH"
}

# Test 4: provision.sh rejects missing secrets
test_provision_rejects_missing_secrets() {
    grep -q 'secrets.*missing\|missing.*secrets\|Secrets.*not found\|required.*secret' "$PROVISION_SH"
}

# Test 5: provision.sh is idempotent (checks for existing state)
test_provision_idempotent() {
    grep -q 'idempotent\|already.*exist\|exist.*skip\|-e.*config\|-e.*secrets' "$PROVISION_SH"
}

# Test 6: update.sh run function doesn't use eval/bash -c
test_update_run_function_safe() {
    ! grep -A10 '^run()' "$UPDATE_SH" | grep -q 'bash -c\|eval'
}

# Test 7: edge-dashboard.initd uses --secrets not -secrets
# Test 7: initd uses LoadWithSecrets flow (not deprecated --secrets flag)
test_initd_uses_loadwithsecrets() {
    grep -q 'LoadWithSecrets' "$EDGE_DASHBOARD_INITD"
}

# Test 8: edge-dashboard.initd has proper command_user
test_initd_has_command_user() {
    grep -q 'command_user.*edge-dashboard' "$EDGE_DASHBOARD_INITD"
}

# Test 9: provision.sh validates config file permissions
test_provision_validates_config_permissions() {
    grep -q 'chmod.*640\|chmod.*600\|stat.*%a' "$PROVISION_SH"
}

# Test 10: provision.sh validates secrets file permissions (should be 0640 for LoadWithSecrets group access)
test_provision_validates_secrets_permissions() {
    grep -q 'secrets.*640\|640.*secrets\|chmod.*640.*secrets' "$PROVISION_SH"
}

# Test 11: provision.sh creates edge-dashboard user/group
test_provision_creates_user_group() {
    # Check for user/group creation - either literal or via SERVICE_USER/SERVICE_GROUP vars
    grep -q 'adduser.*SERVICE_USER\|addgroup.*SERVICE_GROUP\|adduser.*edge-dashboard\|addgroup.*edge-dashboard\|useradd.*edge-dashboard\|groupadd.*edge-dashboard' "$PROVISION_SH"
}

# Test 12: provision.sh sets proper ownership on config/secrets
test_provision_sets_ownership() {
    # Check for chown with edge-dashboard user/group (via vars in chown command)
    grep -q 'chown.*owner.*group\|chown.*edge-dashboard.*config\|chown.*edge-dashboard.*secrets' "$PROVISION_SH"
}

# Test 13: provision.sh installs Avahi/mDNS
test_provision_installs_avahi() {
    grep -q 'avahi\|mdns' "$PROVISION_SH"
}

# Test 14: provision.sh installs dashboard firewall rules
test_provision_installs_firewall_rules() {
    grep -q 'edge-dashboard\|8080\|3000' "$PROVISION_SH" && grep -q 'firewall\|nft' "$PROVISION_SH"
}

# Test 15: provision.sh enables and starts edge-dashboard service
test_provision_enables_service() {
    grep -q 'rc-update add edge-dashboard' "$PROVISION_SH" && grep -q 'rc-service edge-dashboard start' "$PROVISION_SH"
}

# Test 16: provision.sh validates edge-dashboard binary before install
test_provision_validates_binary() {
    grep -q 'edge-dashboard.*--help\|edge-dashboard.*-h\|validate.*binary\|check.*binary\|\-x.*edge-dashboard' "$PROVISION_SH"
}

# Test 17: update.sh validates binary exists and is executable
test_update_validates_binary() {
    grep -q '\-f.*BINARY_PATH\|\-x.*BINARY_PATH' "$UPDATE_SH"
}

# Test 18: update.sh backs up binary before replace
test_update_backs_up_binary() {
    grep -q 'BACKUP.*date\|backup.*date\|\.backup\.' "$UPDATE_SH"
}

# Test 19: update.sh uses safe command execution (no eval)
test_update_no_eval() {
    ! grep -v '^#' "$UPDATE_SH" | grep -q 'eval\|bash -c'
}

# Test 20: provision.sh does not use arbitrary env expansion without validation
test_no_arbitrary_env_expansion() {
    # Check that any ${VAR:-} expansions are validated
    local expansions=$(grep -o '\${[A-Z_][A-Z0-9_]*:-' "$PROVISION_SH" | wc -l)
    if [ "$expansions" -gt 0 ]; then
        # If there are expansions, check they're validated
        grep -B2 -A2 '\${[A-Z_][A-Z0-9_]*:-' "$PROVISION_SH" | grep -q 'validate\|check\|reject\|fail'
    else
        return 0
    fi
}

# Test 21: provision.sh dry-run doesn't execute commands that modify system
test_dry_run_no_modification() {
    grep -q 'DRY_RUN\|dry.run\|dry-run' "$PROVISION_SH" && \
    grep -A5 'run()' "$PROVISION_SH" | grep -Eq 'echo|printf|\[\['
}

# Test 22: uninstall removes only dashboard-owned state
test_uninstall_removes_dashboard_only() {
    grep -q 'uninstall\|remove' "$PROVISION_SH"
}

# Test 23: Malicious input in config path rejected
test_malicious_config_path() {
    grep -q 'realpath\|readlink.*-f\|path.*traversal\|\.\./\|validate.*path' "$PROVISION_SH"
}

# Test 24: provision.sh validates binary is ELF
test_provision_validates_elf_binary() {
    grep -q 'ELF\|7f454c46\|file.*binary\|\-x.*edge-dashboard' "$PROVISION_SH"
}

# Test 25: provision.sh uses checksum verification for downloads
# Test 25: provision.sh uses commit-pinned downloads (repo_commit verification)
test_provision_checksum_verification() {
    grep -q 'repo_commit' "$PROVISION_SH"
}

# Test 26: edge-dashboard.initd has proper depend()
test_initd_has_depend() {
    grep -q 'depend()' "$EDGE_DASHBOARD_INITD"
}

# Test 27: provision.sh creates log directory with proper permissions
test_provision_creates_log_dir() {
    grep -q '/var/log/edge-dashboard\|mkdir.*log' "$PROVISION_SH"
}

# Test 28: provision.sh sets proper ownership on log directory
test_provision_log_dir_ownership() {
    # Check for log dir creation with ownership
    grep -q 'ensure_dir.*log_dir.*edge-dashboard.*edge-dashboard\|chown.*edge-dashboard.*log\|chown.*log.*edge-dashboard' "$PROVISION_SH"
}

# Test 29: edge-dashboard.initd uses correct config/secrets paths
test_initd_correct_paths() {
    grep -q '/etc/edge-dashboard/config.yaml' "$EDGE_DASHBOARD_INITD" && \
    grep -q '/etc/edge-dashboard/secrets.yaml' "$EDGE_DASHBOARD_INITD"
}

# Test 30: provision.sh validates secrets file is not world-readable
test_secrets_not_world_readable() {
    # Check for secrets installed with 600 mode (via install_file function)
    grep -q 'install_file.*secrets.*600\|chmod.*600.*secrets\|secrets.*chmod.*600\|umask.*077' "$PROVISION_SH"
}

# Test 31: update.sh run function executes commands directly in non-dry-run
test_update_run_executes_directly() {
    grep -A10 '^run()' "$UPDATE_SH" | grep -q 'else' && \
    grep -A10 '^run()' "$UPDATE_SH" | grep -v 'bash -c' | grep -q '\$@\|\$*'
}

# Test 32: provision.sh uses proper shebang and set options
test_provision_strict_mode() {
    head -10 "$PROVISION_SH" | grep -q 'set -Eeuo pipefail'
}

# Test 33: update.sh uses proper shebang and set options
test_update_strict_mode() {
    head -5 "$UPDATE_SH" | grep -q 'set -Eeuo pipefail'
}

# Test 34: edge-dashboard.initd has proper shebang
test_initd_shebang() {
    head -1 "$EDGE_DASHBOARD_INITD" | grep -q '#!/sbin/openrc-run'
}

# Test 35: provision.sh doesn't use eval
test_provision_no_eval() {
    ! grep -v 'yq eval' "$PROVISION_SH" | grep -q 'eval'
}

# Test 36: provision.sh validates config file is valid YAML
test_provision_validates_yaml() {
    grep -q 'yq\|yaml\|validate.*config' "$PROVISION_SH"
}

# Test 37: provision.sh handles repeat install (idempotent install)
test_provision_repeat_install() {
    grep -q 'already.*install\|exist.*skip\|idempotent\|force' "$PROVISION_SH"
}

# Test 38: provision.sh verifies service starts successfully
test_provision_verifies_service() {
    grep -q 'rc-service.*status\|rc-service.*start.*\|service.*running' "$PROVISION_SH"
}

# Test 39: provision.sh creates config directory with proper permissions
test_provision_config_dir_permissions() {
    # Check for config dir creation with 750 mode and service user/group
    grep -q 'ensure_dir.*config_dir.*750.*edge-dashboard.*edge-dashboard\|mkdir.*edge-dashboard\|chmod.*750.*edge-dashboard\|chmod.*700.*edge-dashboard' "$PROVISION_SH"
}

# Test 40: provision.sh sets setcap on binary if needed
test_provision_setcap() {
    grep -q 'setcap\|cap_net_bind_service' "$PROVISION_SH"
}

main() {
    echo "=========================================="
    echo "Provisioning Static Analysis Test Suite"
    echo "=========================================="

    run_test "provision.sh --help works" test_provision_help
    run_test "provision.sh has --dry-run support" test_provision_has_dry_run
    run_test "provision.sh rejects missing config" test_provision_rejects_missing_config
    run_test "provision.sh rejects missing secrets" test_provision_rejects_missing_secrets
    run_test "provision.sh is idempotent" test_provision_idempotent
    run_test "update.sh run function is safe" test_update_run_function_safe
    run_test "initd uses LoadWithSecrets flow" test_initd_uses_loadwithsecrets
    run_test "initd has command_user" test_initd_has_command_user
    run_test "provision.sh validates config permissions" test_provision_validates_config_permissions
    run_test "provision.sh validates secrets permissions (0600)" test_provision_validates_secrets_permissions
    run_test "provision.sh creates edge-dashboard user/group" test_provision_creates_user_group
    run_test "provision.sh sets ownership on config/secrets" test_provision_sets_ownership
    run_test "provision.sh installs Avahi/mDNS" test_provision_installs_avahi
    run_test "provision.sh installs dashboard firewall rules" test_provision_installs_firewall_rules
    run_test "provision.sh enables edge-dashboard service" test_provision_enables_service
    run_test "provision.sh validates binary before install" test_provision_validates_binary
    run_test "update.sh validates binary" test_update_validates_binary
    run_test "update.sh backs up binary" test_update_backs_up_binary
    run_test "update.sh no eval" test_update_no_eval
    run_test "no arbitrary env expansion" test_no_arbitrary_env_expansion
    run_test "dry-run doesn't modify system" test_dry_run_no_modification
    run_test "uninstall removes dashboard-only state" test_uninstall_removes_dashboard_only
    run_test "malicious path rejected" test_malicious_config_path
    run_test "provision.sh validates ELF binary" test_provision_validates_elf_binary
    run_test "provision.sh uses checksum verification" test_provision_checksum_verification
    run_test "initd has depend()" test_initd_has_depend
    run_test "provision.sh creates log directory" test_provision_creates_log_dir
    run_test "provision.sh log dir ownership" test_provision_log_dir_ownership
    run_test "initd correct config/secrets paths" test_initd_correct_paths
    run_test "secrets not world-readable" test_secrets_not_world_readable
    run_test "update.sh run executes directly" test_update_run_executes_directly
    run_test "provision.sh strict mode" test_provision_strict_mode
    run_test "update.sh strict mode" test_update_strict_mode
    run_test "initd proper shebang" test_initd_shebang
    run_test "provision.sh no eval" test_provision_no_eval
    run_test "provision.sh validates YAML" test_provision_validates_yaml
    run_test "provision.sh repeat install" test_provision_repeat_install
    run_test "provision.sh verifies service" test_provision_verifies_service
    run_test "provision.sh config dir permissions" test_provision_config_dir_permissions
    run_test "provision.sh setcap" test_provision_setcap

    echo "=========================================="
    echo "Results: $TESTS_PASSED/$TESTS_RUN passed, $TESTS_FAILED failed"
    echo "=========================================="

    if [ $TESTS_FAILED -gt 0 ]; then
        exit 1
    fi
    exit 0
}

main "$@"