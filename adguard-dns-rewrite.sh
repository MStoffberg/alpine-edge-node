#!/usr/bin/env bash
# Register AdGuard Home DNS rewrite via local API
# Read-before-write, exact conflict refusal, explicit force flag, preserve unrelated rewrites

set -Eeuo pipefail

usage() {
    cat <<'USAGE'
Usage: bash adguard-dns-rewrite.sh [options]

Options:
  --domain DOMAIN          Domain to rewrite (required)
  --answer IP              IP address to answer with (required)
  --adguard-url URL        AdGuard Home admin API URL (default: http://localhost:3000)
  --password PASSWORD      AdGuard admin password (or set ADGUARD_PASSWORD env)
  --force                  Force overwrite existing rewrite for same domain
  --dry-run                Show what would be done without making changes
  --help                   Show this help

This script:
1. Reads existing DNS rewrites from AdGuard Home API
2. Checks for exact conflict (same domain, different answer)
3. Refuses to overwrite without --force
4. Preserves all unrelated rewrites
5. Writes the updated rewrite list back via API

Requires: curl, jq
USAGE
}

DOMAIN=""
ANSWER=""
ADGUARD_URL="http://localhost:3000"
PASSWORD="${ADGUARD_PASSWORD:-}"
FORCE=0
DRY_RUN=0

while (($#)); do
    case "$1" in
        --domain) DOMAIN=${2:?missing domain}; shift 2 ;;
        --answer) ANSWER=${2:?missing answer}; shift 2 ;;
        --adguard-url) ADGUARD_URL=${2:?missing URL}; shift 2 ;;
        --password) PASSWORD=${2:?missing password}; shift 2 ;;
        --force) FORCE=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

[[ -n "$DOMAIN" ]] || { printf 'ERROR: --domain is required\n' >&2; usage >&2; exit 2; }
[[ -n "$ANSWER" ]] || { printf 'ERROR: --answer is required\n' >&2; usage >&2; exit 2; }
[[ -n "$PASSWORD" ]] || { printf 'ERROR: Password required (--password or ADGUARD_PASSWORD env)\n' >&2; exit 2; }

# Validate URL scheme
[[ "$ADGUARD_URL" == http://* || "$ADGUARD_URL" == https://* ]] || { printf 'ERROR: adguard-url must be http:// or https://\n' >&2; exit 2; }

# Validate domain format (basic)
[[ "$DOMAIN" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*[a-zA-Z0-9]$ ]] || { printf 'ERROR: Invalid domain format\n' >&2; exit 2; }

# Validate answer is an IP
if ! [[ "$ANSWER" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && ! [[ "$ANSWER" =~ ^([0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}$ ]]; then
    printf 'ERROR: Answer must be an IPv4 or IPv6 address\n' >&2
    exit 2
fi

command -v curl >/dev/null || { printf 'curl not found\n' >&2; exit 1; }
command -v jq >/dev/null || { printf 'jq not found\n' >&2; exit 1; }

# Build auth header
AUTH_HEADER="Authorization: Basic $(printf 'admin:%s' "$PASSWORD" | base64 -w0)"

# Read existing rewrites
REWRITES_URL="${ADGUARD_URL%/}/control/dns_rewrites"
RESPONSE=$(curl -fsS -H "$AUTH_HEADER" "$REWRITES_URL" 2>/dev/null) || {
    printf 'ERROR: Failed to fetch existing rewrites from %s\n' "$REWRITES_URL" >&2
    exit 1
}

# Parse existing rewrites
EXISTING_REWRITES=$(echo "$RESPONSE" | jq -r '.[] | select(.domain == "'"$DOMAIN"'") | .answer // empty' 2>/dev/null || echo "")

if [[ -n "$EXISTING_REWRITES" ]]; then
    # Domain exists - check for conflict
    if [[ "$EXISTING_REWRITES" != "$ANSWER" ]]; then
        if [[ $FORCE -eq 1 ]]; then
            printf 'WARNING: Overwriting existing rewrite for %s (%s -> %s)\n' "$DOMAIN" "$EXISTING_REWRITES" "$ANSWER"
        else
            printf 'ERROR: Rewrite for %s already exists with different answer (%s). Use --force to overwrite.\n' "$DOMAIN" "$EXISTING_REWRITES" >&2
            exit 1
        fi
    else
        printf 'Rewrite for %s already exists with same answer (%s). No change needed.\n' "$DOMAIN" "$ANSWER"
        exit 0
    fi
fi

# Build new rewrite list: preserve all existing, add/update our domain
# Get all existing rewrites as JSON array
ALL_REWRITES=$(echo "$RESPONSE" | jq '.' 2>/dev/null || echo '[]')

# Remove any existing entry for our domain, then add new one
NEW_REWRITES=$(echo "$ALL_REWRITES" | jq --arg domain "$DOMAIN" --arg answer "$ANSWER" '
    map(select(.domain != $domain)) + [{"domain": $domain, "answer": $answer}]
')

if [[ $DRY_RUN -eq 1 ]]; then
    printf 'Would update DNS rewrites:\n'
    echo "$NEW_REWRITES" | jq .
    exit 0
fi

# Write back via API
curl -fsS -X POST -H "$AUTH_HEADER" -H 'Content-Type: application/json' \
    -d "$NEW_REWRITES" "$REWRITES_URL" 2>/dev/null || {
    printf 'ERROR: Failed to write rewrites to %s\n' "$REWRITES_URL" >&2
    exit 1
}

printf 'Successfully registered DNS rewrite: %s -> %s\n' "$DOMAIN" "$ANSWER"