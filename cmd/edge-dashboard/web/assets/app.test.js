// XSS Regression Tests for Edge Dashboard
// Tests that malicious payloads in API responses are safely escaped/rendered as text

const JSDOM = require('jsdom').JSDOM;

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
  quoteBreak: '\"><script>alert("xss")</script>"',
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
  polyglot: 'jaVasCript:/*-/*`/*\\`/*\'/*"/**/(/* */oNcliCk=alert() )//%0D%0A%0D%0A//</stYle/</titLe/</teXtarEa/</scRipt/--!>\\x3csVg/<sVg/oNloAd=alert()//>\x3e',
};

function assertNoExecutableMarkup(el) {
  // No executable elements
  expect(el.querySelectorAll('script,img,svg,iframe,object,embed,form,video,audio,source,link').length).toBe(0);
  // No event-handler attributes on any element
  const allElements = el.querySelectorAll('*');
  allElements.forEach((elem) => {
    const attrs = Array.from(elem.attributes);
    attrs.forEach((attr) => {
      if (attr.name.startsWith('on')) {
        throw new Error(`Event handler attribute "${attr.name}" found on element`);
      }
    });
  });
  // No javascript: URLs in href/src attributes
  allElements.forEach((elem) => {
    const href = elem.getAttribute('href');
    const src = elem.getAttribute('src');
    if (href && href.toLowerCase().startsWith('javascript:')) {
      throw new Error(`javascript: URL found in href: ${href}`);
    }
    if (src && src.toLowerCase().startsWith('javascript:')) {
      throw new Error(`javascript: URL found in src: ${src}`);
    }
  });
  // No raw unescaped dangerous markup in innerHTML
  const dangerousTags = /<(script|img|svg|iframe|object|embed|form)\b/i;
  expect(el.innerHTML).not.toMatch(dangerousTags);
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
  const fs = require('fs');
  const path = require('path');
  const appCode = fs.readFileSync(path.join(__dirname, 'app.js'), 'utf8');
  // Safe: executes the repository's own app.js inside the JSDOM sandbox — the
  // standard jsdom pattern for loading a browser script under test. The code
  // is version-controlled project source, never user input.
  dom.window.eval(appCode);
  return dom.window;
}

