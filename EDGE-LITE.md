# Edge Lite — household node

A simpler alternative to the original Go-based installer. Native Alpine/OpenRC, no Docker or compiler on the node. The repository retains the original installer and its CI for legacy deployments.

## Install or repair

Log in to the Alpine x86_64 node, become root, and keep a working SSH session/console available.

```sh
apk add --no-cache bash curl ca-certificates && curl -fsSL https://raw.githubusercontent.com/MStoffberg/alpine-edge-node/master/setup-lite.sh -o /root/setup-lite.sh && bash -n /root/setup-lite.sh && bash /root/setup-lite.sh
```

Use an existing administrator account, e.g. `keiki`. Installation and firewall activation proceed automatically. Enter the hostname (e.g. `angela`), house display name, optional NetBird setup key, links to the main household portal and local NVR, and AdGuard credentials if required. Never paste secrets into GitHub or a chat.

For a fresh AdGuard installation, the wizard API is temporarily bound to loopback port 3001, with the final admin service on 3000. If automatic configuration fails, the script shows the actual response and listener information and offers an SSH tunnel to finish the wizard. Existing valid AdGuard configuration is kept. The first-run password (if generated successfully) is at `/root/edge-node-secrets/adguard-bootstrap-password`.

## SSH

The original installer imported public keys from https://github.com/MStoffberg.keys. The new installer imports these keys automatically by default. To skip key import, run `EDGE_SSH_KEY_URL='' bash /root/setup-lite.sh`. Set `EDGE_SSH_KEY_URL` to another HTTPS public-key URL to override. The matching private key remains on your PC. Existing authorized keys are preserved. Do not disable password/root login until you have verified a separate key-based login.

```sh
ssh keiki@angela.local
```

## Dashboard

Open `http://angela.local/` or the LAN IPv4 address. Family members receive local links, aggregate DNS stats, router reachability, VPN state, memory/disk/uptime. The camera link opens the local NVR's own interface; no video proxy or recording service is installed. A sync-service indicator reports service status, not confirmed sync success. No passwords or setup keys are included in the static files.

Bare hostnames are accepted; public domains default to HTTPS and IP addresses and `.local` hosts default to HTTP. Enter `skip` to omit a link. The dashboard is served by a dedicated nginx worker, and a shell collector refreshes a small JSON file every 30 seconds. No Go build, frontend framework or dashboard API service is required. OpenRC and a 15-minute health check restart stopped services.

## NetBird and DNS sync

Create a setup key in NetBird's management console, paste it at the hidden terminal prompt and allow the peer to join. Use appropriate peer groups and narrow policies. The setup key is removed from the temporary directory after enrollment.

The main AdGuard HTTP(S) endpoint must be reachable at a stable direct NetBird IPv4 address (100.64.0.0/10) and port. If the main AdGuard is on a different host behind a routing peer, configure an appropriately restricted route or place a NetBird peer on the AdGuard host; the current installer expects the direct peer endpoint, not an arbitrary routed LAN address.

When both AdGuard instances are initialized and their credentials work, select pull-sync. The installer downloads the checksum-pinned adguardhome-sync v0.10.2 binary and runs it at startup and every 15 minutes. It copies blocklists, allowlists, user rules and blocked services only. DHCP, TLS, clients, DNS access lists, upstream settings and rewrites stay local. Do not configure a second central sync job to manage the same replica simultaneously. To defer sync, answer no; rerun later. The family dashboard works without the sync service.

## Moving to another house

Reserve the node's address on the destination router. Reboot after moving. The dashboard listens on IPv4 and the edge firewall derives the current LAN subnet on each start; the LAN interface used by Avahi should remain the same (rerun setup if it changes). Verify DNS and NetBird before pointing DHCP clients at AdGuard. No Internet port forwarding is needed.

## Files and recovery

- /etc/edge-lite/dashboard.json — non-secret household links and settings
- /etc/edge-lite/adguard-auth.json — local API credentials, root only
- /etc/edge-lite/sync.json — sync credentials, root only
- /root/edge-lite-backups/ — protected pre-install backups
- /var/www/edge-lite/ — public static dashboard files and aggregate status
- /usr/local/sbin/edge-lite-firewall — current LAN/VPN host firewall
- /etc/periodic/15min/edge-lite-health — service recovery

```sh
rc-status
netbird status
nslookup example.com 127.0.0.1
curl -fsS http://127.0.0.1/status.json
rc-service edge-lite-web status
rc-service edge-lite-sync status
```

If locked out by the edge firewall, use the physical console:
```sh
rc-service edge-firewall stop
rc-update del edge-firewall default
```
This removes only the edge_input table, not NetBird's tables. Do not leave the node unprotected on an untrusted network.

The script does not configure BIOS power recovery, router DHCP, NVRs, central access policies, full system upgrades or automatic backups beyond its pre-install configuration copies. It has not yet been physically tested on Angela or Loki.

## Family hostname and final security hardening

The installer asks for the node hostname and a separate family dashboard hostname. For example, keep `angela` as the system name and enter `aqilah` or `aqilah.local` for the dashboard to advertise `http://aqilah.local/` through Avahi. This requires mDNS support on the LAN; arbitrary DNS suffixes are not automatically provisioned.

After verifying a separate OpenSSH key-based login over NetBird, run as root:

```sh
/usr/local/sbin/edge-harden start keiki
```

Type HARDEN, open a new key-based OpenSSH connection over NetBird, then run `doas /usr/local/sbin/edge-harden confirm` and type CONFIRM within five minutes. Unconfirmed changes roll back automatically (including on reboot). Keep console access and the first SSH session open. Use `edge-harden rollback` for a pending change or `edge-harden disable` to undo confirmed hardening.

The staged policy blocks LAN SSH and AdGuard administration, disables OpenSSH root and password authentication, and keeps LAN DNS, HTTP dashboard and mDNS working. Both edge firewall tables accept all traffic arriving on the NetBird interface, subject to NetBird's access policies and other host rules. Do not grant untrusted devices access through a broad default policy. NetBird's built-in SSH server is separate and is not modified. No forwarding restrictions are added. The local dashboard hides its AdGuard admin link when hardened; remote access uses the NetBird IP. Physical integration testing is still required.
