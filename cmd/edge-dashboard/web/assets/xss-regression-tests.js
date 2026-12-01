// XSS Regression Tests for Edge Dashboard
// Run with: node xss-regression-tests.js

const { JSDOM } = require('jsdom');
const fs = require('fs');
const path = require('path');

// Polyfills for JSDOM
global.TextEncoder = global.TextEncoder || require('util').TextEncoder;
global.TextDecoder = global.TextDecoder || require('util').TextDecoder;
global.ReadableStream = global.ReadableStream || require('stream/web').ReadableStream;
global.WritableStream = global.WritableStream || require('stream/web').WritableStream;
global.TransformStream = global.TransformStream || require('stream/web').TransformStream;

// Malicious payload fixtures covering XSS vectors
const MALICIOUS_PAYLOADS = {
  // Basic script injection
  scriptTag: '<script>alert("xss")</script>',
  scriptTagUpper: '<SCRIPT>alert("xss")</SCRIPT>',
  scriptTagEncoded: '<script>eval(atob("YWxlcnQoInhzcyIp"))</script>',

  // Event handler injection
  onerror: '<img src=x onerror=alert("xss")>',
  onload: '<svg onload=alert("xss")>',
  onclick: '<div onclick=alert("xss")>click me</div>',
  onmouseover: '<span onmouseover=alert("xss")>hover</span>',

  // JavaScript: URLs
  javascriptHref: 'javascript:alert("xss")',
  javascriptHrefEncoded: 'javascript:eval(atob("YWxlcnQoInhzcyIp"))',
  javascriptUpper: 'JAVASCRIPT:alert("xss")',

  // Data URLs with script
  dataUrlHtml: 'data:text/html,<script>alert("xss")</script>',
  dataUrlSvg: 'data:image/svg+xml,<svg onload=alert("xss")></svg>',

  // Attribute breaking
  quoteBreak: '"><script>alert("xss")</script>"',
  singleQuoteBreak: "'><script>alert('xss')</script>'",
  backtickBreak: '`><script>alert("xss")</script>`',

  // Encoded payloads
  htmlEncoded: '<script>alert("xss")</script>',
  unicodeEncoded: '\u003cscript\u003ealert(\u0022xss\u0022)\u003c/script\u003e',
  hexEncoded: '&#x3C;script&#x3E;alert(&#x22;xss&#x22;)&#x3C;/script&#x3E;',
  decimalEncoded: '&#60;script&#62;alert(&#34;xss&#34;)&#60;/script&#62;',

  // CSS-based XSS (expression, url, @import)
  cssExpression: 'expression(alert("xss"))',
  cssUrl: 'url(javascript:alert("xss"))',
  cssImport: '@import url("javascript:alert(\\"xss\\")")',

  // SVG-based
  svgScript: '<svg><script>alert("xss")</script></svg>',
  svgOnload: '<svg onload=alert("xss")>',

  // Template literal injection
  templateInjection: '${alert("xss")}',
  templateInjectionBacktick: '`${alert("xss")}`',

  // DOM clobbering
  domClobberName: '<form id="test"><input name="test"></form>',
  domClobberId: '<div id="test"></div>',

  // Mutation XSS (mXSS)
  mxssNested: '<svg><a><svg><script>alert("xss")</script></svg></a></svg>',
  mxssMathml: '<math><mtext><script>alert("xss")</script></mtext></math>',

  // Long payload (buffer/performance)
  longPayload: 'x'.repeat(10000) + '<script>alert("xss")</script>',

  // Null bytes and control chars
  nullByte: '<script\x00>alert("xss")</script>',
  tabInTag: '<script\t>alert("xss")</script>',
  newlineInTag: '<script\n>alert("xss")</script>',

  // Polyglot payloads
  polyglot: 'jaVasCript:/*-/*`/*\\`/*\'/*"/**/(/* */oNcliCk=alert() )//%0D%0A%0D%0A//</stYle/</titLe/</teXtarEa/</scRipt/--!>\\x3csVg/<sVg/oNloAd=alert()//>\\x3e',
};

