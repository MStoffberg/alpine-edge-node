#!/bin/sh
set -eu
umask 077
[ "$(id -u)" = 0 ] && [ -f /etc/alpine-release ] || { echo 'Run as root on Alpine.' >&2; exit 1; }
[ -s /etc/edge-lite/dashboard.json ] && [ -s /etc/edge-lite/sync.json ] && [ -x /etc/init.d/edge-lite-sync ] || { echo 'Existing Edge Lite sync configuration required.' >&2; exit 1; }
work=$(mktemp -d /tmp/edge-sync-status.XXXXXX)
trap 'rm -rf "$work"' EXIT
install -d -m 700 /root/edge-lite-backups
backup=$(mktemp -d /root/edge-lite-backups/sync-status.XXXXXX)
cp -p /usr/local/sbin/edge-lite-status "$backup/status"
cp -p /etc/init.d/edge-lite-sync "$backup/service"
cat > "$work/status" <<'STATUS'
#!/bin/sh
set -eu
umask 077
cfg=/etc/edge-lite/dashboard.json
auth=/etc/edge-lite/adguard-auth.json
web=/var/www/edge-lite
api=$(jq -r '.adguardApi' "$cfg")
work=$(mktemp -d /run/edge-lite-status.XXXXXX)
trap 'rm -rf "$work"' EXIT
# curl config file avoids placing the password in process arguments.
jq -r '(.username+":"+.password)|"user = "+@json' "$auth" > "$work/curl.conf"
printf 'null\n' > "$work/stats"
if curl -fsS --max-time 4 -K "$work/curl.conf" "$api/control/stats" > "$work/raw" && jq -e 'type=="object" and has("num_dns_queries")' "$work/raw" >/dev/null 2>&1; then
  jq '{queries:.num_dns_queries,blocked:.num_blocked_filtering}' "$work/raw" > "$work/stats"
fi
gateway=$(ip -4 route show default | awk 'NR==1{print $3}')
router=false
[ -z "$gateway" ] || { ping -c 1 -W 1 "$gateway" >/dev/null 2>&1 && router=true; }
vpn=false
if netbird status --json 2>/dev/null | jq -e '.management.connected == true' >/dev/null 2>&1; then vpn=true; fi
# Check DNS on loopback and LAN; IPv4 loopback may be intercepted.
dns=false
lan_ip=$(ip -4 -o addr show scope global | awk '$2!="wt0" {split($4,a,"/");print a[1];exit}')
for dns_host in 127.0.0.1 ::1 "$lan_ip"; do
  [ -n "$dns_host" ] || continue
  if dig @"$dns_host" example.com A +time=2 +tries=1 2>/dev/null | grep -q 'status: NOERROR'; then dns=true; break; fi
