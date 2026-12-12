#!/bin/sh
# Update only the static Edge Lite dashboard.
set -eu
umask 022
[ "$(id -u)" = 0 ] || { echo 'Run as root.' >&2; exit 1; }
[ -s /etc/edge-lite/dashboard.json ] && [ -d /var/www/edge-lite ] || { echo 'Edge Lite is not installed.' >&2; exit 1; }
ui_stage=$(mktemp -d /var/www/edge-lite/.ui.XXXXXX)
trap 'rm -rf "$ui_stage"' EXIT
cat > "$ui_stage/index.html" <<'HTML'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="theme-color" content="#f5f7fa">
<title>Home network</title>
<link rel="stylesheet" href="/style.css">
<script defer src="/app.js"></script>
</head>
<body>
<main class="shell">
  <nav class="topbar"><div class="brand"><span class="brand-icon"><svg viewBox="0 0 24 24"><path d="m3 10 9-7 9 7v10H3z"/><path d="M9 20v-7h6v7"/></svg></span><span>Home network</span></div><span class="local-label">LOCAL HOME</span></nav>
  <header class="hero">
    <div><p class="eyebrow">YOUR HOME · LOCAL NETWORK</p><h1 id="house">Welcome home</h1><p class="intro">Welcome to your home network.</p><p class="updated" id="updated" role="status">Connecting to your home…</p></div>
    <div class="hero-right"><span class="pill" id="online"><i></i> <span id="onlineText">Checking</span></span><svg class="hero-art" viewBox="0 0 220 120" aria-hidden="true"><circle cx="110" cy="60" r="54"/><circle cx="110" cy="60" r="40"/><path d="m81 59 29-23 29 23v28H81z"/><path d="M102 87V68h16v19"/><circle class="node" cx="56" cy="60" r="4"/><circle class="node" cx="164" cy="60" r="4"/><circle class="node" cx="110" cy="6" r="4"/></svg></div>
  </header>
  <section aria-labelledby="quick-heading"><div class="section-head"><h2 id="quick-heading">Your shortcuts</h2><span>Everything in one place</span></div>
    <div class="shortcuts">
      <a id="home" class="shortcut primary" hidden><span class="app-icon"><svg viewBox="0 0 24 24"><rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/></svg></span><span class="arrow">↗</span><strong>Homelab Home</strong><span>Family apps and services</span></a>
      <a id="camera" class="shortcut" hidden><span class="app-icon"><svg viewBox="0 0 24 24"><rect x="3" y="6" width="12" height="12" rx="2"/><path d="m15 10 6-3v10l-6-3"/></svg></span><span class="arrow">↗</span><strong>Home cameras</strong><span>View your local recorder</span></a>
      <a id="adguard" class="shortcut" hidden><span class="app-icon green"><svg viewBox="0 0 24 24"><path d="M12 3 4 6v6c0 5 8 9 8 9s8-4 8-9V6z"/><path d="m8 12 3 3 5-6"/></svg></span><span class="arrow">↗</span><strong>AdGuard Home</strong><span>Manage DNS protection</span></a>
      <a id="routerLink" class="shortcut" hidden><span class="app-icon amber"><svg viewBox="0 0 24 24"><rect x="3" y="13" width="18" height="6" rx="2"/><path d="M7 13V7m10 6V7m-7 9h.01m4 0h.01"/></svg></span><span class="arrow">↗</span><strong>House router</strong><span>Router administration</span></a>
      <a id="netbirdLink" class="shortcut" hidden><span class="app-icon purple"><svg viewBox="0 0 24 24"><circle cx="12" cy="5" r="2"/><circle cx="5" cy="19" r="2"/><circle cx="19" cy="19" r="2"/><path d="M11 7 6 17m7-10 5 10M7 19h10"/></svg></span><span class="arrow">↗</span><strong>NetBird</strong><span>Private network console</span></a>
    </div><p id="noLinks" class="muted" hidden>No shortcuts configured yet.</p>
  </section>
  <section aria-labelledby="status-heading"><div class="section-head"><h2 id="status-heading">House status</h2><span>Refreshes every 30 seconds</span></div>
    <div class="health-grid">
      <article class="health"><span class="health-icon"><svg viewBox="0 0 24 24"><path d="M3 9a14 14 0 0 1 18 0M6 13a9 9 0 0 1 12 0m-9 4a4 4 0 0 1 6 0m-3 3h.01"/></svg></span><div><span class="label">House router</span><strong class="state" id="router">—</strong><small id="gateway">—</small></div></article>
      <article class="health"><span class="health-icon green"><svg viewBox="0 0 24 24"><path d="M12 3 4 6v6c0 5 8 9 8 9s8-4 8-9V6z"/><path d="m8 12 3 3 5-6"/></svg></span><div><span class="label">DNS protection</span><strong class="state" id="dns">—</strong><small>AdGuard Home</small></div></article>
      <article class="health"><span class="health-icon purple"><svg viewBox="0 0 24 24"><rect x="5" y="10" width="14" height="11" rx="2"/><path d="M8 10V7a4 4 0 0 1 8 0v3"/></svg></span><div><span class="label">Private network</span><strong class="state" id="vpn">—</strong><small>NetBird VPN</small></div></article>
    </div>
    <div class="details">
      <article class="panel protection"><div class="panel-head"><div><span class="eyebrow">NETWORK PROTECTION</span><h3>AdGuard statistics</h3></div><span class="mini-mark">DNS</span></div>
        <div class="numbers"><div><span class="label">DNS queries</span><strong id="queries">—</strong></div><div><span class="label">Blocked queries</span><strong id="blocked" class="green-text">—</strong></div></div>
        <div class="bar-label"><span>Blocked traffic</span><strong id="blockedRate">—</strong></div><div class="bar"><progress id="blockedBar" max="100" value="0" aria-label="Blocked traffic percentage"></progress></div><p class="muted">Current AdGuard statistics period</p>
      </article>
      <article class="panel device"><div class="panel-head"><div><span class="eyebrow">EDGE NODE</span><h3 id="deviceName">Home server</h3></div><span class="mini-mark">LOCAL</span></div>
        <div class="device-line"><span>Uptime</span><strong id="uptime">—</strong></div><div class="device-line"><span>Memory</span><strong id="memory">—</strong></div><div class="bar"><progress id="memoryBar" max="100" value="0" aria-label="Memory usage"></progress></div><div class="device-line"><span>Storage</span><strong id="disk">—</strong></div><div class="bar"><progress id="diskBar" max="100" value="0" aria-label="Disk usage"></progress></div><div class="device-line sync-line"><span>AdGuard sync</span><strong class="state" id="sync">—</strong></div><small id="syncDetail">Waiting for sync status…</small>
      </article>
    </div>
  </section>
  <footer><span>Alpine Linux · Edge Lite</span><span>Private by design · Runs locally</span></footer>
