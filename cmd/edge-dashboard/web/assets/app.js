/**
 * Alpine Edge Node Dashboard - Frontend Application
 * Uses safe DOM APIs only - no innerHTML with untrusted data
 */

(function () {
  'use strict';

  // ============================================================================
  // SAFE OUTPUT ESCAPING UTILITIES
  // ============================================================================

  /**
   * Escape HTML special characters for safe text content insertion.
   * Use when setting textContent or creating text nodes.
   */
  function escapeHtml(text) {
    if (text === null || text === undefined) return '';
    return String(text)
      .replace(/&/g, '&')
      .replace(/</g, '<')
      .replace(/>/g, '>')
      .replace(/"/g, '"')
      .replace(/'/g, '&#039;');
  }

  /**
   * Escape for safe attribute values (double-quoted attributes).
   * Use with element.setAttribute().
   */
  function escapeAttr(text) {
    if (text === null || text === undefined) return '';
    return String(text)
      .replace(/&/g, '&')
      .replace(/"/g, '"')
      .replace(/'/g, '&#039;')
      .replace(/</g, '<')
      .replace(/>/g, '>');
  }

  /**
   * Validate and sanitize URL for safe href/src attributes.
   * Only allows http:, https:, mailto:, tel: schemes.
   * Returns safe URL or '#' for unsafe URLs.
   */
  function safeUrl(url) {
    if (!url) return '#';
    try {
      const parsed = new URL(url, window.location.origin);
      if (parsed.protocol === 'http:' || parsed.protocol === 'https:') {
        return parsed.href;
      }
      if (parsed.protocol === 'mailto:' || parsed.protocol === 'tel:') {
        return parsed.href;
      }
    } catch {
      // Invalid URL, relative path, or javascript: etc.
    }
    return '#';
  }

  /**
   * Create an element with safe text content.
   */
  function createElement(tag, options = {}) {
    const el = document.createElement(tag);
    if (options.class) el.className = options.class;
    if (options.text) el.textContent = options.text;
    
    if (options.attrs) {
      Object.entries(options.attrs).forEach(([key, value]) => {
        el.setAttribute(key, value);
      });
    }
    if (options.data) {
      Object.entries(options.data).forEach(([key, value]) => {
        el.dataset[key] = value;
      });
    }
    return el;
  }

  /**
   * Safe append: clear element and append new children.
   */
  function safeReplaceChildren(parent, ...children) {
    parent.replaceChildren(...children);
  }

  // ============================================================================
  // STATE & CONFIGURATION
  // ============================================================================

  const state = {
    refreshInterval: null,
    isRefreshing: false,
    lastFetchTime: null,
    theme: 'dark',
  };

  const API_BASE = '/api/v1';

  // ============================================================================
  // DOM ELEMENT REFERENCES (cached after DOM ready)
  // ============================================================================

  let elements = {};

  function cacheElements() {
    elements = {
      refreshBtn: document.getElementById('refreshBtn'),
      refreshBtn2: document.getElementById('refreshBtn2'),
      themeToggle: document.getElementById('themeToggle'),
      statusGrid: document.getElementById('statusGrid'),
      routerInfo: document.getElementById('routerInfo'),
      networkInfo: document.getElementById('networkInfo'),
      discoveryInfo: document.getElementById('discoveryInfo'),
      servicesNav: document.getElementById('servicesNav'),
      main: document.getElementById('main'),
    };
  }

  // ============================================================================
  // THEME MANAGEMENT
  // ============================================================================

  function initTheme() {
    const saved = localStorage.getItem('theme');
    const prefersDark = window.matchMedia('(prefers-color-scheme: dark)').matches;
    state.theme = saved || (prefersDark ? 'dark' : 'light');
    applyTheme(state.theme);
  }

  function applyTheme(theme) {
    document.documentElement.setAttribute('data-theme', theme);
    state.theme = theme;
    localStorage.setItem('theme', theme);
    updateThemeToggleAria(theme);
  }

  function updateThemeToggleAria(theme) {
    const btn = elements.themeToggle;
    if (!btn) return;
    const isDark = theme === 'dark';
    btn.setAttribute('aria-pressed', String(isDark));
    btn.setAttribute('aria-label', isDark ? 'Switch to light mode' : 'Switch to dark mode');
  }

  function toggleTheme() {
    applyTheme(state.theme === 'dark' ? 'light' : 'dark');
  }

  // ============================================================================
  // UI HELPERS - SAFE DOM CONSTRUCTION
  // ============================================================================

  /**
   * Create a status indicator element with safe text.
   */
  function createStatusIndicator(status, text) {
    const indicator = createElement('span', {
      class: `status-indicator ${escapeAttr(status)}`,
      text: escapeHtml(text),
    });
    return indicator;
  }

  /**
   * Create an info row with label and value (both escaped).
   */
  function createInfoRow(label, value, valueClass = '') {
    const row = createElement('div', { class: 'info-row' });

    const labelEl = createElement('span', {
      class: 'label',
      text: escapeHtml(label),
    });

    const valueEl = createElement('span', {
      class: `value ${escapeAttr(valueClass)}`,
      text: escapeHtml(value),
    });

    row.appendChild(labelEl);
    row.appendChild(valueEl);
    return row;
  }

  /**
   * Create a detail grid cell (dt/dd pair).
   */
  function createDetailCell(label, value) {
    const dt = createElement('dt', { text: escapeHtml(label) });
    const dd = createElement('dd', { text: escapeHtml(value) });
    return [dt, dd];
  }

  /**
   * Format timestamp safely.
   */
  function formatTime(isoString) {
    if (!isoString) return 'Unknown';
    try {
      return new Date(isoString).toLocaleString();
    } catch {
      return escapeHtml(isoString);
    }
  }

  /**
   * Format uptime safely.
   */
  function formatUptime(seconds) {
    if (typeof seconds !== 'number') return 'Unknown';
    const days = Math.floor(seconds / 86400);
    const hours = Math.floor((seconds % 86400) / 3600);
    const minutes = Math.floor((seconds % 3600) / 60);
    const parts = [];
    if (days) parts.push(`${days}d`);
    if (hours) parts.push(`${hours}h`);
    if (minutes || !days) parts.push(`${minutes}m`);
    return parts.join(' ') || '0m';
  }

  /**
   * Format bytes safely.
   */
  function formatBytes(bytes) {
    if (typeof bytes !== 'number') return 'Unknown';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    let i = 0;
    while (bytes >= 1024 && i < units.length - 1) {
      bytes /= 1024;
      i++;
    }
    return `${bytes.toFixed(1)} ${units[i]}`;
  }

  // ============================================================================
  // WIDGET RENDERERS - ALL USE SAFE DOM APIs
  // ============================================================================

  function renderSystemWidget(container, system) {
    safeReplaceChildren(container,
      createInfoRow('Uptime', formatUptime(system?.uptime_seconds)),
      createInfoRow('CPU', `${system?.cpu_percent ?? '?'}%`),
      createInfoRow('Memory', `${formatBytes(system?.memory_used)} / ${formatBytes(system?.memory_total)}`)
    );
  }

  function renderNodeWidget(container, node) {
    safeReplaceChildren(container,
      createInfoRow('Hostname', node?.hostname),
      createInfoRow('House', node?.house_name)
    );
  }

  function renderNetBirdWidget(container, nb) {
    if (!nb) {
      safeReplaceChildren(container, createElement('div', { class: 'widget-error', text: 'NetBird not configured' }));
      return;
    }

    const statusText = nb.management_connected ? 'Connected' : 'Disconnected';
    const statusClass = nb.management_connected ? 'healthy' : 'error';

    const children = [
      createInfoRow('Status', statusText, `status-${statusClass}`),
      createInfoRow('VPN IP', nb.vpn_ip),
      createInfoRow('Version', nb.version),
    ];

    if (nb.peers && nb.peers.length > 0) {
      children.push(createInfoRow('Peers', String(nb.peers.length)));
    }

    safeReplaceChildren(container, ...children);
  }

  function renderAdGuardWidget(container, ag) {
    if (!ag) {
      safeReplaceChildren(container, createElement('div', { class: 'widget-error', text: 'AdGuard not configured' }));
      return;
    }

    if (!ag.running) {
      safeReplaceChildren(container, createElement('div', { class: 'widget-error', text: 'AdGuard not running' }));
      return;
    }

    const protectionText = ag.protection_enabled ? 'Enabled' : 'Disabled';
    const protectionClass = ag.protection_enabled ? 'healthy' : 'warning';

    safeReplaceChildren(container,
      createInfoRow('Protection', protectionText, `status-${protectionClass}`),
      createInfoRow('DNS Queries', ag.dns_queries?.toLocaleString() ?? '0'),
      createInfoRow('Blocked', ag.blocked_queries?.toLocaleString() ?? '0'),
      createInfoRow('Avg Time', `${(ag.avg_processing_time ?? 0).toFixed(3)}ms`),
      createInfoRow('Version', ag.version)
    );
  }

  function renderRouterWidget(container, router) {
    if (!router) {
      safeReplaceChildren(container, createElement('div', { class: 'widget-error', text: 'Router not configured' }));
      return;
    }

    const statusText = router.reachable ? 'Reachable' : 'Unreachable';
    const statusClass = router.reachable ? 'healthy' : 'danger';

    safeReplaceChildren(container,
      createInfoRow('Status', statusText, `status-${statusClass}`),
      createInfoRow('IP', router.ip),
      createInfoRow('Detected IP', router.detected_ip),
      createInfoRow('Latency', `${router.latency_ms ?? '?'}ms`),
      createInfoRow('Availability', `${router.availability ?? '?'}%`),
      createInfoRow('Method', router.monitor_method)
    );
  }

  function renderHestoriaWidget(container, hestoria) {
    if (!hestoria) {
      safeReplaceChildren(container, createElement('div', { class: 'widget-error', text: 'Hestoria not configured' }));
      return;
    }

    const statusText = hestoria.healthy ? 'Healthy' : 'Unhealthy';
    const statusClass = hestoria.healthy ? 'healthy' : 'danger';

    safeReplaceChildren(container,
      createInfoRow('Status', statusText, `status-${statusClass}`),
      createInfoRow('Version', hestoria.version)
    );
  }

  // ============================================================================
  // MAIN RENDER FUNCTIONS
  // ============================================================================

  function updateStatusGrid(status, discovery, services) {
    const { statusGrid } = elements;
    if (!statusGrid) return;

    const timestamp = status?.timestamp ? formatTime(status.timestamp) : 'Unknown';
    const gridLabel = statusGrid.querySelector('#statusGridLabel');
    if (gridLabel) gridLabel.textContent = `Service status overview • Updated ${timestamp}`;

    // Build status cards
    const cards = [];

    // System card
    const systemCard = createElement('article', { class: 'status-card' });
    const systemHeader = createElement('header');
    const systemTitle = createElement('h3');
    systemTitle.appendChild(createElement('span', { class: 'icon', text: '🖥️' }));
    systemTitle.appendChild(document.createTextNode(' System'));
    systemHeader.appendChild(systemTitle);
    systemCard.appendChild(systemHeader);
    const systemContent = createElement('div', { class: 'detail-grid' });
    renderSystemWidget(systemContent, status?.system);
    systemCard.appendChild(systemContent);
    cards.push(systemCard);

    // Node card
    const nodeCard = createElement('article', { class: 'status-card' });
    const nodeHeader = createElement('header');
    const nodeTitle = createElement('h3');
    nodeTitle.appendChild(createElement('span', { class: 'icon', text: '🏠' }));
    nodeTitle.appendChild(document.createTextNode(' Node'));
    nodeHeader.appendChild(nodeTitle);
    nodeCard.appendChild(nodeHeader);
    const nodeContent = createElement('div', { class: 'detail-grid' });
    renderNodeWidget(nodeContent, status?.node);
    nodeCard.appendChild(nodeContent);
    cards.push(nodeCard);

    // NetBird card
    const nbCard = createElement('article', { class: 'status-card' });
    const nbHeader = createElement('header');
    const nbTitle = createElement('h3');
    nbTitle.appendChild(createElement('span', { class: 'icon', text: '🔗' }));
    nbTitle.appendChild(document.createTextNode(' NetBird'));
    nbHeader.appendChild(nbTitle);
    nbCard.appendChild(nbHeader);
    const nbContent = createElement('div', { class: 'detail-grid' });
    renderNetBirdWidget(nbContent, status?.netbird);
    nbCard.appendChild(nbContent);
    nbCard.dataset.widget = 'netbird';
    cards.push(nbCard);

    // AdGuard card
    const agCard = createElement('article', { class: 'status-card' });
    const agHeader = createElement('header');
    const agTitle = createElement('h3');
    agTitle.appendChild(createElement('span', { class: 'icon', text: '🛡️' }));
    agTitle.appendChild(document.createTextNode(' AdGuard'));
    agHeader.appendChild(agTitle);
    agCard.appendChild(agHeader);
    const agContent = createElement('div', { class: 'detail-grid' });
    renderAdGuardWidget(agContent, status?.adguard);
    agCard.appendChild(agContent);
    agCard.dataset.widget = 'adguard';
    cards.push(agCard);

    // Router card
    const routerCard = createElement('article', { class: 'status-card' });
    const routerHeader = createElement('header');
    const routerTitle = createElement('h3');
    routerTitle.appendChild(createElement('span', { class: 'icon', text: '🌐' }));
    routerTitle.appendChild(document.createTextNode(' Router'));
    routerHeader.appendChild(routerTitle);
    routerCard.appendChild(routerHeader);
    const routerContent = createElement('div', { class: 'detail-grid' });
    renderRouterWidget(routerContent, status?.router);
    routerCard.appendChild(routerContent);
    routerCard.dataset.widget = 'router';
    cards.push(routerCard);

    // Hestoria card
    const hestoriaCard = createElement('article', { class: 'status-card' });
    const hestoriaHeader = createElement('header');
    const hestoriaTitle = createElement('h3');
    hestoriaTitle.appendChild(createElement('span', { class: 'icon', text: '📦' }));
    hestoriaTitle.appendChild(document.createTextNode(' Hestoria'));
    hestoriaHeader.appendChild(hestoriaTitle);
    hestoriaCard.appendChild(hestoriaHeader);
    const hestoriaContent = createElement('div', { class: 'detail-grid' });
    renderHestoriaWidget(hestoriaContent, status?.hestoria);
    hestoriaCard.appendChild(hestoriaContent);
    hestoriaCard.dataset.widget = 'hestoria';
    cards.push(hestoriaCard);

    safeReplaceChildren(statusGrid, gridLabel, ...cards);
  }

  function updateRouterInfo(router) {
    const { routerInfo } = elements;
    if (!routerInfo) return;

    if (!router) {
      safeReplaceChildren(routerInfo, createElement('div', { class: 'widget-error', text: 'Router data unavailable' }));
      return;
    }

    const children = [
      createDetailCell('Display Name', router.display_name),
      createDetailCell('Configured IP', router.ip),
      createDetailCell('Detected IP', router.detected_ip),
      createDetailCell('Auto-detect', router.auto_detect ? 'Yes' : 'No'),
      createDetailCell('Override', router.override ? 'Yes' : 'No'),
      createDetailCell('Monitor Method', router.monitor_method),
      createDetailCell('Reachable', router.reachable ? 'Yes' : 'No'),
      createDetailCell('Latency', `${router.latency_ms ?? '?'}ms`),
      createDetailCell('Last Success', formatTime(router.last_success)),
      createDetailCell('Availability', `${router.availability ?? '?'}%`),
    ];

    safeReplaceChildren(routerInfo, ...children.flat());
  }

  function updateNetworkInfo(node, config) {
    const { networkInfo } = elements;
    if (!networkInfo) return;

    const discovery = config?.discovery || {};

    const children = [
      createDetailCell('Hostname', node?.hostname),
      createDetailCell('IP', node?.ip),
      createDetailCell('mDNS Enabled', discovery.mdns_enabled ? 'Yes' : 'No'),
      createDetailCell('mDNS Hostname', discovery.mdns_hostname),
      createDetailCell('LAN Interface', discovery.lan_interface),
    ];

    safeReplaceChildren(networkInfo, ...children.flat());
  }

  function updateDiscoveryInfo(discovery) {
    const { discoveryInfo } = elements;
    if (!discoveryInfo) return;

    if (!discovery?.services || discovery.services.length === 0) {
      safeReplaceChildren(discoveryInfo, createElement('div', { class: 'empty-state', text: 'No peers discovered' }));
      return;
    }

    const cards = [];

    // Self card
    if (discovery.self) {
      const self = discovery.self;
      const selfCard = createElement('article', { class: 'peer-card self' });
      const selfHeader = createElement('header');
      const selfTitle = createElement('h4');
      selfTitle.appendChild(createElement('span', { class: 'icon', text: '📍' }));
      selfTitle.appendChild(document.createTextNode(escapeHtml(self.name)));
      const selfBadge = createElement('span', { class: 'badge edge', text: 'This Node' });
      selfHeader.appendChild(selfTitle);
      selfHeader.appendChild(selfBadge);
      selfCard.appendChild(selfHeader);

      const selfInfo = createElement('dl', { class: 'peer-info' });
      const selfDetails = [
        createDetailCell('Type', self.node_type),
        createDetailCell('House', self.house_name),
        createDetailCell('Port', self.port),
        createDetailCell('Domain', self.custom_domain),
      ];
      safeReplaceChildren(selfInfo, ...selfDetails.flat());
      selfCard.appendChild(selfInfo);
      cards.push(selfCard);
    }

    // Peer cards
    for (const svc of discovery.services) {
      const peerCard = createElement('article', { class: 'peer-card' });
      const peerHeader = createElement('header');
      const peerTitle = createElement('h4');
      peerTitle.appendChild(document.createTextNode(escapeHtml(svc.name)));
      const peerBadge = createElement('span', {
        class: `badge ${escapeAttr(svc.node_type === 'edge' ? 'edge' : 'other')}`,
        text: escapeHtml(svc.node_type),
      });
      peerHeader.appendChild(peerTitle);
      peerHeader.appendChild(peerBadge);
      peerCard.appendChild(peerHeader);

      const peerInfo = createElement('dl', { class: 'peer-info' });
      const peerDetails = [
        createDetailCell('Hostname', svc.hostname),
        createDetailCell('House', svc.house_name),
        createDetailCell('Port', svc.port),
        createDetailCell('Domain', svc.custom_domain || '—'),
        createDetailCell('Last Seen', formatTime(svc.last_seen)),
      ];
      safeReplaceChildren(peerInfo, ...peerDetails.flat());
      peerCard.appendChild(peerInfo);
      cards.push(peerCard);
    }

    safeReplaceChildren(discoveryInfo, ...cards);
  }

  function updateAdGuardUpstreams(data) {
    const agCard = document.querySelector('[data-widget="adguard"]');
    if (!agCard) return;

    const container = agCard.querySelector('.detail-grid');
    if (!container) return;

    const upstreams = data?.upstreams || [];
    if (upstreams.length === 0) {
      safeReplaceChildren(container, createElement('div', { class: 'empty-state', text: 'No upstreams configured' }));
      return;
    }

    const list = createElement('div', { class: 'upstreams-list' });
    for (const upstream of upstreams) {
      const item = createElement('div', { class: 'upstream-item' });
      const address = createElement('span', { class: 'upstream-address', text: escapeHtml(upstream.address) });
      const enabled = createElement('span', {
        class: `upstream-enabled ${upstream.enabled ? 'enabled' : 'disabled'}`,
        text: upstream.enabled ? 'Enabled' : 'Disabled',
      });
      item.appendChild(address);
      item.appendChild(enabled);
      list.appendChild(item);
    }
    safeReplaceChildren(container, list);
  }

  function updateAdGuardSyncState(data) {
    const agCard = document.querySelector('[data-widget="adguard"]');
    if (!agCard) return;

    const container = agCard.querySelector('.detail-grid');
    if (!container) return;

    const syncState = data?.sync_state || 'unknown';
    const syncText = {
      synced: 'Synced',
      syncing: 'Syncing…',
      error: 'Sync Error',
      unknown: 'Unknown',
      'not-configured': 'Not Configured',
    }[syncState] || 'Unknown';

    const syncClass = {
      synced: 'synced',
      syncing: 'syncing',
      error: 'error',
      unknown: 'unknown',
      'not-configured': 'not-configured',
    }[syncState] || 'unknown';

    const indicator = createElement('span', { class: `sync-state ${escapeAttr(syncClass)}`, text: escapeHtml(syncText) });
    safeReplaceChildren(container, indicator);
  }

  function updateServicesNav(services) {
    const { servicesNav } = elements;
    if (!servicesNav) return;

    const visibleServices = (services || []).filter(s => s.visible);
    if (visibleServices.length === 0) {
      safeReplaceChildren(servicesNav, createElement('div', { class: 'empty-state', text: 'No services configured' }));
      return;
    }

    const links = [];
    for (const svc of visibleServices) {
      const link = createElement('a', {
        class: 'service-link',
        attrs: { href: safeUrl(svc.url), target: '_blank', rel: 'noopener noreferrer' },
      });

      const icon = createElement('span', { class: 'service-icon', text: escapeHtml(svc.icon || '🔗') });

      const info = createElement('div', { class: 'service-info' });
      const name = createElement('span', { class: 'service-name', text: escapeHtml(svc.name) });
      const desc = createElement('span', { class: 'service-desc', text: escapeHtml(svc.description) });
      info.appendChild(name);
      info.appendChild(desc);

      const statusClass = svc.healthy ? 'healthy' : svc.status === 'unhealthy' ? 'unhealthy' : 'unknown';
      const statusText = svc.healthy ? 'Healthy' : svc.status === 'unhealthy' ? 'Unhealthy' : 'Unknown';
      const status = createElement('span', { class: `service-status ${statusClass}`, text: escapeHtml(statusText) });

      link.appendChild(icon);
      link.appendChild(info);
      link.appendChild(status);
      links.push(link);
    }

    safeReplaceChildren(servicesNav, ...links);
  }

  function showWidgetError(widgetName, message) {
    const card = document.querySelector(`[data-widget="${widgetName}"]`);
    if (!card) return;

    const container = card.querySelector('.detail-grid');
    if (!container) return;

    const errorDiv = createElement('div', { class: 'widget-error', text: escapeHtml(message) });
    safeReplaceChildren(container, errorDiv);
  }

  function showWidgetStale(widgetName, message) {
    const card = document.querySelector(`[data-widget="${widgetName}"]`);
    if (!card) return;

    const container = card.querySelector('.detail-grid');
    if (!container) return;

    const staleDiv = createElement('div', { class: 'widget-stale', text: escapeHtml(message) });
    safeReplaceChildren(container, staleDiv);
  }

  // ============================================================================
  // API FETCHING
  // ============================================================================

  async function fetchJSON(path) {
    const res = await fetch(`${API_BASE}${path}`, {
      headers: { 'Accept': 'application/json' },
      cache: 'no-store',
    });
    if (!res.ok) {
      throw new Error(`HTTP ${res.status}: ${res.statusText}`);
    }
    return res.json();
  }

  async function refreshAll() {
    if (state.isRefreshing) return;
    state.isRefreshing = true;
    setRefreshing(true);

    try {
      const [status, discovery, config, services, router, agUpstreams, agSync] = await Promise.allSettled([
        fetchJSON('/status'),
        fetchJSON('/discovery'),
        fetchJSON('/config'),
        fetchJSON('/services'),
        fetchJSON('/router'),
        fetchJSON('/adguard/upstreams'),
        fetchJSON('/adguard/sync'),
      ]);

      // Handle each result
      if (status.status === 'fulfilled') {
        updateStatusGrid(status.value, discovery.status === 'fulfilled' ? discovery.value : null, services.status === 'fulfilled' ? services.value : []);
      } else {
        console.error('Status fetch failed:', status.reason);
      }

      if (router.status === 'fulfilled') {
        updateRouterInfo(router.value);
      } else {
        console.error('Router fetch failed:', router.reason);
        updateRouterInfo(null);
      }

      if (config.status === 'fulfilled') {
        updateNetworkInfo(status.status === 'fulfilled' ? status.value?.node : null, config.value);
      } else {
        console.error('Config fetch failed:', config.reason);
      }

      if (discovery.status === 'fulfilled') {
        updateDiscoveryInfo(discovery.value);
      } else {
        console.error('Discovery fetch failed:', discovery.reason);
        updateDiscoveryInfo({ services: [] });
      }

      if (services.status === 'fulfilled') {
        updateServicesNav(services.value);
      } else {
        console.error('Services fetch failed:', services.reason);
        updateServicesNav([]);
      }

      if (agUpstreams.status === 'fulfilled') {
        updateAdGuardUpstreams(agUpstreams.value);
      }

      if (agSync.status === 'fulfilled') {
        updateAdGuardSyncState(agSync.value);
      }

      state.lastFetchTime = new Date().toISOString();
      updateTimestamp();
    } catch (err) {
      console.error('Refresh failed:', err);
    } finally {
      state.isRefreshing = false;
      setRefreshing(false);
    }
  }

  function setRefreshing(refreshing) {
    const { refreshBtn, refreshBtn2 } = elements;
    if (refreshBtn) {
      refreshBtn.disabled = refreshing;
      refreshBtn.textContent = refreshing ? 'Refreshing…' : 'Refresh';
      refreshBtn.setAttribute('aria-busy', String(refreshing));
      refreshBtn.classList.toggle('loading', refreshing);
    }
    if (refreshBtn2) {
      refreshBtn2.disabled = refreshing;
      refreshBtn2.textContent = refreshing ? 'Refreshing…' : 'Refresh All';
    }
  }

  function updateTimestamp() {
    const gridLabel = document.getElementById('statusGridLabel');
    if (gridLabel && state.lastFetchTime) {
      gridLabel.textContent = `Service status overview • Updated ${formatTime(state.lastFetchTime)}`;
    }
  }

  // ============================================================================
  // INITIALIZATION
  // ============================================================================

  function init() {
    cacheElements();
    initTheme();

    // Event listeners
    elements.refreshBtn?.addEventListener('click', refreshAll);
    elements.refreshBtn2?.addEventListener('click', refreshAll);
    elements.themeToggle?.addEventListener('click', toggleTheme);

    // Keyboard support for theme toggle
    elements.themeToggle?.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' || e.key === ' ') {
        e.preventDefault();
        toggleTheme();
      }
    });

    // Initial load
    refreshAll();

    // Auto-refresh every 30 seconds
    state.refreshInterval = setInterval(refreshAll, 30000);

    // Handle visibility change - refresh when tab becomes visible
    document.addEventListener('visibilitychange', () => {
      if (!document.hidden) {
        refreshAll();
      }
    });
  }

  // Expose for testing
  window.createInfoRow = createInfoRow;
  window.createStatusIndicator = createStatusIndicator;
  window.createElement = createElement;
  window.escapeHtml = escapeHtml;
  window.escapeAttr = escapeAttr;
  window.safeUrl = safeUrl;
  window.updateRouterInfo = updateRouterInfo;
  window.updateNetworkInfo = updateNetworkInfo;
  window.updateDiscoveryInfo = updateDiscoveryInfo;
  window.updateStatusGrid = updateStatusGrid;
  window.updateAdGuardUpstreams = updateAdGuardUpstreams;
  window.updateAdGuardSyncState = updateAdGuardSyncState;
  window.updateServicesNav = updateServicesNav;
  window.showWidgetError = showWidgetError;
  window.showWidgetStale = showWidgetStale;
  window.refreshAll = refreshAll;

  // Start when DOM is ready
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();