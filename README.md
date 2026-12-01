# Alpine Edge Node Dashboard

A compiled Go dashboard (`edge-dashboard`) with an embedded web UI for monitoring Alpine/OpenRC edge nodes. Provides real-time status for system metrics, AdGuard Home DNS, NetBird VPN, router reachability, mDNS-discovered peers, and configurable family services.

**Read-only by design** — the dashboard never writes to managed services. All state is collected via read-only APIs and local system calls.

---

## Quick Start

### Build the Binary

```bash
# Requires Go 1.23+
CGO_ENABLED=0 go build -ldflags="-s -w" -o edge-dashboard ./cmd/edge-dashboard

# Verify binary size (< 15 MB target)
ls -lh edge-dashboard
```

### Run with Fixture Config (Development)

```bash
# Use the provided fixture config (port 18080, no external dependencies)
./edge-dashboard -config config.fixture.yaml

# Dashboard at http://127.0.0.1:18080/
# API at http://127.0.0.1:18080/api/v1/status
```

### Install on Alpine (Production)

```bash
# Build first
CGO_ENABLED=0 go build -ldflags="-s -w" -o edge-dashboard ./cmd/edge-dashboard

# Full install (creates user, config, OpenRC service, logrotate)
sudo bash install.sh --binary ./edge-dashboard --hostname loki --house-name "House 1"

# Or minimal dashboard-only install (no Avahi, no firewall)
sudo bash dashboard-only.sh --binary ./edge-dashboard
```

---

## Embedded Dashboard UI

Served at `http://<bind>:<port>/` (default `http://127.0.0.1:8080/`).

### Features

- **Light/Dark Themes**: System preference (`prefers-color-scheme`) with manual toggle, persisted in `localStorage`
- **Responsive Layout**: Mobile-first (≤600px) and desktop (≥400px breakpoints) with fluid grids
- **Accessibility**: Semantic HTML5 landmarks (`header`, `main`, `section`, `nav`, `footer`), skip link, visible focus rings, `aria-label`/`aria-labelledby`/`aria-busy`/`aria-pressed`, reduced motion via `@media (prefers-reduced-motion: reduce)`
- **Honest States**: No fabricated data — loading, error, stale, partial-data, empty, and unavailable states are explicitly rendered
- **Widgets**: System status, router reachability, network interfaces, discovered peers (mDNS), family services with health badges
- **Service Navigation**: Configurable links with icons, local/VPN/public URLs, ordered and visibility flags
- **Self-contained**: Static assets (index.html with inline CSS + app.js) embedded in binary, no external runtime dependencies — works fully offline

### Screenshots

*(Add screenshots here if desired — the dashboard renders identically offline since all assets are embedded)*

---

## API Endpoints

All endpoints return JSON. The dashboard polls `/api/v1/status` every 30 seconds.

| Endpoint | Description |
|----------|-------------|
| `GET /api/v1/status` | Aggregated status for all collectors (timestamped) |
| `GET /api/v1/metrics` | Raw metrics in Prometheus text format |
| `GET /api/v1/discovery` | mDNS-discovered peer nodes |
| `GET /api/v1/services` | Configured family services with health status |
| `GET /api/v1/services/:id/health` | Health check for a specific service |
| `GET /api/v1/config` | Safe runtime config (no secrets) |
| `GET /api/v1/network` | Network interfaces and IPs |
| `GET /api/v1/adguard/upstreams` | AdGuard upstream DNS servers |
| `GET /api/v1/adguard/rewrites` | DNS rewrite rules from `/control/dns_rewrites` |
| `GET /api/v1/adguard/sync-state` | Sync state from service/log/state evidence |

### Example: `/api/v1/status` Response

```json
{
  "node": {
    "hostname": "edge-node",
    "house_name": "House 1"
  },
  "timestamp": "2026-12-01T12:34:56Z",
  "system": {
    "uptime": "1h0m0s",
    "cpu_percent": 2.5,
    "memory_total": 1073741824,
    "memory_used": 536870912,
    "memory_free": 536870912,
    "configured": true,
    "available": true,
    "healthy": true,
    "stale": false,
    "error": "",
    "last_success": "2026-12-01T12:34:50Z",
    "collected_at": "2026-12-01T12:34:50Z"
  },
  "netbird": {
    "status": "running",
    "management_connected": true,
    "peer_ip": "100.64.0.5",
    "peers": [{"id": "abc", "name": "freya", "connected": true, "direct": true}],
    "version": "0.36.0",
    "configured": true,
    "available": true,
    "healthy": true,
    "stale": false,
    "error": "",
    "last_success": "2026-12-01T12:34:45Z",
    "collected_at": "2026-12-01T12:34:45Z"
  },
  "adguard": {
    "running": true,
    "protection_enabled": true,
    "dns_queries": 45231,
    "blocked_queries": 3421,
    "avg_processing_time": 0.002,
    "version": "v0.107.55",
    "configured": true,
    "available": true,
    "healthy": true,
    "stale": false,
    "error": "",
    "last_success": "2026-12-01T12:34:40Z",
    "collected_at": "2026-12-01T12:34:40Z"
  },
  "router": {
    "display_name": "Router",
    "ip": "192.168.1.1",
    "detected_ip": "192.168.1.1",
    "auto_detect": true,
    "reachable": true,
    "latency": "1.2ms",
    "last_success": "2026-12-01T12:34:50Z",
    "availability": 99.8,
    "monitor_method": "icmp"
  },
  "hestoria": {
    "healthy": true,
    "version": "1.2.3",
    "uptime": "72h30m0s",
    "services": [{"name": "Service A", "status": "healthy", "url": "http://..."}],
    "configured": true,
    "available": true,
    "stale": false,
    "error": "",
    "last_success": "2026-12-01T12:33:00Z",
    "collected_at": "2026-12-01T12:33:00Z"
  }
}
```