</main>
</body></html>
HTML
cat > "$ui_stage/style.css" <<'CSS'
:root{color-scheme:light dark;--bg:#f5f7fa;--surface:#fff;--text:#192432;--muted:#667487;--border:#e3e8ef;--accent:#4169b2;--hero:#eaf0fc;--hero-line:#b3c5ea;--green:#16805d;--green-bg:#e7f4ed;--blue-bg:#eaf0fd;--purple:#7454a6;--purple-bg:#f0ebfa;--amber:#a66a20;--amber-bg:#fbf1e3;--track:#e7edf3;--warn:#a56819;--shadow:0 2px 8px #253a5310}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:15px/1.5 system-ui,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}a{color:inherit;text-decoration:none}button,a{-webkit-tap-highlight-color:transparent}svg{width:24px;height:24px;fill:none;stroke:currentColor;stroke-width:1.7;stroke-linecap:round;stroke-linejoin:round}[hidden]{display:none!important}
.shell{max-width:1180px;margin:auto;padding:24px clamp(16px,4vw,48px) 24px}.topbar,.brand,.section-head,.panel-head,.bar-label,.device-line,footer{display:flex;align-items:center;justify-content:space-between;gap:12px}.topbar{margin-bottom:23px}.brand{justify-content:flex-start;font-weight:700;font-size:16px;letter-spacing:-.02em}.brand-icon,.app-icon,.health-icon{display:grid;place-items:center;border-radius:13px;color:var(--accent);background:var(--blue-bg);width:44px;height:44px;flex-shrink:0}.brand-icon{background:var(--accent);color:white;width:36px;height:36px;border-radius:11px}.brand-icon svg{width:21px;height:21px}.local-label,.eyebrow{font-size:10px;letter-spacing:.13em;font-weight:750;color:var(--muted)}.hero{display:flex;justify-content:space-between;gap:20px;align-items:center;min-height:200px;padding:clamp(22px,4vw,38px);border:1px solid var(--hero-line);border-radius:24px;background:var(--hero);margin-bottom:32px;overflow:hidden}.hero .eyebrow{color:var(--accent);margin:0 0 10px}.hero h1{font-size:clamp(32px,5vw,49px);letter-spacing:-.045em;line-height:1.1;margin:0 0 10px;overflow-wrap:anywhere}.intro{font-size:16px;margin:0;color:var(--muted)}.updated{font-size:12px;margin:20px 0 0;color:var(--muted)}.hero-right{align-self:stretch;display:flex;flex-direction:column;align-items:flex-end;justify-content:space-between}.pill{display:flex;align-items:center;gap:7px;background:var(--surface);border:1px solid var(--border);border-radius:100px;padding:7px 12px;white-space:nowrap;font-size:12px;font-weight:650}.pill i{width:8px;height:8px;border-radius:50%;background:var(--muted)}.pill.good i{background:var(--green)}.hero-art{width:176px;height:96px;color:var(--hero-line);stroke-width:1.3}.hero-art .node{fill:var(--accent);stroke:none}.section-head{margin:0 0 13px;align-items:baseline}.section-head h2{font-size:20px;letter-spacing:-.025em;margin:0}.section-head>span{font-size:12px;color:var(--muted)}.shortcuts{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:12px;margin-bottom:32px}.shortcut,.health,.panel{background:var(--surface);border:1px solid var(--border);border-radius:17px;box-shadow:var(--shadow)}.shortcut{position:relative;padding:17px;min-height:150px;display:flex;flex-direction:column;align-items:flex-start;transition:transform .15s,border-color .15s}.shortcut:hover,.shortcut:focus-visible{transform:translateY(-2px);border-color:var(--accent);outline:2px solid transparent}.shortcut strong{font-size:16px;letter-spacing:-.015em;margin:14px 0 3px}.shortcut>span:last-child{font-size:12px;color:var(--muted)}.shortcut.primary{border-color:var(--hero-line);background:var(--hero)}.primary .app-icon{background:var(--accent);color:#fff}.arrow{position:absolute;top:16px;right:17px;color:var(--muted);font-size:18px}.green{background:var(--green-bg);color:var(--green)}.purple{background:var(--purple-bg);color:var(--purple)}.amber{background:var(--amber-bg);color:var(--amber)}.health-grid{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:12px;margin-bottom:12px}.health{display:flex;gap:13px;align-items:center;padding:16px;min-width:0}.health-icon{width:40px;height:40px;border-radius:12px}.health-icon svg{width:21px;height:21px}.health>div{min-width:0}.label{display:block;color:var(--muted);font-size:12px}.health strong{display:block;font-size:17px;overflow-wrap:anywhere}.health small,.device small{display:block;color:var(--muted);font-size:11px;overflow-wrap:anywhere}.state{color:var(--muted)}.state.good,.green-text,.pill.good{color:var(--green)}.state.warn{color:var(--warn)}.details{display:grid;grid-template-columns:1.15fr 1fr;gap:12px}.panel{padding:22px;min-width:0}.panel h3{font-size:19px;margin:4px 0 0;letter-spacing:-.025em;overflow-wrap:anywhere}.mini-mark{font-size:10px;color:var(--muted);border:1px solid var(--border);border-radius:6px;padding:4px 7px;letter-spacing:.08em;white-space:nowrap}.numbers{display:grid;grid-template-columns:1fr 1fr;gap:14px;margin:24px 0}.numbers strong{display:block;font-size:clamp(22px,3.5vw,36px);line-height:1.2;font-variant-numeric:tabular-nums;letter-spacing:-.04em;overflow-wrap:anywhere;margin-top:6px}.bar-label,.device-line{font-size:12px;color:var(--muted)}.bar-label strong,.device-line strong{color:var(--text);font-variant-numeric:tabular-nums}.bar{margin:7px 0;height:8px;border-radius:20px;background:var(--track);overflow:hidden}progress{appearance:none;width:100%;height:100%;display:block;border:none;background:transparent;color:var(--accent)}progress::-webkit-progress-bar{background:transparent}progress::-webkit-progress-value{background:var(--accent);border-radius:20px}progress::-moz-progress-bar{background:var(--accent);border-radius:20px}.protection progress::-webkit-progress-value{background:var(--green)}.protection progress::-moz-progress-bar{background:var(--green)}.muted{color:var(--muted);font-size:12px}.device .panel-head{margin-bottom:16px}.device-line{margin-top:10px}.device-line .state.good{color:var(--green)}.device-line .state.warn{color:var(--warn)}.sync-line{border-top:1px solid var(--border);padding-top:12px;margin-top:15px}footer{font-size:11px;color:var(--muted);margin-top:24px;flex-wrap:wrap}
@media(prefers-color-scheme:dark){:root{--bg:#10151d;--surface:#19212c;--text:#e9eef5;--muted:#9aaabd;--border:#2b3746;--accent:#a2bfff;--hero:#202d47;--hero-line:#405578;--green:#79d5ac;--green-bg:#233d36;--blue-bg:#263751;--purple:#bfa5ee;--purple-bg:#372e4b;--amber:#e7b879;--amber-bg:#403626;--track:#303d4d;--warn:#e7b879;--shadow:none}.brand-icon,.primary .app-icon{color:#172641}}
@media(max-width:760px){.health-grid{grid-template-columns:1fr}.health{padding:12px 16px}.details{grid-template-columns:1fr}.hero-art{width:110px;height:70px}.shortcuts{grid-template-columns:repeat(2,minmax(0,1fr))}}@media(max-width:440px){.shell{padding:16px 14px}.hero{min-height:170px;padding:19px;gap:8px}.hero-right{justify-content:flex-start}.hero-art{display:none}.hero h1{font-size:29px}.intro{font-size:13px}.pill{font-size:11px;padding:5px 8px}.section-head>span{font-size:10px}.shortcut{padding:14px;min-height:140px}.shortcut strong{font-size:15px}.panel{padding:17px}}@media(prefers-reduced-motion:reduce){*{transition:none!important}}
CSS
cat > "$ui_stage/app.js" <<'JS'
'use strict';
const el=id=>document.getElementById(id);
const set=(id,value)=>{el(id).textContent=value;};
function link(id,value){const a=el(id);try{const u=new URL(value);if(!['http:','https:'].includes(u.protocol)||u.username||u.password)throw Error();a.href=u.href;a.hidden=false;}catch{a.hidden=true;}}
function state(id,value,yes,no){const n=el(id);set(id,value?yes:no);n.classList.toggle('good',value===true);n.classList.toggle('warn',value===false);}
function online(ok,label){set('onlineText',label);el('online').classList.toggle('good',ok);}
function number(n){return Number.isFinite(n)?n.toLocaleString():'—';}
function percent(id,bar,n){const valid=Number.isFinite(n)&&n>=0&&n<=100;set(id,valid?Math.round(n)+'%':'—');el(bar).value=valid?n:0;}
function uptime(n){if(!Number.isFinite(n))return '—';const d=Math.floor(n/86400),h=Math.floor(n%86400/3600),m=Math.floor(n%3600/60);return d?d+'d '+h+'h':h?h+'h '+m+'m':m+'m';}
const isVPN=/^100\.(6[4-9]|[789][0-9]|1[01][0-9]|12[0-7])\./.test(location.hostname)||location.hostname.endsWith('.netbird.cloud');
async function refresh(){try{
 const r=await fetch('/status.json',{cache:'no-store'});if(!r.ok)throw Error();const s=await r.json();
 const age=Date.now()-Date.parse(s.timestamp);if(!Number.isFinite(age)||age>120000||age< -120000)throw Error();
 set('house',s.house||'Welcome home');document.title=(s.house||'Home')+' · Home network';set('updated','Last updated '+new Date(s.timestamp).toLocaleTimeString([], {hour:'2-digit',minute:'2-digit'}));online(true,'Online');
 link('home',s.homeUrl);link('camera',s.nvrUrl);
 const ag=new URL(location.href);ag.port=s.adguardPort;ag.pathname='/';ag.search='';ag.hash='';
 link('adguard',ag.href);
 link('routerLink',/^(\d{1,3}\.){3}\d{1,3}$/.test(s.routerIP||'')?'http://'+s.routerIP+'/':null);
 link('netbirdLink','https://app.netbird.io/');
 el('noLinks').hidden=Array.from(document.querySelectorAll('.shortcut')).some(a=>!a.hidden);
 state('router',s.router,'Reachable','No ping reply');set('gateway',s.routerIP||'Unknown');state('dns',s.dns,'Responding','Unavailable');state('vpn',s.vpn,'Connected','Offline');
 set('queries',number(s.adguard?.queries));set('blocked',number(s.adguard?.blocked));
 const q=s.adguard?.queries,b=s.adguard?.blocked;percent('blockedRate','blockedBar',Number.isFinite(q)&&Number.isFinite(b)&&q>0?100*b/q:NaN);
 set('deviceName',s.host||'Home server');set('uptime',uptime(s.uptime));percent('memory','memoryBar',s.memory);percent('disk','diskBar',s.disk);const syncLabels={success:'Synced',failed:'Sync failed',syncing:'Syncing',unknown:'Awaiting result',stopped:'Stopped',unconfigured:'Not configured'};const sr=s.syncResult||'unknown';const syncAge=Date.now()-Date.parse(s.syncLastSuccess||'');const stale=sr==='success'&&(!Number.isFinite(syncAge)||syncAge>35*60000||syncAge< -120000);set('sync',stale?'Sync overdue':(syncLabels[sr]||'Unknown'));el('sync').classList.toggle('good',sr==='success'&&!stale);el('sync').classList.toggle('warn',sr==='failed'||sr==='stopped'||stale);set('syncDetail',s.syncLastSuccess&&Number.isFinite(Date.parse(s.syncLastSuccess))?'Last successful: '+new Date(s.syncLastSuccess).toLocaleString():'No successful sync recorded yet');
 }catch{online(false,'Status unavailable');set('syncDetail','Sync status unavailable');set('updated','No fresh data. Retrying automatically.');for(const id of ['router','dns','vpn','sync','queries','blocked','gateway','uptime']){set(id,'—');el(id).classList.remove('good','warn');}for(const [id,bar] of [['memory','memoryBar'],['disk','diskBar'],['blockedRate','blockedBar']])percent(id,bar,NaN);}}
refresh();setInterval(refresh,30000);
JS
chmod 644 "$ui_stage/index.html" "$ui_stage/style.css" "$ui_stage/app.js"
for asset in index.html style.css app.js; do mv -f "$ui_stage/$asset" "/var/www/edge-lite/$asset"; done
rmdir "$ui_stage"
echo 'Dashboard updated. Refresh your browser with Ctrl+F5. No services restarted.'
