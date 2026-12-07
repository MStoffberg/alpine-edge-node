#!/bin/sh
# Advertise the real central Silo API locally without terminating its TLS.
set -eu
umask 077
[ "$(id -u)" = 0 ] && [ -f /etc/alpine-release ] || { echo 'Run as root on Alpine.' >&2; exit 1; }
state=/etc/edge-lite
fw=/usr/local/sbin/edge-lite-firewall
[ -s "$state/dashboard.json" ] && [ -x "$fw" ] || { echo 'Edge Lite must already be installed.' >&2; exit 1; }
[ -e "$state/netbird-only" ] || { echo 'Complete NetBird-only finalisation first.' >&2; exit 1; }
port=8090
printf 'Central Silo IPv4 address (direct NetBird peer or routed IP): '
read -r host </dev/tty
printf 'Central Silo native API port [8090]: '
read -r upstream_port </dev/tty
upstream_port="${upstream_port:-8090}"
if ! printf '%s\n' "$host" | awk -F. 'NF==4 {for(i=1;i<=4;i++)if($i !~ /^[0-9]+$/ || $i>255 || ($i ~ /^0[0-9]/))exit 1; ok=1} END{if(!ok)exit 1}'; then echo 'Enter a valid IPv4 address.' >&2; exit 1; fi
case "$upstream_port" in ''|*[!0-9]*) echo 'Invalid port.' >&2; exit 1;; esac
[ "$upstream_port" -ge 1 ] && [ "$upstream_port" -le 65535 ] || exit 1
ip route get "$host" | grep -Eq '(^|[[:space:]])dev wt0([[:space:]]|$)' || { echo 'Silo is not routed through NetBird (wt0). Configure its NetBird resource or direct peer address first.' >&2; exit 1; }
identity=$(curl -fsS --connect-timeout 4 --max-time 10 "http://$host:$upstream_port/api/v2/system/identity")
id=$(printf '%s' "$identity" | jq -er '.server_id | select(type=="string" and test("^[A-Za-z0-9-]{1,80}$"))')
printf 'Verified Silo server ID: %s\n' "$id"
printf 'Discovery name [Silo]: '
read -r name </dev/tty
name="${name:-Silo}"
[ "$(printf '%s' "$name" | wc -c)" -le 56 ] || { echo 'Choose a name no longer than 56 bytes.' >&2; exit 1; }
printf '%s' "$name" | grep -q '[[:cntrl:]]' && { echo 'Invalid discovery name.' >&2; exit 1; }
if ss -Hlntp 'sport = :8090' | grep -q .; then
  echo 'Local port 8090 is already occupied. Stop the existing relay or resolve the conflict first.' >&2
  exit 1
fi
apk add --no-cache haproxy
id haproxy >/dev/null
install -d -m 755 /etc/avahi/services /usr/local/sbin
work=$(mktemp -d /tmp/edge-silo.XXXXXX)
trap 'rm -rf "$work"' EXIT
cat > "$work/relay.cfg" <<CFG
global
  user haproxy
  group haproxy
  maxconn 128
defaults
  mode tcp
  timeout connect 5s
  timeout client 1h
  timeout server 1h
frontend silo_lan
  bind 0.0.0.0:$port
  default_backend silo_central
backend silo_central
  server origin $host:$upstream_port
CFG
haproxy -c -f "$work/relay.cfg"
xmlname=$(printf '%s' "$name" | jq -Rs '@html' -r)
cat > "$work/silo.service" <<XML
<?xml version="1.0" standalone='no'?>
<!DOCTYPE service-group SYSTEM "avahi-service.dtd">
<service-group>
  <name replace-wildcards="no">$xmlname</name>
  <service protocol="ipv4">
    <type>_silo._tcp</type>
    <port>$port</port>
    <txt-record>v=1</txt-record>
    <txt-record>id=$id</txt-record>
  </service>
</service-group>
XML
cat > "$work/init" <<'INIT'
#!/sbin/openrc-run
description="Silo native API TCP relay"
command="/usr/sbin/haproxy"
command_args="-db -f /etc/edge-lite/silo-relay.cfg"
supervisor=supervise-daemon
pidfile="/run/edge-silo-relay.pid"
respawn_delay=5
depend(){ need net edge-firewall; after netbird; }
INIT
# Upgrade the existing firewall generator without replacing other local rules.
if ! grep -Fq 'Optional Silo LAN relay' "$fw"; then
  awk '
    /^tmp=\$\(mktemp \/run\/edge-lite-nft\./ && !done {
      print "# Optional Silo LAN relay (native API only)."
      print "if [ -f /etc/edge-lite/silo-relay.enabled ]; then"
      print "  case \", $lan_ports, \" in *\", 8090, \"*) ;; *) lan_ports=\"$lan_ports, 8090\";; esac"
      print "fi"
      done=1
    }
    {print}
    END{if(!done)exit 1}
  ' "$fw" > "$work/firewall" || { echo 'Unsupported firewall generator; update Edge Lite first.' >&2; exit 1; }
  sh -n "$work/firewall"
  cp -p "$fw" "$state/firewall.before-silo"
  install -m 755 "$work/firewall" "$fw"
fi
install -m 600 "$work/relay.cfg" "$state/silo-relay.cfg"
install -m 755 "$work/init" /etc/init.d/edge-silo-relay
touch "$state/silo-relay.enabled"
if ! "$fw"; then
  rm -f "$state/silo-relay.enabled"
  echo 'Firewall validation failed; relay not started.' >&2
  exit 1
fi
rc-update add edge-silo-relay default
if ! rc-service edge-silo-relay start; then
  rc-update del edge-silo-relay default || true
  rm -f "$state/silo-relay.enabled"
  "$fw"
  exit 1
fi
sleep 2
actual=$(curl -fsS --connect-timeout 4 --max-time 10 "http://127.0.0.1:$port/api/v2/system/identity" | jq -r '.server_id' || true)
if [ "$actual" != "$id" ]; then
  rc-service edge-silo-relay stop || true
  rc-update del edge-silo-relay default || true
  rm -f "$state/silo-relay.enabled"
  "$fw"
  echo 'Relay identity check failed; discovery not published.' >&2
  exit 1
fi
install -m 644 "$work/silo.service" /etc/avahi/services/edge-silo.service
# Avahi reloads service files automatically; reload explicitly if supported.
rc-service avahi-daemon reload >/dev/null 2>&1 || true
echo "Silo identity verified through local TCP port $port."
echo 'Published _silo._tcp via Avahi. Open Add Server in Silo on a LAN phone or TV.'
echo 'Use your usual Silo credentials. No public port forward or client VPN needed.'
echo 'The relay does not terminate TLS; clients can verify the original Silo TLS key.'