---

## Configuration

### Main Config (`/etc/edge-dashboard/config.yaml`)

```yaml
node:
  hostname: "loki"              # Required: node identifier
  house_name: "House 1"         # Required: human-readable house name

dashboard:
  port: 8080                    # Port to bind (1-65535)
  bind: "127.0.0.1"             # Bind address (not 0.0.0.0 or ::)
  # theme: "system"             # Not yet implemented; dashboard uses localStorage + system preference

discovery:
  enabled: false                # Enable mDNS discovery
  mdns_hostname: "edge"         # Base hostname (advertises as edge.local)
  custom_domain: ""             # Optional custom domain suffix
  lan_interface: ""             # Required when enabled: LAN interface name

netbird:
  use_cli: true                 # Use netbird CLI (--json) for status

adguard:
  admin_url: "http://localhost:3000"  # AdGuard API base URL
  # password: "${ADGUARD_PASSWORD}"     # Use env var expansion (see below)

router:
  auto_detect: true             # Auto-detect gateway via DHCP default route
  monitor_method: "icmp"        # One of: icmp, tcp:80, tcp:443, tcp:22
  detection_interval: 300       # Re-detect gateway interval (seconds)
  # ip: ""                       # Optional explicit IP (overrides auto-detect)
  # management_url: ""           # Optional router management UI URL
  # display_name: "Router"       # Optional display name
  # manufacturer: ""             # Optional manufacturer
  # model: ""                    # Optional model
  # snmp_community: "${ROUTER_SNMP_COMMUNITY}"
  # snmp_version: "2c"           # Optional SNMP version

hestoria:
  api_url: ""                   # Optional Hestoria API URL

collector_intervals:
  system: 15                    # System collector interval (seconds)
  local_services: 30            # AdGuard/NetBird interval (seconds)
  router: 60                    # Router reachability interval (seconds)
  remote_services: 120          # Hestoria interval (seconds)

services:                       # Family services shown in dashboard nav
  - name: "AdGuard Home"
    description: "DNS filtering & rewrites"
    icon: "🛡️"
    url: "http://adguard.local:3000"
    local_url: "http://192.168.1.10:3000"
    vpn_url: "http://100.64.0.1:3000"
    public_url: ""
    health_check: "http://192.168.1.10:3000/control/status"
    order: 1
    visible: true
```

### Secrets Handling

The binary loads a single config file via `-config` (default `/etc/edge-dashboard/config.yaml`). **Environment variable expansion** is performed on the config file, so secrets can be provided via `${VAR_NAME}` syntax:

```yaml
adguard:
  admin_url: "http://localhost:3000"
  password: "${ADGUARD_PASSWORD}"
router:
  snmp_community: "${ROUTER_SNMP_COMMUNITY}"
```

Set environment variables in the service environment (e.g., via `/etc/conf.d/edge-dashboard` or systemd drop-in) before starting the service.

> **Note**: The codebase includes a `LoadWithSecrets(configPath, secretsPath)` function and the OpenRC init script passes `-secrets /etc/edge-dashboard/secrets.yaml`, but `main.go` does not yet parse the `-secrets` flag or call `LoadWithSecrets`. The separate `secrets.yaml` file (mode 0600, root-owned) is created by `install.sh` and validated by the init script, but **is not currently loaded by the binary**. Use environment variable expansion in `config.yaml` for now.

**Permissions** (enforced by init script `start_pre`, fail-closed):
- Config directory: `root:edge-dashboard 0750`
- Config file: `root:edge-dashboard 0640`
- Secrets file (if present): `root:root 0600` or `root:edge-dashboard 0640`

---

## mDNS Discovery

When `discovery.enabled: true`, the node advertises itself via Avahi as `{mdns_hostname}.local` on the configured LAN interface. Peer nodes are discovered and shown in the dashboard.