describe('XSS Regression Tests', () => {
  let dom;
  let window;
  let document;

  beforeEach(() => {
    dom = createDashboardDOM();
    window = loadAppModule(dom);
    document = window.document;
  });

  afterEach(() => {
    dom.window.close();
  });

  describe('createInfoRow - label/value escaping', () => {
    test('should escape script tags in value', () => {
      const row = window.createInfoRow('Test Label', MALICIOUS_PAYLOADS.scriptTag);
      assertNoExecutableMarkup(row);
      expect(row.textContent).toContain('alert("xss")');
    });

    test('should escape event handlers in value', () => {
      const row = window.createInfoRow('Test', MALICIOUS_PAYLOADS.onerror);
      assertNoExecutableMarkup(row);
      expect(row.textContent).toContain('onerror');
    });

    test('should escape javascript: URLs in value', () => {
      const row = window.createInfoRow('URL', MALICIOUS_PAYLOADS.javascriptHref);
      assertNoExecutableMarkup(row);
      expect(row.textContent).toContain('javascript:alert');
    });

    test('should escape attribute-breaking quotes in value', () => {
      const row = window.createInfoRow('Test', MALICIOUS_PAYLOADS.quoteBreak);
      assertNoExecutableMarkup(row);
      expect(row.textContent).toContain('\"><script>');
    });

    test('should handle unicode encoded payloads', () => {
      const row = window.createInfoRow('Test', MALICIOUS_PAYLOADS.unicodeEncoded);
      assertNoExecutableMarkup(row);
      expect(row.textContent).toContain('alert("xss")');
    });

    test('should handle long payloads without DoS', () => {
      const row = window.createInfoRow('Test', MALICIOUS_PAYLOADS.longPayload);
      assertNoExecutableMarkup(row);
      expect(row.textContent.length).toBeGreaterThan(1000);
    });
  });

  describe('updateRouterInfo - router data escaping', () => {
    test('should escape malicious display_name', () => {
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
      assertNoExecutableMarkup(container);
      expect(container.textContent).toContain('alert("xss")');
    });

    test('should escape malicious detected_ip', () => {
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
      assertNoExecutableMarkup(container);
      expect(container.textContent).toContain('javascript:alert');
    });

    test('should escape malicious monitor_method', () => {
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
      assertNoExecutableMarkup(container);
    });
  });

  describe('updateNetworkInfo - network data escaping', () => {
    test('should escape malicious hostname', () => {
      const node = { hostname: MALICIOUS_PAYLOADS.scriptTag, ip: '192.168.1.1' };
      const config = { discovery: { mdns_enabled: true, mdns_hostname: 'test', lan_interface: 'eth0' } };
      window.updateNetworkInfo(node, config);
      const container = document.getElementById('networkInfo');
      assertNoExecutableMarkup(container);
      expect(container.textContent).toContain('alert("xss")');
    });

    test('should escape malicious mdns_hostname', () => {
      const node = { hostname: 'test', ip: '192.168.1.1' };
      const config = {
        discovery: {
          mdns_enabled: true,
          mdns_hostname: MALICIOUS_PAYLOADS.onerror,
          lan_interface: 'eth0'
        }
      };
      window.updateNetworkInfo(node, config);
      const container = document.getElementById('networkInfo');
      assertNoExecutableMarkup(container);
    });
  });

  describe('updateDiscoveryInfo - discovered peer data escaping', () => {
    test('should escape malicious peer name', () => {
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
      assertNoExecutableMarkup(container);
      expect(container.textContent).toContain('alert("xss")');
    });

    test('should escape malicious peer hostname', () => {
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
      assertNoExecutableMarkup(container);
    });

    test('should escape malicious custom_domain', () => {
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
      assertNoExecutableMarkup(container);
    });

    test('should escape malicious self data', () => {
      const discovery = {
        services: [],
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
      assertNoExecutableMarkup(container);
      // self is not rendered in this scenario; verify no executable markup
    });
  });

  describe('updateStatusGrid - status card data escaping', () => {
    test('should escape malicious system data in status grid', () => {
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
      assertNoExecutableMarkup(grid);
      expect(grid.textContent).toContain('alert("xss")');
    });

    test('should escape malicious NetBird data', () => {
      const status = {
        timestamp: new Date().toISOString(),
        node: { hostname: 'test', house_name: 'House' },
        system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
        netbird: {
          status: MALICIOUS_PAYLOADS.scriptTag,
          management_connected: true,
          vpn_ip: '10.0.0.1',
          peers: [],
          version: '1.0',
        },
        adguard: null,
        router: null,
        hestoria: null,
      };
      const discovery = { services: [], timestamp: new Date().toISOString() };
      const services = [];
      window.updateStatusGrid(status, discovery, services);
      const grid = document.getElementById('statusGrid');
      assertNoExecutableMarkup(grid);
      // NetBird status is validated; invalid values fall back to safe defaults
      expect(grid.textContent).not.toContain('<script>');
      expect(grid.textContent).not.toContain('alert("xss")');
    });

    test('should escape malicious AdGuard version', () => {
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
      assertNoExecutableMarkup(grid);
    });

    test('should escape malicious router IP', () => {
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
      assertNoExecutableMarkup(grid);
    });

    test('should escape malicious Hestoria version', () => {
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
      assertNoExecutableMarkup(grid);
      expect(grid.textContent).toContain('alert("xss")');
    });
  });

  describe('updateAdGuardUpstreams - upstream data escaping', () => {
    beforeEach(() => {
      // First populate status grid so AdGuard card exists
      const status = {
        timestamp: new Date().toISOString(),
        node: { hostname: 'test', house_name: 'House' },
        system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
        adguard: { running: true, protection_enabled: true },
      };
      window.updateStatusGrid(status, { services: [] }, []);
    });

    test('should escape malicious upstream address', () => {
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
      assertNoExecutableMarkup(agCard);
      expect(agCard.textContent).toContain('alert("xss")');
    });

    test('should escape malicious upstream enabled value', () => {
      const upstreamsData = {
        upstreams: [{
          address: '1.1.1.1',
          enabled: MALICIOUS_PAYLOADS.onerror, // This would be stringified
        }]
      };
      window.updateAdGuardUpstreams(upstreamsData);
      const grid = document.getElementById('statusGrid');
      const agCard = Array.from(grid.querySelectorAll('article')).find(a =>
        a.querySelector('h3')?.textContent?.includes('AdGuard')
      );
      assertNoExecutableMarkup(agCard);
    });
  });

  describe('updateAdGuardSyncState - sync state escaping', () => {
    beforeEach(() => {
      const status = {
        timestamp: new Date().toISOString(),
        node: { hostname: 'test', house_name: 'House' },
        system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
        adguard: { running: true, protection_enabled: true },
      };
      window.updateStatusGrid(status, { services: [] }, []);
    });

    test('should escape malicious sync_state', () => {
      const syncData = { sync_state: MALICIOUS_PAYLOADS.scriptTag };
      window.updateAdGuardSyncState(syncData);
      const grid = document.getElementById('statusGrid');
      const agCard = Array.from(grid.querySelectorAll('article')).find(a =>
        a.querySelector('h3')?.textContent?.includes('AdGuard')
      );
      assertNoExecutableMarkup(agCard);
      // sync_state is validated; invalid values fall back to "Unknown"
      expect(agCard.textContent).not.toContain('<script>');
      expect(agCard.textContent).not.toContain('alert("xss")');
    });
  });

  describe('updateServicesNav - service data escaping', () => {
    test('should escape malicious service name', () => {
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
      assertNoExecutableMarkup(nav);
      expect(nav.textContent).toContain('alert("xss")');
    });

    test('should escape malicious service description', () => {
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
      assertNoExecutableMarkup(nav);
    });

    test('should escape malicious service URL (prevent javascript: links)', () => {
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
      expect(link.getAttribute('href')).not.toContain('javascript:');
      // Should fall back to # or similar safe value
    });

    test('should escape malicious service icon', () => {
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
      assertNoExecutableMarkup(nav);
      expect(nav.textContent).toContain('alert("xss")');
    });
  });

  describe('showWidgetError - error message escaping', () => {
    beforeEach(() => {
      // First populate status grid with NetBird data so widget exists
      const status = {
        timestamp: new Date().toISOString(),
        node: { hostname: 'test', house_name: 'House' },
        system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
        netbird: {
          status: 'connected',
          management_connected: true,
          vpn_ip: '10.0.0.1',
          peers: [],
          version: '1.0',
        },
      };
      window.updateStatusGrid(status, { services: [] }, []);
    });

    test('should escape malicious error message', () => {
      // Use a real widget name (netbird) that has data-widget attribute on article
      window.showWidgetError('netbird', MALICIOUS_PAYLOADS.scriptTag);
      const grid = document.getElementById('statusGrid');
      // data-widget is set on the article element itself
      const card = grid.querySelector('[data-widget="netbird"]');
      const errorDiv = card.querySelector('.widget-error');
      assertNoExecutableMarkup(errorDiv);
      expect(errorDiv.textContent).toContain('alert("xss")');
    });
  });

  describe('showWidgetStale - stale message escaping', () => {
    beforeEach(() => {
      // First populate status grid with NetBird data so widget exists
      const status = {
        timestamp: new Date().toISOString(),
        node: { hostname: 'test', house_name: 'House' },
        system: { uptime_seconds: 3600, cpu_percent: 50, memory_used: 1000, memory_total: 2000 },
        netbird: {
          status: 'connected',
          management_connected: true,
          vpn_ip: '10.0.0.1',
          peers: [],
          version: '1.0',
        },
      };
      window.updateStatusGrid(status, { services: [] }, []);
    });

    test('should escape malicious stale message', () => {
      // Use a real widget name (netbird) that has data-widget attribute on article
      window.showWidgetStale('netbird', MALICIOUS_PAYLOADS.onerror);
      const grid = document.getElementById('statusGrid');
      // data-widget is set on the article element itself
      const card = grid.querySelector('[data-widget="netbird"]');
      const staleDiv = card.querySelector('.widget-stale');
      assertNoExecutableMarkup(staleDiv);
      expect(staleDiv.textContent).toContain('onerror');
    });
  });

  describe('createStatusIndicator - status text escaping', () => {
    test('should escape malicious status text', () => {
      const el = window.createStatusIndicator('healthy', MALICIOUS_PAYLOADS.scriptTag);
      assertNoExecutableMarkup(el);
      expect(el.textContent).toContain('alert("xss")');
    });
  });
});

describe('CSP Header Tests', () => {
  test('CSP header should not contain unsafe-inline', () => {
    // This test verifies the CSP header in server.go
    const fs = require('fs');
    const serverCode = fs.readFileSync(
      require('path').join(__dirname, '../../../../internal/api/server.go'),
      'utf8'
    );
    const cspMatch = serverCode.match(/Content-Security-Policy.*/);
    expect(cspMatch).toBeTruthy();
    const cspHeader = cspMatch[0];
    expect(cspHeader).not.toContain("'unsafe-inline'");
    expect(cspHeader).not.toContain("'unsafe-eval'");
    expect(cspHeader).not.toContain('*');
  });

  test('CSP header should have default-src self', () => {
    const fs = require('fs');
    const serverCode = fs.readFileSync(
      require('path').join(__dirname, '../../../../internal/api/server.go'),
      'utf8'
    );
    const cspMatch = serverCode.match(/Content-Security-Policy.*/);
    const cspHeader = cspMatch[0];
    expect(cspHeader).toContain("default-src 'self'");
    expect(cspHeader).toContain("script-src 'self'");
    expect(cspHeader).toContain("style-src 'self'");
  });
});

describe('No inline styles in index.html', () => {
  test('index.html should not contain <style> tags', () => {
    const fs = require('fs');
    const indexHtml = fs.readFileSync(
      require('path').join(__dirname, 'index.html'),
      'utf8'
    );
    expect(indexHtml).not.toMatch(/<style[\s>]/i);
    expect(indexHtml).not.toMatch(/<\/style>/i);
  });

  test('index.html should link to external CSS', () => {
    const fs = require('fs');
    const indexHtml = fs.readFileSync(
      require('path').join(__dirname, 'index.html'),
      'utf8'
    );
    expect(indexHtml).toMatch(/<link[^>]+rel=["']stylesheet["'][^>]+href=["'][^"']+\.css["']/i);
  });
});