# Edge Lite — household node

A simpler alternative to the original Go-based installer. Native Alpine/OpenRC, no Docker or compiler on the node. The repository retains the original installer and its CI for legacy deployments.

## Install or repair

Log in to the Alpine x86_64 node, become root, and keep a working SSH session/console available.

```sh
apk add --no-cache bash curl ca-certificates && curl -fsSL https://raw.githubusercontent.com/MStoffberg/alpine-edge-node/master/setup-lite.sh -o /root/setup-lite.sh && bash -n /root/setup-lite.sh && bash /root/setup-lite.sh
```

Use an existing administrator account, e.g. `keiki`. Installation and firewall activation proceed automatically. Enter the hostname (e.g. `angela`), house display name, optional NetBird setup key, links to the main household portal and local NVR, and AdGuard credentials if required. Never paste secrets into GitHub or a chat.

For a fresh AdGuard installation, the wizard API is temporarily bound to loopback port 3001, with the final admin service on 3000. If automatic configuration fails, the script shows the actual response and listener information and offers manual recovery if a temporary OpenSSH recovery server is already available. Existing valid AdGuard configuration is kept. The first-run password (if generated successfully) is at `/root/edge-node-secrets/adguard-bootstrap-password`.

## NetBird-only remote administration

New installations do not install OpenSSH or import GitHub keys. NetBird enrollment enables its built-in SSH with identity authentication and direct root login disabled. In the NetBird console, enable SSH on the peer and configure a NetBird SSH policy limited to your administrator identity and the local OS account (e.g. `keiki`). Restrict other peer access to trusted devices.

From Windows:

```powershell
netbird ssh keiki@NETBIRD_IP
```

Verify `doas id` returns uid 0. After testing, type NETBIRD in the installer's finalisation prompt. The installer disables any existing OpenSSH/Dropbear services and removes the OpenSSH health check. Existing authorised keys are retained as inactive recovery files. On an already installed node, use the standalone migration instead of reinstalling:

```sh
curl -fsSL https://raw.githubusercontent.com/MStoffberg/alpine-edge-node/master/netbird-only.sh -o /tmp/netbird-only.sh && sh -n /tmp/netbird-only.sh && sh /tmp/netbird-only.sh
```

Run as root from a working NetBird SSH session with physical console access available. Migration does not restart or re-enroll NetBird. It checks that NetBird is connected and SSH is enabled before proceeding. Test another session before rebooting. Existing NetBird authentication settings and management policies are not silently changed by the migration.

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

## Family hostname and security

The installer asks for the system hostname and a separate family dashboard hostname. For example, keep `angela` and advertise `http://aqilah.local/` through Avahi. This requires mDNS support on the LAN.

After finalisation, LAN clients can use TCP/UDP 53, TCP 80, TCP 3000 (or the configured AdGuard admin port) and UDP 5353, but not SSH. AdGuard administration remains password-protected. Trusted NetBird peers are unrestricted by the edge firewall; NetBird policies still apply. No new forwarded-traffic restrictions are imposed. Physical console access remains available. Reset a NetBird-only node from the physical console, not over the VPN. Keep the node's recovery files private.


## Optional Silo discovery relay

Run on a working, NetBird-only Edge Lite node as root:

```sh
curl -fsSL https://raw.githubusercontent.com/MStoffberg/alpine-edge-node/master/silo-discovery.sh -o /tmp/silo-discovery.sh && sh -n /tmp/silo-discovery.sh && sh /tmp/silo-discovery.sh
```

Provide the central Silo API's IPv4 address and native API port (typically 8090, or 8080 depending on the host-network deployment). The edge node must reach that address through `wt0`; configure a NetBird resource or direct NetBird peer and access policy first. The helper validates the public server identity endpoint, creates an Avahi `_silo._tcp` announcement with the actual server ID, and starts a dedicated HAProxy TCP relay on local port 8090. This preserves Silo's original TLS bytes and key. No central credentials or client VPN are required, but normal Silo authentication still applies. The relay is intentionally limited to the native Silo API, not Jellyfin, Audiobookshelf or other services. It opens TCP 8090 to the node's LAN and uses the existing NetBird access rules. Wi-Fi client isolation or blocked multicast can prevent discovery. The optional relay has not yet been tested on physical hardware.

To remove the module, remove its advertisement, disable its OpenRC service, and reapply the edge firewall:

```sh
rm -f /etc/avahi/services/edge-silo.service
rc-service edge-silo-relay stop
rc-update del edge-silo-relay default
rm -f /etc/edge-lite/silo-relay.enabled
/usr/local/sbin/edge-lite-firewall
```