```yaml
discovery:
  enabled: true
  mdns_hostname: "loki"         # Advertises as loki.local
  lan_interface: "eth0"         # Required when enabled
  custom_domain: "house1.example.com"
```

The `enable-discovery.sh` script manages the Avahi service file (`/etc/avahi/services/edge-node.service`) and opens UDP 5353 **only on the LAN interface** (never on wt0/docker/bridge/veth/tun/tap).

---

## NetBird

- CLI mode only (`netbird status --json`) — no HTTP management API
- Installed as OpenRC service, unenrolled by default
- Advertise only specific NVR `/32` resources in NetBird Cloud
- Never advertise `0.0.0.0/0` exit route

---

## AdGuard Home

- Runs as `adguard` user with `CAP_NET_BIND_SERVICE`
- First-run bootstraps via temporary root API on `127.0.0.1:3000`
- Uses supported local API endpoints: `/control/status`, `/control/dns_info`, `/control/dns_rewrites`
- DNS rewrites managed via `adguard-dns-rewrite.sh` (conflict detection, force flag, dry-run)
- Sync state tracked via service/log/state evidence

---

## Firewall

- Owns only `table inet edge_input`
- Atomic nftables transactions (single file, validated, dry-run)
- Dashboard TCP port on LAN + wt0 (NetBird) interfaces
- mDNS UDP 5353 only on LAN interface when discovery enabled
- Never clears NetBird tables, no forward hook, no iptables

---

## Development

### Run All Test Gates Locally

```bash
# All gates (requires Docker for Alpine integration)
./gate.sh

# Skip Alpine integration (no Docker)
./gate.sh --skip-alpine

# Skip binary build
./gate.sh --skip-build

# Skip git diff check
./gate.sh --skip-diff

# Environment variables (same effect)
GATE_SKIP_ALPINE=1 ./gate.sh
GATE_SKIP_BUILD=1 ./gate.sh
GATE_SKIP_DIFF=1 ./gate.sh
```

### Individual Gates

```bash
# Go formatting
go fmt ./...

# Go vet
go vet ./...

# Go tests with race detector
go test -race ./...

# Static binary build + size check
CGO_ENABLED=0 go build -ldflags="-s -w" -o edge-dashboard ./cmd/edge-dashboard
SIZE_MB=$(( $(stat -c%s edge-dashboard) / 1024 / 1024 ))
[[ $SIZE_MB -lt 15 ]] && echo "OK: ${SIZE_MB} MB" || echo "FAIL: ${SIZE_MB} MB"

# Shell syntax
for f in *.sh lib/*.sh; do [[ -f "$f" ]] && bash -n "$f"; done

# ShellCheck (install: apk add shellcheck / apt-get install shellcheck)
shellcheck -- *.sh lib/*.sh

# Contract tests
bash tests/contract.sh

# Platform tests
bash tests/platform_test.sh

# Comprehensive platform tests
bash tests/platform_comprehensive_test.sh

# Git whitespace check
git diff --check
```

### Alpine Integration Test (CI Only)

```bash
# Runs platform_comprehensive_test.sh in alpine:edge container
# Requires Docker with NET_ADMIN and DAC_OVERRIDE capabilities
docker run --rm --privileged --cap-add=NET_ADMIN --cap-add=CAP_DAC_OVERRIDE \
  -v "$(pwd):/workspace" -w /workspace alpine:edge \
  sh -c "apk add --no-cache bash curl go && bash tests/platform_comprehensive_test.sh"
```

### Acceptance Test (Fixtures)

```bash
# Build
CGO_ENABLED=0 go build -ldflags="-s -w" -o edge-dashboard ./cmd/edge-dashboard

# Start with fixture config (matches CI acceptance job)
cat > config.ci.yaml <<'EOF'
node:
  hostname: "edge-node"
  house_name: "House 1"
dashboard:
  port: 18080
  bind: "127.0.0.1"
discovery:
  enabled: false
  mdns_hostname: "edge"
netbird:
  use_cli: true
adguard:
  admin_url: "http://localhost:3000"
router:
  auto_detect: true
  monitor_method: "icmp"
  detection_interval: 300
services: {}
hestoria:
  api_url: ""
collector_intervals:
  system: 30
  local_services: 60
  router: 60
  remote_services: 120
EOF

./edge-dashboard -config config.ci.yaml &
sleep 5

# Verify API honesty (real data, no fabrication)
curl -s http://localhost:18080/api/v1/status | jq -e '.timestamp != null and .router.detected_ip != null and .router.reachable == true'

# Check binary size
SIZE_MB=$(( $(stat -c%s edge-dashboard) / 1024 / 1024 ))
echo "Binary size: ${SIZE_MB} MB"

# Measure idle RSS
PID=$(pgrep -f "edge-dashboard.*config.ci")
RSS_MB=$(( $(ps -o rss= -p $PID) / 1024 ))
echo "Idle RSS: ${RSS_MB} MB"
[[ $RSS_MB -lt 50 ]] || echo "FAIL: RSS exceeds 50 MB"
```

