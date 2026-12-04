#!/usr/bin/env bash
# Platform integration tests for Alpine/OpenRC edge-dashboard
# Tests installer/update/uninstall/dashboard-only entry points, OpenRC service,
# dynamic Avahi management, firewall extension, and AdGuard DNS rewrite helpers.

set -Eeuo pipefail

# Test framework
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

assert_file_mode() {
    local file="$1"
    local expected_mode="$2"
    local msg="${3:-File mode: $file}"
    TESTS_RUN=$((TESTS_RUN + 1))
    if [[ -f "$file" ]]; then
        local actual_mode=$(stat -c '%a' "$file")
        if [[ "$actual_mode" == "$expected_mode" ]]; then
            printf '\033[32m[PASS]\033[0m %s\n' "$msg"
            TESTS_PASSED=$((TESTS_PASSED + 1))
        else
            printf '\033[31m[FAIL]\033[0m %s\n' "$msg"
            printf '       Expected mode: %s\n' "$expected_mode"
            printf '       Actual mode:   %s\n' "$actual_mode"
            TESTS_FAILED=$((TESTS_FAILED + 1))
        fi
    else
        printf '\033[31m[FAIL]\033[0m %s (file not found)\n' "$msg"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

assert_file_owner() {
    local file="$1"
    local expected_owner="$2"
    local msg="${3:-File owner: $file}"
    TESTS_RUN=$((TESTS_RUN + 1))
    if [[ -f "$file" ]]; then
        local actual_owner=$(stat -c '%U' "$file")
        if [[ "$actual_owner" == "$expected_owner" ]]; then
            printf '\033[32m[PASS]\033[0m %s\n' "$msg"
            TESTS_PASSED=$((TESTS_PASSED + 1))
        else
            printf '\033[31m[FAIL]\033[0m %s\n' "$msg"
            printf '       Expected owner: %s\n' "$expected_owner"
            printf '       Actual owner:   %s\n' "$actual_owner"
            TESTS_FAILED=$((TESTS_FAILED + 1))
        fi
    else
        printf '\033[31m[FAIL]\033[0m %s (file not found)\n' "$msg"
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

assert_command_succeeds() {
    local cmd="$1"
    local msg="${2:-Command succeeds: $cmd}"
    TESTS_RUN=$((TESTS_RUN + 1))
    if eval "$cmd" >/dev/null 2>&1; then
        printf '\033[32m[PASS]\033[0m %s\n' "$msg"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        printf '\033[31m[FAIL]\033[0m %s\n' "$msg"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

assert_command_fails() {
    local cmd="$1"
    local msg="${2:-Command fails: $cmd}"
    TESTS_RUN=$((TESTS_RUN + 1))
    if ! eval "$cmd" >/dev/null 2>&1; then
        printf '\033[32m[PASS]\033[0m %s\n' "$msg"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        printf '\033[31m[FAIL]\033[0m %s\n' "$msg"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

# Test setup
WORKDIR=$(mktemp -d)
trap 'rm -rf "$WORKDIR"' EXIT

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

echo "=== Platform Integration Tests ==="
echo "Workdir: $WORKDIR"
echo "Project: $PROJECT_ROOT"
echo

# Test 1: Install script exists and is executable
echo "--- Install Script Tests ---"
assert_file_exists "$PROJECT_ROOT/install.sh" "install.sh exists"
assert_command_succeeds "bash -n $PROJECT_ROOT/install.sh" "install.sh syntax valid"

# Test 2: Update script exists
assert_file_exists "$PROJECT_ROOT/update.sh" "update.sh exists"
assert_command_succeeds "bash -n $PROJECT_ROOT/update.sh" "update.sh syntax valid"

# Test 3: Uninstall script exists
assert_file_exists "$PROJECT_ROOT/uninstall.sh" "uninstall.sh exists"
assert_command_succeeds "bash -n $PROJECT_ROOT/uninstall.sh" "uninstall.sh syntax valid"

# Test 4: Dashboard-only script exists
assert_file_exists "$PROJECT_ROOT/dashboard-only.sh" "dashboard-only.sh exists"
assert_command_succeeds "bash -n $PROJECT_ROOT/dashboard-only.sh" "dashboard-only.sh syntax valid"

# Test 5: OpenRC init script exists
assert_file_exists "$PROJECT_ROOT/edge-dashboard.initd" "edge-dashboard.initd exists"

# Test 6: Commit-pinned one-line installer exists and parses as POSIX shell
assert_file_exists "$PROJECT_ROOT/install-node.sh" "install-node.sh exists"
assert_command_succeeds "sh -n $PROJECT_ROOT/install-node.sh" "install-node.sh syntax valid"

# Test 7: Firewall extension script exists
assert_file_exists "$PROJECT_ROOT/enable-firewall-dashboard.sh" "enable-firewall-dashboard.sh exists"
assert_command_succeeds "bash -n $PROJECT_ROOT/enable-firewall-dashboard.sh" "enable-firewall-dashboard.sh syntax valid"

# Test 8: AdGuard DNS rewrite script exists
assert_file_exists "$PROJECT_ROOT/adguard-dns-rewrite.sh" "adguard-dns-rewrite.sh exists"
assert_command_succeeds "bash -n $PROJECT_ROOT/adguard-dns-rewrite.sh" "adguard-dns-rewrite.sh syntax valid"

# Test 9: Enable discovery script exists
assert_file_exists "$PROJECT_ROOT/enable-discovery.sh" "enable-discovery.sh exists"
assert_command_succeeds "bash -n $PROJECT_ROOT/enable-discovery.sh" "enable-discovery.sh syntax valid"

echo
echo "=== Summary ==="
echo "Tests run:    $TESTS_RUN"
echo "Tests passed: $TESTS_PASSED"
echo "Tests failed: $TESTS_FAILED"

if [[ $TESTS_FAILED -gt 0 ]]; then
    exit 1
fi
exit 0