done
hardened=false
if [ -e /etc/edge-lite/netbird-only ] || [ -e /etc/edge-lite/hardened ]; then hardened=true; fi
# Read only sanitised outcome/time from the private sync log.
sync=false
sync_result=unconfigured
sync_last=''
if [ -s /etc/edge-lite/sync.json ]; then
  sync_result=stopped
  if rc-service edge-lite-sync status >/dev/null 2>&1; then
    sync=true
    sync_result=unknown
  fi
  if [ -r /var/log/edge-lite-sync.log ]; then
    # Upstream emits INFO/ERROR "Sync done"; early failures also log ERROR.
    # The console logger's timestamp is the first field.
    result=$(tail -n 1000 /var/log/edge-lite-sync.log | awk '
      $1 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T/ {
        if ($2=="INFO" && $3=="sync" && /AdGuardHome sync/) state="unknown"
        if ($2=="INFO" && $3=="sync" && /Start sync/) state="syncing"
        if ($2=="INFO" && $3=="sync" && /Sync done/) { state="success"; last=$1 }
        if ($2=="ERROR" && ($3=="sync" || $3=="client")) state="failed"
      }
      END { if(state=="") state="unknown"; printf "%s|%s\n",state,last }
    ')
    sync_last=${result#*|}
    if [ "$sync" = true ]; then sync_result=${result%%|*}; fi
  fi
fi
uptime=$(cut -d. -f1 /proc/uptime)
mem=$(awk '/MemTotal:/{t=$2}/MemAvailable:/{a=$2}END{if(t>0)printf "%d",(t-a)*100/t;else print 0}' /proc/meminfo)
disk=$(df -P / | awk 'END{gsub(/%/,"",$5);print $5}')
jq -n --slurpfile cfg "$cfg" --slurpfile stats "$work/stats" --arg timestamp "$(date -u +%FT%TZ)" --arg routerIP "$gateway" --argjson router "$router" --argjson vpn "$vpn" --argjson dns "$dns" --argjson sync "$sync" --arg syncResult "$sync_result" --arg syncLast "$sync_last" --argjson hardened "$hardened" --argjson uptime "$uptime" --argjson mem "$mem" --argjson disk "$disk" '{
  house:$cfg[0].house,host:$cfg[0].host,homeUrl:$cfg[0].homeUrl,nvrUrl:$cfg[0].nvrUrl,adguardPort:($cfg[0].adguardApi|split(":")|last),
  timestamp:$timestamp,routerIP:$routerIP,router:$router,vpn:$vpn,dns:$dns,syncRunning:$sync,syncResult:$syncResult,syncLastSuccess:$syncLast,hardened:$hardened,uptime:$uptime,memory:$mem,disk:$disk,adguard:$stats[0]
}' > "$web/.status.tmp"
chmod 644 "$web/.status.tmp"
mv -f "$web/.status.tmp" "$web/status.json"
STATUS
sh -n "$work/status"
if ! grep -Fq 'output_log="/var/log/edge-lite-sync.log"' /etc/init.d/edge-lite-sync; then
  grep -Fxq 'command_args="run --config /etc/edge-lite/sync.json"' /etc/init.d/edge-lite-sync || { echo 'Unexpected sync service configuration; no changes made.' >&2; exit 1; }
  grep -Eq '^[[:space:]]*(output_log|error_log|start_pre|export LOG_FORMAT|export LOG_LEVEL)' /etc/init.d/edge-lite-sync && { echo 'Custom logging or startup settings detected; no changes made.' >&2; exit 1; }
  cp -p /etc/init.d/edge-lite-sync "$work/service"
  cat >> "$work/service" <<'LOGGING'
# Keep logs private; do not expose the sync API to the household LAN.
export LOG_FORMAT=console
export LOG_LEVEL=info
output_log="/var/log/edge-lite-sync.log"
error_log="/var/log/edge-lite-sync.log"
start_pre(){ checkpath -f -m 0600 -o root:root /var/log/edge-lite-sync.log; }
LOGGING
  sh -n "$work/service"
  install -m 755 "$work/service" /etc/init.d/edge-lite-sync
  if ! rc-service edge-lite-sync restart; then
    cp -p "$backup/service" /etc/init.d/edge-lite-sync
    rc-service edge-lite-sync restart || true
    echo "Sync restart failed; restored previous service definition. Backup: $backup" >&2
    exit 1
  fi
fi
install -m 755 "$work/status" /usr/local/sbin/edge-lite-status
if ! /usr/local/sbin/edge-lite-status; then
  cp -p "$backup/status" /usr/local/sbin/edge-lite-status
  echo 'Status collector failed; restored previous collector.' >&2
  exit 1
fi
curl -fsSL --retry 2 --max-time 60 https://raw.githubusercontent.com/MStoffberg/alpine-edge-node/e520c2389aebe7011f15eb5c7f7522ae23a17c76/update-ui.sh -o "$work/ui.sh"
sh -n "$work/ui.sh"
sh "$work/ui.sh"
echo "Sync status updated. Backup: $backup"
echo 'No NetBird or AdGuard Home restart. Sync credentials and settings unchanged.'
echo 'Check progress with: tail -n 30 /var/log/edge-lite-sync.log'