// Helper to check for executable HTML in innerHTML
// Only flags UNESCAPED executable content (actual tags/attributes, not escaped text)
function hasExecutableHtml(html) {
  // Check for unescaped script tags (actual <script not <script)
  if (/<script\b/i.test(html)) return true;
  // Check for unescaped event handler attributes in actual tag context
  // Must be between <tag and > (not in text content which uses < >)
  if (/<[^>]*\bon\w+\s*=/i.test(html)) return true;
  // Check for javascript: URLs in actual href/src attributes
  if (/href\s*=\s*["']\s*javascript\s*:/i.test(html)) return true;
  if (/src\s*=\s*["']\s*javascript\s*:/i.test(html)) return true;
  // Check for data: URLs with script content in actual attributes
  if (/href\s*=\s*["']\s*data\s*:\s*text\/html/i.test(html)) return true;
  if (/src\s*=\s*["']\s*data\s*:\s*image\/svg\+xml/i.test(html)) return true;
  // Check for unescaped executable tags with event handlers
  if (/<(img|svg|iframe|object|embed|video|audio)\b[^>]*\bon\w+/i.test(html)) return true;
  return false;
}

// Helper to check for executable URLs in href/src attributes
function hasExecutableUrl(element, attr) {
  const value = element.getAttribute(attr);
  if (!value) return false;
  // Check for javascript: or data: URLs
  if (/^\s*javascript\s*:/i.test(value)) return true;
  if (/^\s*data\s*:\s*text\/html/i.test(value)) return true;
  if (/^\s*data\s*:\s*image\/svg\+xml/i.test(value)) return true;
  return false;
}

// Helper to create a DOM with the dashboard HTML
function createDashboardDOM() {
  const html = `<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>Test</title>
</head>
<body>
  <div class="container">
    <header>
      <h1>Test Dashboard</h1>
      <button id="themeToggle" class="theme-toggle" aria-label="Toggle dark mode" aria-pressed="false"></button>
    </header>
    <main id="main">
      <div class="controls" role="toolbar"><button id="refreshBtn2" type="button">Refresh All</button></div>
      <section class="status-grid" id="statusGrid" role="region"><div id="statusGridLabel" class="hidden">Service status overview</div></section>
      <section class="detail-section" id="routerSection"><h2 id="routerTitle">Router</h2><div class="detail-grid" id="routerInfo"></div></section>
      <section class="detail-section" id="networkSection"><h2 id="networkTitle">Network</h2><div class="detail-grid" id="networkInfo"></div></section>
      <section class="detail-section" id="discoverySection"><h2 id="discoveryTitle">Discovered Peers</h2><div id="discoveryInfo" class="detail-grid"></div></section>
      <section class="detail-section" id="servicesSection"><h2 id="servicesTitle">Family Services</h2><div class="services-nav" id="servicesNav" role="navigation"></div></section>
    </main>
  </div>
</body>
</html>`;

  return new JSDOM(html, {
    url: 'http://localhost:8080/',
    pretendToBeVisual: true,
    runScripts: 'outside-only',
  });
}

// Load the app.js module for testing
function loadAppModule(dom) {
  const appCode = fs.readFileSync(path.join(__dirname, 'app.js'), 'utf8');
  // Apply polyfills to the JSDOM window BEFORE executing app.js
  dom.window.matchMedia = dom.window.matchMedia || function(query) {
    return {
      matches: false,
      media: query,
      onchange: null,
      addListener: function() {},
      removeListener: function() {},
      addEventListener: function() {},
      removeEventListener: function() {},
      dispatchEvent: function() { return true; },
    };
  };
  // Execute the IIFE in the JSDOM context
  dom.window.eval(appCode);
  return dom.window;
}

let dom;
let window;
let document;
let passCount = 0;
let failCount = 0;

function assert(condition, message) {
  if (condition) {
    console.log(`  ✓ ${message}`);
    passCount++;
  } else {
    console.log(`  ✗ ${message}`);
    failCount++;
  }
}

function assertNoExecutableHtml(html, message) {
  assert(!hasExecutableHtml(html), message);
}

function assertTextContains(element, needle, message) {
  assert(element.textContent.includes(needle), message);
}

function runTests() {
  console.log('\n=== XSS Regression Tests ===\n');

  try {
    dom = createDashboardDOM();
    window = loadAppModule(dom);
    document = window.document;
  } catch (e) {
    console.error('Failed to initialize:', e);
    process.exit(1);
  }

  // Test createInfoRow - label/value escaping
  console.log('Testing createInfoRow (label/value escaping):');
  try {
    const row = window.createInfoRow('Test Label', MALICIOUS_PAYLOADS.scriptTag);
    assertNoExecutableHtml(row.innerHTML, 'should escape script tags in value');
    assertTextContains(row, 'alert("xss")', 'should render script tag as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const row = window.createInfoRow('Test', MALICIOUS_PAYLOADS.onerror);
    assertNoExecutableHtml(row.innerHTML, 'should escape event handlers in value');
    assertTextContains(row, 'onerror', 'should render event handler as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const row = window.createInfoRow('URL', MALICIOUS_PAYLOADS.javascriptHref);
    assertNoExecutableHtml(row.innerHTML, 'should escape javascript: URLs in value');
    assertTextContains(row, 'javascript:alert', 'should render javascript: URL as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const row = window.createInfoRow('Test', MALICIOUS_PAYLOADS.quoteBreak);
    assertNoExecutableHtml(row.innerHTML, 'should escape attribute-breaking quotes in value');
    assertTextContains(row, '"><script>', 'should render quotes as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const row = window.createInfoRow('Test', MALICIOUS_PAYLOADS.unicodeEncoded);
    assertTextContains(row, 'alert("xss")', 'should handle unicode encoded payloads');
    assertNoExecutableHtml(row.innerHTML, 'should not have executable unicode payload');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const row = window.createInfoRow('Test', MALICIOUS_PAYLOADS.longPayload);
    assert(row.textContent.length > 1000, 'should handle long payloads without DoS');
    assertNoExecutableHtml(row.innerHTML, 'should not have executable long payload');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  // Test updateRouterInfo - router data escaping
  console.log('\nTesting updateRouterInfo (router data escaping):');
  try {
    const router = {
      display_name: MALICIOUS_PAYLOADS.scriptTag,
      ip: '192.168.1.1',
      detected_ip: '192.168.1.1',
      auto_detect: true,
      override: false,
      monitor_method: 'icmp',
      reachable: true,
      latency_ms: 5,
      last_success: new Date().toISOString(),
      availability: 99.9,
    };
    window.updateRouterInfo(router);
    const container = document.getElementById('routerInfo');
    assertNoExecutableHtml(container.innerHTML, 'should escape malicious display_name');
    assertTextContains(container, 'alert("xss")', 'should render display_name as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const router = {
      display_name: 'Router',
      ip: '192.168.1.1',
      detected_ip: MALICIOUS_PAYLOADS.javascriptHref,
      auto_detect: true,
      override: false,
      monitor_method: 'icmp',
      reachable: true,
      latency_ms: 5,
      last_success: new Date().toISOString(),
      availability: 99.9,
    };
    window.updateRouterInfo(router);
    const container = document.getElementById('routerInfo');
    assertNoExecutableHtml(container.innerHTML, 'should escape malicious detected_ip');
    assertTextContains(container, 'javascript:alert', 'should render detected_ip as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const router = {
      display_name: 'Router',
      ip: '192.168.1.1',
      detected_ip: '192.168.1.1',
      auto_detect: true,
      override: false,
      monitor_method: MALICIOUS_PAYLOADS.onerror,
      reachable: true,
      latency_ms: 5,
      last_success: new Date().toISOString(),
      availability: 99.9,
    };
    window.updateRouterInfo(router);
    const container = document.getElementById('routerInfo');
    assertNoExecutableHtml(container.innerHTML, 'should escape malicious monitor_method');
    assertTextContains(container, 'onerror', 'should render monitor_method as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  // Test updateNetworkInfo - network data escaping
  console.log('\nTesting updateNetworkInfo (network data escaping):');
  try {
    const node = { hostname: MALICIOUS_PAYLOADS.scriptTag, ip: '192.168.1.1' };
    const config = { discovery: { mdns_enabled: true, mdns_hostname: 'test', lan_interface: 'eth0' } };
    window.updateNetworkInfo(node, config);
    const container = document.getElementById('networkInfo');
    assertNoExecutableHtml(container.innerHTML, 'should escape malicious hostname');
    assertTextContains(container, 'alert("xss")', 'should render hostname as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const node = { hostname: 'test', ip: '192.168.1.1' };
    const config = { discovery: { mdns_enabled: true, mdns_hostname: MALICIOUS_PAYLOADS.onerror, lan_interface: 'eth0' } };
    window.updateNetworkInfo(node, config);
    const container = document.getElementById('networkInfo');
    assertNoExecutableHtml(container.innerHTML, 'should escape malicious mdns_hostname');
    assertTextContains(container, 'onerror', 'should render mdns_hostname as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  // Test updateDiscoveryInfo - discovered peer data escaping
  console.log('\nTesting updateDiscoveryInfo (discovered peer data escaping):');
  try {
    const discovery = {
      services: [{
        name: MALICIOUS_PAYLOADS.scriptTag,
        node_type: 'edge',
        hostname: 'host.local',
        house_name: 'House',
        port: 8080,
        last_seen: new Date().toISOString(),
      }],
      self: null
    };
    window.updateDiscoveryInfo(discovery);
    const container = document.getElementById('discoveryInfo');
    assertNoExecutableHtml(container.innerHTML, 'should escape malicious peer name');
    assertTextContains(container, 'alert("xss")', 'should render peer name as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const discovery = {
      services: [{
        name: 'Peer',
        node_type: 'edge',
        hostname: MALICIOUS_PAYLOADS.javascriptHref,
        house_name: 'House',
        port: 8080,
        last_seen: new Date().toISOString(),
      }],
      self: null
    };
    window.updateDiscoveryInfo(discovery);
    const container = document.getElementById('discoveryInfo');
    assertNoExecutableHtml(container.innerHTML, 'should escape malicious peer hostname');
    assertTextContains(container, 'javascript:alert', 'should render peer hostname as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const discovery = {
      services: [{
        name: 'Peer',
        node_type: 'edge',
        hostname: 'host.local',
        house_name: 'House',
        port: 8080,
        custom_domain: MALICIOUS_PAYLOADS.onerror,
        last_seen: new Date().toISOString(),
      }],
      self: null
    };
    window.updateDiscoveryInfo(discovery);
    const container = document.getElementById('discoveryInfo');
    assertNoExecutableHtml(container.innerHTML, 'should escape malicious custom_domain');
    assertTextContains(container, 'onerror', 'should render custom_domain as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const discovery = {
      services: [{ name: 'Peer', node_type: 'edge', hostname: 'host.local', house_name: 'House', port: 8080, last_seen: new Date().toISOString() }],
      self: {
        name: MALICIOUS_PAYLOADS.scriptTag,
        node_type: 'edge',
        house_name: 'House',
        port: 8080,
        custom_domain: 'test.local',
      }
    };
    window.updateDiscoveryInfo(discovery);
    const container = document.getElementById('discoveryInfo');
    assertNoExecutableHtml(container.innerHTML, 'should escape malicious self data');
    assertTextContains(container, 'alert("xss")', 'should render self name as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  // Test updateStatusGrid - status card data escaping
  console.log('\nTesting updateStatusGrid (status card data escaping):');
  try {
    const status = {
      timestamp: new Date().toISOString(),
      node: { hostname: MALICIOUS_PAYLOADS.scriptTag, house_name: 'House' },
      system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
      netbird: null,
      adguard: null,
      router: null,
      hestoria: null,
    };
    const discovery = { services: [], timestamp: new Date().toISOString() };
    const services = [];
    window.updateStatusGrid(status, discovery, services);
    const grid = document.getElementById('statusGrid');
    assertNoExecutableHtml(grid.innerHTML, 'should escape malicious system data in status grid');
    assertTextContains(grid, 'alert("xss")', 'should render hostname as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const status = {
      timestamp: new Date().toISOString(),
      node: { hostname: 'test', house_name: 'House' },
      system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
      netbird: {
        management_connected: true,
        vpn_ip: MALICIOUS_PAYLOADS.scriptTag,
        peers: [],
        version: MALICIOUS_PAYLOADS.onerror,
      },
      adguard: null,
      router: null,
      hestoria: null,
    };
    const discovery = { services: [], timestamp: new Date().toISOString() };
    const services = [];
    window.updateStatusGrid(status, discovery, services);
    const grid = document.getElementById('statusGrid');
    const netbirdCard = Array.from(grid.querySelectorAll('article')).find(a =>
      a.querySelector('h3')?.textContent?.includes('NetBird')
    );
    assertNoExecutableHtml(netbirdCard.innerHTML, 'should escape malicious NetBird data');
    assertTextContains(netbirdCard, 'alert("xss")', 'should render NetBird VPN IP as text');
    assertTextContains(netbirdCard, 'onerror', 'should render NetBird version as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const status = {
      timestamp: new Date().toISOString(),
      node: { hostname: 'test', house_name: 'House' },
      system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
      netbird: null,
      adguard: {
        running: true,
        protection_enabled: true,
        dns_queries: 1000,
        blocked_queries: 100,
        avg_processing_time: 0.001,
        version: MALICIOUS_PAYLOADS.onerror,
      },
      router: null,
      hestoria: null,
    };
    const discovery = { services: [], timestamp: new Date().toISOString() };
    const services = [];
    window.updateStatusGrid(status, discovery, services);
    const grid = document.getElementById('statusGrid');
    assertNoExecutableHtml(grid.innerHTML, 'should escape malicious AdGuard version');
    assertTextContains(grid, 'onerror', 'should render AdGuard version as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const status = {
      timestamp: new Date().toISOString(),
      node: { hostname: 'test', house_name: 'House' },
      system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
      netbird: null,
      adguard: null,
      router: {
        ip: MALICIOUS_PAYLOADS.javascriptHref,
        detected_ip: '192.168.1.1',
        reachable: true,
        latency_ms: 5,
        availability: 99.9,
        monitor_method: 'icmp',
      },
      hestoria: null,
    };
    const discovery = { services: [], timestamp: new Date().toISOString() };
    const services = [];
    window.updateStatusGrid(status, discovery, services);
    const grid = document.getElementById('statusGrid');
    assertNoExecutableHtml(grid.innerHTML, 'should escape malicious router IP');
    assertTextContains(grid, 'javascript:alert', 'should render router IP as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const status = {
      timestamp: new Date().toISOString(),
      node: { hostname: 'test', house_name: 'House' },
      system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
      netbird: null,
      adguard: null,
      router: null,
      hestoria: {
        healthy: true,
        version: MALICIOUS_PAYLOADS.scriptTag,
        services: [],
      },
    };
    const discovery = { services: [], timestamp: new Date().toISOString() };
    const services = [];
    window.updateStatusGrid(status, discovery, services);
    const grid = document.getElementById('statusGrid');
    assertNoExecutableHtml(grid.innerHTML, 'should escape malicious Hestoria version');
    assertTextContains(grid, 'alert("xss")', 'should render Hestoria version as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  // Test updateAdGuardUpstreams - upstream data escaping
  console.log('\nTesting updateAdGuardUpstreams (upstream data escaping):');
  try {
    // First populate status grid so AdGuard card exists
    const status = {
      timestamp: new Date().toISOString(),
      node: { hostname: 'test', house_name: 'House' },
      system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
      adguard: { running: true, protection_enabled: true },
    };
    window.updateStatusGrid(status, { services: [] }, []);

    const upstreamsData = {
      upstreams: [{
        address: MALICIOUS_PAYLOADS.scriptTag,
        enabled: true,
      }]
    };
    window.updateAdGuardUpstreams(upstreamsData);
    const grid = document.getElementById('statusGrid');
    const agCard = Array.from(grid.querySelectorAll('article')).find(a =>
      a.querySelector('h3')?.textContent?.includes('AdGuard')
    );
    assertNoExecutableHtml(agCard.innerHTML, 'should escape malicious upstream address');
    assertTextContains(agCard, 'alert("xss")', 'should render upstream address as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  // Test updateAdGuardSyncState - sync state escaping
  console.log('\nTesting updateAdGuardSyncState (sync state escaping):');
  try {
    const status = {
      timestamp: new Date().toISOString(),
      node: { hostname: 'test', house_name: 'House' },
      system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
      adguard: { running: true, protection_enabled: true },
    };
    window.updateStatusGrid(status, { services: [] }, []);

    // Invalid sync_state falls back to 'Unknown' - verify no XSS
    const syncData = { sync_state: MALICIOUS_PAYLOADS.scriptTag };
    window.updateAdGuardSyncState(syncData);
    const grid = document.getElementById('statusGrid');
    const agCard = Array.from(grid.querySelectorAll('article')).find(a =>
      a.querySelector('h3')?.textContent?.includes('AdGuard')
    );
    assertNoExecutableHtml(agCard.innerHTML, 'should not execute malicious sync_state (falls back to Unknown)');
    assertTextContains(agCard, 'Unknown', 'should render fallback text for invalid sync_state');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const status = {
      timestamp: new Date().toISOString(),
      node: { hostname: 'test', house_name: 'House' },
      system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
      adguard: { running: true, protection_enabled: true },
    };
    window.updateStatusGrid(status, { services: [] }, []);

    // Valid sync_state with malicious version field (if version were used)
    // Actually version is not used in sync state, but let's test the AdGuard version field
    const syncData = { sync_state: 'synced' };
    window.updateAdGuardSyncState(syncData);
    const grid = document.getElementById('statusGrid');
    const agCard = Array.from(grid.querySelectorAll('article')).find(a =>
      a.querySelector('h3')?.textContent?.includes('AdGuard')
    );
    assertNoExecutableHtml(agCard.innerHTML, 'should escape valid sync_state');
    assertTextContains(agCard, 'Synced', 'should render mapped sync text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  // Test updateServicesNav - service data escaping
  console.log('\nTesting updateServicesNav (service data escaping):');
  try {
    const services = [{
      name: MALICIOUS_PAYLOADS.scriptTag,
      description: 'Test',
      icon: '🔗',
      url: 'http://example.com',
      local_url: 'http://local',
      vpn_url: '',
      public_url: '',
      health_check: '',
      order: 0,
      visible: true,
      healthy: true,
      status: 'running',
    }];
    window.updateServicesNav(services);
    const nav = document.getElementById('servicesNav');
    assertNoExecutableHtml(nav.innerHTML, 'should escape malicious service name');
    assertTextContains(nav, 'alert("xss")', 'should render service name as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const services = [{
      name: 'Test',
      description: MALICIOUS_PAYLOADS.onerror,
      icon: '🔗',
      url: 'http://example.com',
      local_url: 'http://local',
      vpn_url: '',
      public_url: '',
      health_check: '',
      order: 0,
      visible: true,
      healthy: true,
      status: 'running',
    }];
    window.updateServicesNav(services);
    const nav = document.getElementById('servicesNav');
    assertNoExecutableHtml(nav.innerHTML, 'should escape malicious service description');
    assertTextContains(nav, 'onerror', 'should render service description as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const services = [{
      name: 'Test',
      description: 'Test',
      icon: '🔗',
      url: MALICIOUS_PAYLOADS.javascriptHref,
      local_url: 'http://local',
      vpn_url: '',
      public_url: '',
      health_check: '',
      order: 0,
      visible: true,
      healthy: true,
      status: 'running',
    }];
    window.updateServicesNav(services);
    const nav = document.getElementById('servicesNav');
    const link = nav.querySelector('a');
    assert(!hasExecutableUrl(link, 'href'), 'should escape malicious service URL');
    assert(link.getAttribute('href') === '#', 'should fall back to safe URL');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    const services = [{
      name: 'Test',
      description: 'Test',
      icon: MALICIOUS_PAYLOADS.scriptTag,
      url: 'http://example.com',
      local_url: 'http://local',
      vpn_url: '',
      public_url: '',
      health_check: '',
      order: 0,
      visible: true,
      healthy: true,
      status: 'running',
    }];
    window.updateServicesNav(services);
    const nav = document.getElementById('servicesNav');
    assertNoExecutableHtml(nav.innerHTML, 'should escape malicious service icon');
    assertTextContains(nav, 'alert("xss")', 'should render service icon as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  // Test showWidgetError - error message escaping
  console.log('\nTesting showWidgetError (error message escaping):');
  try {
    const status = {
      timestamp: new Date().toISOString(),
      node: { hostname: 'test', house_name: 'House' },
      system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
      adguard: { running: true, protection_enabled: true },
    };
    window.updateStatusGrid(status, { services: [] }, []);

    window.showWidgetError('adguard', MALICIOUS_PAYLOADS.scriptTag);
    const grid = document.getElementById('statusGrid');
    const card = Array.from(grid.querySelectorAll('article')).find(a =>
      a.querySelector('h3')?.textContent?.includes('AdGuard')
    );
    const errorDiv = card.querySelector('.widget-error');
    assertNoExecutableHtml(errorDiv.innerHTML, 'should escape malicious error message');
    assertTextContains(errorDiv, 'alert("xss")', 'should render error message as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  // Test showWidgetStale - stale message escaping
  console.log('\nTesting showWidgetStale (stale message escaping):');
  try {
    const status = {
      timestamp: new Date().toISOString(),
      node: { hostname: 'test', house_name: 'House' },
      system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
      adguard: { running: true, protection_enabled: true },
    };
    window.updateStatusGrid(status, { services: [] }, []);

    window.showWidgetStale('adguard', MALICIOUS_PAYLOADS.onerror);
    const grid = document.getElementById('statusGrid');
    const card = Array.from(grid.querySelectorAll('article')).find(a =>
      a.querySelector('h3')?.textContent?.includes('AdGuard')
    );
    const staleDiv = card.querySelector('.widget-stale');
    assertNoExecutableHtml(staleDiv.innerHTML, 'should escape malicious stale message');
    assertTextContains(staleDiv, 'onerror', 'should render stale message as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  // Test createStatusIndicator - status text escaping
  console.log('\nTesting createStatusIndicator (status text escaping):');
  try {
    const el = window.createStatusIndicator('healthy', MALICIOUS_PAYLOADS.scriptTag);
    assertNoExecutableHtml(el.innerHTML, 'should escape malicious status text');
    assertTextContains(el, 'alert("xss")', 'should render status text as text');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  // Test escapeHtml, escapeAttr, safeUrl utilities
  console.log('\nTesting escape utilities:');
  try {
    assert(window.escapeHtml('<script>') === '<script>', 'escapeHtml should escape < and >');
    assert(window.escapeHtml('"') === '"', 'escapeHtml should escape double quotes');
    assert(window.escapeHtml("'") === '&#039;', 'escapeHtml should escape single quotes');
    assert(window.escapeHtml('&') === '&', 'escapeHtml should escape ampersand');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    assert(window.escapeAttr('<script>') === '<script>', 'escapeAttr should escape < and >');
    assert(window.escapeAttr('"') === '"', 'escapeAttr should escape double quotes');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  try {
    assert(window.safeUrl('http://example.com') === 'http://example.com/', 'safeUrl should allow http');
    assert(window.safeUrl('https://example.com') === 'https://example.com/', 'safeUrl should allow https');
    assert(window.safeUrl('javascript:alert(1)') === '#', 'safeUrl should block javascript:');
    assert(window.safeUrl('data:text/html,<script>') === '#', 'safeUrl should block data:');
    assert(window.safeUrl('mailto:test@example.com') === 'mailto:test@example.com', 'safeUrl should allow mailto:');
    assert(window.safeUrl('tel:+1234567890') === 'tel:+1234567890', 'safeUrl should allow tel:');
    assert(window.safeUrl('') === '#', 'safeUrl should return # for empty');
  } catch (e) {
    console.log(`  ✗ Error: ${e.message}`);
    failCount++;
  }

  // Cleanup
  dom.window.close();

  // Summary
  console.log('\n=== Test Summary ===');
  console.log(`Passed: ${passCount}`);
  console.log(`Failed: ${failCount}`);
  console.log(`Total:  ${passCount + failCount}`);

  if (failCount > 0) {
    process.exit(1);
  }
}

runTests();