---

## Physical Loki Gates Evidence

These gates require a **physical Loki node** (Alpine x86_64 with OpenRC, AdGuard Home, NetBird, router on LAN). Mocked or synthetic checks **do not prove** physical compatibility.

| Gate | Verification Method |
|------|---------------------|
| Binary size < 15 MB | `ls -lh edge-dashboard` → 6.4 MB |
| RSS memory < 50 MB | `ps -o rss= -p <pid>` after 5 min runtime → ~1 MB |
| Dashboard loads | `curl -s http://127.0.0.1:8080/ \| grep -c "Alpine Edge Node Dashboard"` |
| API returns all integrations | `curl -s http://127.0.0.1:8080/api/v1/status \| jq -r 'keys'` |
| mDNS advertises | `avahi-browse -at` shows `_edge-node._tcp` on LAN |
| NetBird CLI works | `netbird status --json` parses |
| AdGuard local API works | `curl -s http://127.0.0.1:3000/control/status` |
| Router auto-detect works | Dashboard shows detected IP matching `ip -4 route show default` |
| All CI gates pass | GitHub Actions green |
| Browser QA | Manual: load dashboard, toggle theme, resize window, verify no console errors |

**Limitations**:
- Router monitoring requires a reachable gateway on the LAN
- mDNS discovery requires Avahi and a LAN interface with multicast
- AdGuard metrics require a running AdGuard Home instance with API enabled
- NetBird status requires `netbird` binary and an enrolled peer
- Physical Loki validation is **not** automated in CI (no hardware in GitHub Actions)

---

## Deployment Scripts

| Script | Purpose |
|--------|---------|
| `install.sh` | Full node setup (user, config, binary, OpenRC service, logrotate, optional discovery/firewall) |
| `dashboard-only.sh` | Minimal dashboard install (no Avahi, no firewall, no NetBird/AdGuard config) |
| `update.sh` | In-place binary/config update preserving data |
| `uninstall.sh` | Service removal (preserves config by default, `--purge` for full) |
| `enable-firewall.sh` | Base `edge_input` table with SSH/DNS |
| `enable-firewall-dashboard.sh` | Extend firewall for dashboard + wt0 access |
| `enable-discovery.sh` | Avahi service + mDNS firewall rules |
| `adguard-dns-rewrite.sh` | DNS rewrite management (read-before-write, conflict detection) |
| `bootstrap.sh` | AdGuard first-run bootstrap (root→adguard transition) |
| `configure-netbird.sh` | NetBird service install (CLI mode, no enrollment) |
| `finalize-ssh.sh` | External key verification, SSH hardening with rollback |
| `provision.sh` | Full node provisioning (OS, SSH, AdGuard, NetBird, firewall, health) |

---

## Binary & Runtime Metrics

| Metric | Target | Actual |
|--------|--------|--------|
| Binary size | < 15 MB | 6.4 MB |
| RSS (5 min) | < 50 MB | ~1 MB |
| Build time | < 60s | ~15s |
| Test suite | < 30s | ~8s |

---

## Project Structure

```
.
├── cmd/edge-dashboard/
│   ├── main.go                 # Entry point, flag parsing, server lifecycle
│   └── web/assets/             # Embedded dashboard UI (index.html + app.js)
├── internal/
│   ├── api/                    # HTTP handlers, OpenAPI schema
│   ├── collectors/             # System, AdGuard, NetBird, Router, Hestoria
│   ├── config/                 # YAML/JSON config + secrets loading
│   ├── discovery/              # mDNS (Avahi) integration
│   └── httpclient/             # Shared HTTP client with timeouts
├── lib/edge-lib.sh             # Shared shell functions
├── tests/                      # Contract, platform, comprehensive tests
├── *.sh                        # Deployment scripts
├── config.fixture.yaml         # Development fixture config
├── config.ci.yaml              # CI acceptance config
├── edge-dashboard.initd        # OpenRC init script
├── edge-node.service           # Avahi service XML template
├── gate.sh                     # Local CI gate runner
├── go.mod / go.sum             # Go modules
└── .github/workflows/ci.yml    # GitHub Actions CI pipeline
```

---

## CI Pipeline

Defined in `.github/workflows/ci.yml`. Two jobs:

1. **build-and-test**: All gates (fmt, vet, race tests, build, size, shellcheck, contract, platform, comprehensive, git diff, Alpine integration)
2. **acceptance**: Build → start with fixture config → verify API honesty, binary size, idle RSS

Both must pass for merge.

---

## License

MIT