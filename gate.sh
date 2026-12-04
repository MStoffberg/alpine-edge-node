#!/usr/bin/env bash
# Local CI Gate - runs all CI checks locally
# Usage: ./gate.sh [--help]
# Exit codes: 0 = all passed, 1 = failure, 2 = usage error

set -euo pipefail

GATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$GATE_DIR"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

passed=0
failed=0
skipped=0

log_info() { printf "${BLUE}[INFO]${NC} %s\n" "$*"; }
log_pass() { printf "${GREEN}[PASS]${NC} %s\n" "$*"; passed=$((passed+1)); }
log_fail() { printf "${RED}[FAIL]${NC} %s\n" "$*"; failed=$((failed+1)); }
log_skip() { printf "${YELLOW}[SKIP]${NC} %s\n" "$*"; skipped=$((skipped+1)); }

usage() {
    cat <<EOF
Local CI Gate - runs all CI checks locally

Usage: $0 [OPTIONS]

Options:
    --help, -h       Show this help message
    --skip-alpine    Skip Alpine integration test (requires Docker)
    --skip-build     Skip binary build check
    --skip-diff      Skip generated-file/worktree diff check

Environment:
    GATE_SKIP_ALPINE=1  Same as --skip-alpine
    GATE_SKIP_BUILD=1   Same as --skip-build
    GATE_SKIP_DIFF=1    Same as --skip-diff

Exit codes:
    0   All checks passed
    1   One or more checks failed
    2   Usage error
EOF
}

# Parse arguments
SKIP_ALPINE="${GATE_SKIP_ALPINE:-0}"
SKIP_BUILD="${GATE_SKIP_BUILD:-0}"
SKIP_DIFF="${GATE_SKIP_DIFF:-0}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h)
            usage
            exit 0
            ;;
        --skip-alpine)
            SKIP_ALPINE=1
            ;;
        --skip-build)
            SKIP_BUILD=1
            ;;
        --skip-diff)
            SKIP_DIFF=1
            ;;
        *)
            printf "Unknown option: %s\n" "$1" >&2
            usage
            exit 2
            ;;
    esac
    shift
done

# Check for Go
if ! command -v go &>/dev/null; then
    log_fail "Go not found in PATH"
    exit 1
fi

GO_VERSION=$(go version | awk '{print $3}')
log_info "Using Go $GO_VERSION"

# 1. Go fmt check
log_info "Running go fmt check..."
if output=$(go fmt ./... 2>&1); then
    if [[ -n "$output" ]]; then
        log_fail "go fmt found issues:"
        echo "$output"
    else
        log_pass "go fmt clean"
    fi
else
    log_fail "go fmt failed: $output"
fi

# 2. Go vet check
log_info "Running go vet..."
if go vet ./... 2>&1; then
    log_pass "go vet clean"
else
    log_fail "go vet failed"
fi

# 3. Go tests with race detector
log_info "Running Go tests with race detector..."
if go test -race ./... 2>&1; then
    log_pass "All Go tests passed (race detector)"
else
    log_fail "Go tests with race detector failed"
fi

# 4. Static binary build check
if [[ $SKIP_BUILD -eq 0 ]]; then
    log_info "Building static binary..."
    if CGO_ENABLED=0 go build -ldflags="-s -w" -o edge-dashboard ./cmd/edge-dashboard 2>&1; then
        SIZE=$(stat -c%s edge-dashboard 2>/dev/null || stat -f%z edge-dashboard 2>/dev/null)
        SIZE_MB=$((SIZE / 1024 / 1024))
        log_pass "Binary built (${SIZE_MB} MB)"
        if [[ $SIZE_MB -ge 15 ]]; then
            log_fail "Binary size ${SIZE_MB} MB exceeds 15 MB limit"
        else
            log_pass "Binary size within limit (< 15 MB)"
        fi
        rm -f edge-dashboard
    else
        log_fail "Static binary build failed"
    fi
else
    log_skip "Binary build skipped (--skip-build)"
fi

# 5. Shell syntax check
log_info "Checking shell syntax..."
syntax_failed=0
for f in *.sh; do
    [[ -f "$f" ]] || continue
    if ! bash -n "$f" 2>&1; then
        log_fail "Syntax error in $f"
        syntax_failed=1
    fi
done
for f in lib/*.sh; do
    [[ -f "$f" ]] || continue
    if ! bash -n "$f" 2>&1; then
        log_fail "Syntax error in $f"
        syntax_failed=1
    fi
done
if [[ $syntax_failed -eq 0 ]]; then
    log_pass "All shell scripts syntax OK"
fi

# 6. ShellCheck
log_info "Running ShellCheck..."
if command -v shellcheck &>/dev/null; then
    if shellcheck -- *.sh lib/*.sh 2>&1; then
        log_pass "ShellCheck clean"
    else
        log_fail "ShellCheck found issues"
    fi
else
    log_skip "ShellCheck not installed (install with: apt-get install shellcheck)"
fi

# 7. Contract tests
log_info "Running contract tests..."
if bash tests/contract.sh 2>&1; then
    log_pass "Contract tests passed"
else
    log_fail "Contract tests failed"
fi

# 8. Platform tests
log_info "Running platform tests..."
if bash tests/platform_test.sh 2>&1; then
    log_pass "Platform tests passed"
else
    log_fail "Platform tests failed"
fi

# 9. Comprehensive platform tests
log_info "Running comprehensive platform tests..."
if bash tests/platform_comprehensive_test.sh 2>&1; then
    log_pass "Comprehensive platform tests passed"
else
    log_fail "Comprehensive platform tests failed"
fi

# 10. Alpine integration test
if [[ $SKIP_ALPINE -eq 0 ]]; then
    log_info "Running Alpine integration test (requires Docker)..."
    if command -v docker &>/dev/null && docker info &>/dev/null; then
        # Run platform_comprehensive_test.sh in alpine:edge container
        if docker run --rm --privileged --cap-add=NET_ADMIN --cap-add=CAP_DAC_OVERRIDE \
            -v "$GATE_DIR:/workspace" -w /workspace alpine:edge \
            sh -c "apk add --no-cache bash curl go && bash tests/platform_comprehensive_test.sh" 2>&1; then
            log_pass "Alpine integration test passed"
        else
            log_fail "Alpine integration test failed"
        fi
    else
        log_skip "Docker not available - skipping Alpine integration test"
    fi
else
    log_skip "Alpine integration test skipped (--skip-alpine)"
fi

# 11. Generated-file/worktree diff check (whitespace only, matching CI)
if [[ $SKIP_DIFF -eq 0 ]]; then
    log_info "Checking for whitespace issues (git diff --check)..."
    if git diff --check 2>&1; then
        log_pass "No whitespace issues"
    else
        log_fail "Git diff check failed (whitespace issues)"
    fi
else
    log_skip "Generated-file/worktree diff check skipped (--skip-diff)"
fi

# Summary
echo
log_info "=== Gate Summary ==="
log_pass "Passed: $passed"
if [[ $failed -gt 0 ]]; then
    log_fail "Failed: $failed"
fi
if [[ $skipped -gt 0 ]]; then
    log_skip "Skipped: $skipped"
fi

if [[ $failed -gt 0 ]]; then
    exit 1
fi
exit 0