package api

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/MStoffberg/alpine-edge-node/internal/config"
)

// TestAPI_StatusEndpoint_SnakeCaseFields verifies that the /api/v1/status endpoint
// returns snake_case field names matching the UI expectations
func TestAPI_StatusEndpoint_SnakeCaseFields(t *testing.T) {
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080

	s := NewTestServerWithConfig(cfg)

	req, _ := http.NewRequest("GET", "/api/v1/status", nil)
	rr := httptest.NewRecorder()
	s.Router().ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("Status endpoint returned %d, want 200", rr.Code)
	}

	// Parse response as raw JSON to check field names
	var resp map[string]interface{}
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("Failed to unmarshal status response: %v", err)
	}

	// Check system fields are snake_case
	system, ok := resp["system"].(map[string]interface{})
	if !ok {
		t.Fatal("system field missing or not an object")
	}

	expectedSystemFields := []string{"uptime_seconds", "cpu_percent", "memory_total", "memory_used", "memory_free"}
	for _, field := range expectedSystemFields {
		if _, ok := system[field]; !ok {
			t.Errorf("system.%s field missing (expected snake_case)", field)
		}
	}

	// Check no PascalCase fields exist
	unexpectedSystemFields := []string{"Uptime", "CPUPercent", "MemoryTotal", "MemoryUsed", "MemoryFree", "uptime"}
	for _, field := range unexpectedSystemFields {
		if _, ok := system[field]; ok {
			t.Errorf("system.%s should not exist (should be snake_case with explicit unit)", field)
		}
	}

	// Check router fields are snake_case
	router, ok := resp["router"].(map[string]interface{})
	if !ok {
		t.Fatal("router field missing or not an object")
	}

	expectedRouterFields := []string{"display_name", "ip", "detected_ip", "auto_detect", "override", "reachable", "latency_ms", "last_success", "availability", "monitor_method"}
	for _, field := range expectedRouterFields {
		if _, ok := router[field]; !ok {
			t.Errorf("router.%s field missing (expected snake_case)", field)
		}
	}

	// Check no PascalCase router fields
	unexpectedRouterFields := []string{"DisplayName", "IP", "DetectedIP", "AutoDetect", "Override", "Reachable", "Latency", "LastSuccess", "Availability", "MonitorMethod", "latency"}
	for _, field := range unexpectedRouterFields {
		if _, ok := router[field]; ok {
			t.Errorf("router.%s should not exist (should be snake_case with explicit unit)", field)
		}
	}

	// Check netbird fields are snake_case
	netbird, ok := resp["netbird"].(map[string]interface{})
	if !ok {
		t.Fatal("netbird field missing or not an object")
	}

	expectedNetBirdFields := []string{"status", "management_connected", "peer_ip", "peers", "version"}
	for _, field := range expectedNetBirdFields {
		if _, ok := netbird[field]; !ok {
			t.Errorf("netbird.%s field missing (expected snake_case)", field)
		}
	}

	// Check adguard fields are snake_case
	adguard, ok := resp["adguard"].(map[string]interface{})
	if !ok {
		t.Fatal("adguard field missing or not an object")
	}

	expectedAdGuardFields := []string{"running", "protection_enabled", "dns_queries", "blocked_queries", "avg_processing_time", "version"}
	for _, field := range expectedAdGuardFields {
		if _, ok := adguard[field]; !ok {
			t.Errorf("adguard.%s field missing (expected snake_case)", field)
		}
	}

	// Check hestoria fields are snake_case
	thestoria, ok := resp["hestoria"].(map[string]interface{})
	if !ok {
		t.Fatal("hestoria field missing or not an object")
	}

	expectedHestoriaFields := []string{"api_healthy", "version", "uptime_seconds", "services", "configured", "available", "healthy", "stale", "error", "last_success", "collected_at"}
	for _, field := range expectedHestoriaFields {
		if _, ok := thestoria[field]; !ok {
			t.Errorf("hestoria.%s field missing (expected snake_case)", field)
		}
	}
	// Check no old raw nanoseconds field exists
	if _, ok := thestoria["uptime"]; ok {
		t.Error("hestoria.uptime should not exist (raw nanoseconds not allowed); use uptime_seconds instead")
	}
}

// TestAPI_StatusEndpoint_HonestStates verifies that the API returns honest state fields
// for each collector: configured, available, healthy, stale, error, last_success, collected_at
// Never-collected/unconfigured must not serialize as false/down/zero
func TestAPI_StatusEndpoint_HonestStates(t *testing.T) {
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080

	s := NewTestServerWithConfig(cfg)

	req, _ := http.NewRequest("GET", "/api/v1/status", nil)
	rr := httptest.NewRecorder()
	s.Router().ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("Status endpoint returned %d, want 200", rr.Code)
	}

	var resp map[string]interface{}
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("Failed to unmarshal status response: %v", err)
	}

	// Check each collector has honest state fields
	collectors := []string{"system", "netbird", "adguard", "router", "hestoria"}
	for _, coll := range collectors {
		collData, ok := resp[coll].(map[string]interface{})
		if !ok {
			t.Errorf("%s collector data missing", coll)
			continue
		}

		// configured should be present and boolean
		if _, ok := collData["configured"]; !ok {
			t.Errorf("%s.configured field missing", coll)
		}

		// available should be present and boolean
		if _, ok := collData["available"]; !ok {
			t.Errorf("%s.available field missing", coll)
		}

		// healthy should be present and boolean
		if _, ok := collData["healthy"]; !ok {
			t.Errorf("%s.healthy field missing", coll)
		}

		// stale should be present and boolean
		if _, ok := collData["stale"]; !ok {
			t.Errorf("%s.stale field missing", coll)
		}

		// error should be present (string, may be empty)
		if _, ok := collData["error"]; !ok {
			t.Errorf("%s.error field missing", coll)
		}

		// last_success should be present (time or null)
		if _, ok := collData["last_success"]; !ok {
			t.Errorf("%s.last_success field missing", coll)
		}

		// collected_at should be present (time or null)
		if _, ok := collData["collected_at"]; !ok {
			t.Errorf("%s.collected_at field missing", coll)
		}
	}
}

// TestAPI_MetricsEndpoint_SnakeCaseFields verifies metrics endpoint also uses snake_case
func TestAPI_MetricsEndpoint_SnakeCaseFields(t *testing.T) {
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080

	s := NewTestServerWithConfig(cfg)

	req, _ := http.NewRequest("GET", "/api/v1/metrics", nil)
	rr := httptest.NewRecorder()
	s.Router().ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("Metrics endpoint returned %d, want 200", rr.Code)
	}

	var resp map[string]interface{}
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("Failed to unmarshal metrics response: %v", err)
	}

	system, ok := resp["system"].(map[string]interface{})
	if !ok {
		t.Fatal("system field missing or not an object")
	}

	expectedSystemFields := []string{"uptime_seconds", "cpu_percent", "memory_total", "memory_used", "memory_free"}
	for _, field := range expectedSystemFields {
		if _, ok := system[field]; !ok {
			t.Errorf("metrics system.%s field missing (expected snake_case)", field)
		}
	}

	unexpectedSystemFields := []string{"Uptime", "CPUPercent", "MemoryTotal", "MemoryUsed", "MemoryFree", "uptime"}
	for _, field := range unexpectedSystemFields {
		if _, ok := system[field]; ok {
			t.Errorf("metrics system.%s should not exist (should be snake_case with explicit unit)", field)
		}
	}
}

// TestAPI_DiscoveryEndpoint_SnakeCaseFields verifies discovery endpoint uses snake_case
func TestAPI_DiscoveryEndpoint_SnakeCaseFields(t *testing.T) {
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080

	s := NewTestServerWithConfig(cfg)

	req, _ := http.NewRequest("GET", "/api/v1/discovery", nil)
	rr := httptest.NewRecorder()
	s.Router().ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("Discovery endpoint returned %d, want 200", rr.Code)
	}

	var resp map[string]interface{}
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("Failed to unmarshal discovery response: %v", err)
	}

	services, ok := resp["services"].([]interface{})
	if !ok {
		// Services can be empty if mDNS not running, that's OK
		return
	}

	for _, svc := range services {
		svcMap, ok := svc.(map[string]interface{})
		if !ok {
			continue
		}
		expectedFields := []string{"name", "hostname", "port", "node_type", "house_name", "custom_domain", "version", "last_seen"}
		for _, field := range expectedFields {
			if _, ok := svcMap[field]; !ok {
				t.Errorf("discovery service.%s field missing (expected snake_case)", field)
			}
		}
		unexpectedFields := []string{"Name", "Hostname", "Port", "NodeType", "HouseName", "CustomDomain", "Version", "LastSeen"}
		for _, field := range unexpectedFields {
			if _, ok := svcMap[field]; ok {
				t.Errorf("discovery service.%s should not exist (should be snake_case)", field)
			}
		}
	}
}

// TestAPI_ServicesEndpoint_SnakeCaseFields verifies services endpoint uses snake_case
func TestAPI_ServicesEndpoint_SnakeCaseFields(t *testing.T) {
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080
	cfg.Services = []config.ServiceConfig{
		{Name: "test-service", Description: "Test Service", Icon: "test", URL: "http://test.local", LocalURL: "http://test.local", VPNURL: "https://test.vpn", PublicURL: "https://test.public", HealthCheck: "/health", Order: 1, Visible: true},
	}

	s := NewTestServerWithConfig(cfg)

	req, _ := http.NewRequest("GET", "/api/v1/services", nil)
	rr := httptest.NewRecorder()
	s.Router().ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("Services endpoint returned %d, want 200", rr.Code)
	}

	var resp map[string]interface{}
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("Failed to unmarshal services response: %v", err)
	}

	services, ok := resp["services"].([]interface{})
	if !ok {
		t.Fatal("services field missing or not an array")
	}

	for _, svc := range services {
		svcMap, ok := svc.(map[string]interface{})
		if !ok {
			continue
		}
		// ServiceStatus struct fields with snake_case
		expectedFields := []string{"name", "description", "icon", "url", "local_url", "vpn_url", "public_url", "health_check", "order", "visible", "status", "healthy"}
		for _, field := range expectedFields {
			if _, ok := svcMap[field]; !ok {
				t.Errorf("service.%s field missing (expected snake_case)", field)
			}
		}
		unexpectedFields := []string{"Name", "Description", "Icon", "URL", "LocalURL", "VPNURL", "PublicURL", "HealthCheck", "Order", "Visible", "Status", "Healthy"}
		for _, field := range unexpectedFields {
			if _, ok := svcMap[field]; ok {
				t.Errorf("service.%s should not exist (should be snake_case)", field)
			}
		}
	}
}

// TestAPI_ConfigEndpoint_SnakeCaseFields verifies config endpoint uses snake_case
func TestAPI_ConfigEndpoint_SnakeCaseFields(t *testing.T) {
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080
	cfg.Dashboard.Theme = "dark"

	s := NewTestServerWithConfig(cfg)

	req, _ := http.NewRequest("GET", "/api/v1/config", nil)
	rr := httptest.NewRecorder()
	s.Router().ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("Config endpoint returned %d, want 200", rr.Code)
	}

	var resp map[string]interface{}
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("Failed to unmarshal config response: %v", err)
	}

	// Check dashboard config uses snake_case
	dashboard, ok := resp["dashboard"].(map[string]interface{})
	if !ok {
		t.Fatal("dashboard field missing or not an object")
	}

	expectedFields := []string{"bind", "port", "theme"}
	for _, field := range expectedFields {
		if _, ok := dashboard[field]; !ok {
			t.Errorf("dashboard.%s field missing (expected snake_case)", field)
		}
	}

	unexpectedFields := []string{"Bind", "Port", "Theme"}
	for _, field := range unexpectedFields {
		if _, ok := dashboard[field]; ok {
			t.Errorf("dashboard.%s should not exist (should be snake_case)", field)
		}
	}
}

// TestAPI_ImplementedEndpoints_ReturnValidResponses verifies that implemented endpoints return valid responses
func TestAPI_ImplementedEndpoints_ReturnValidResponses(t *testing.T) {
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080

	s := NewTestServerWithConfig(cfg)

	// These endpoints are implemented and should return valid responses
	implementedEndpoints := []struct {
		path           string
		expectedStatus int
	}{
		{"/api/v1/network", http.StatusOK},
		{"/api/v1/adguard/upstreams", http.StatusOK},
		// AdGuard rewrites returns 502 when AdGuard is not reachable (expected in test env)
		{"/api/v1/adguard/rewrites", http.StatusBadGateway},
		{"/api/v1/adguard/sync-state", http.StatusOK},
		// Unknown service health should return 404
		{"/api/v1/services/test/health", http.StatusNotFound},
	}

	for _, tc := range implementedEndpoints {
		req, _ := http.NewRequest("GET", tc.path, nil)
		rr := httptest.NewRecorder()
		s.Router().ServeHTTP(rr, req)

		if rr.Code != tc.expectedStatus {
			t.Errorf("Endpoint %s returned %d, want %d", tc.path, rr.Code, tc.expectedStatus)
		}
	}
}

// TestAPI_ServicesHealthEndpoint_SnakeCaseFields verifies services/:id/health endpoint uses snake_case
func TestAPI_ServicesHealthEndpoint_SnakeCaseFields(t *testing.T) {
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080

	s := NewTestServerWithConfig(cfg)

	req, _ := http.NewRequest("GET", "/api/v1/services/test/health", nil)
	rr := httptest.NewRecorder()
	s.Router().ServeHTTP(rr, req)

	// Should return 404 for unknown service, but if it exists, check snake_case
	if rr.Code == http.StatusOK {
		var resp map[string]interface{}
		if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
			t.Fatalf("Failed to unmarshal health response: %v", err)
		}

		expectedFields := []string{"service_id", "healthy", "latency", "last_check", "error"}
		for _, field := range expectedFields {
			if _, ok := resp[field]; !ok {
				t.Errorf("health.%s field missing (expected snake_case)", field)
			}
		}
	}
}

// TestAPI_StatusEndpoint_ExplicitDurationUnits verifies that duration fields
// use explicit units (seconds for uptime, milliseconds for latency) instead of raw nanoseconds
func TestAPI_StatusEndpoint_ExplicitDurationUnits(t *testing.T) {
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080

	s := NewTestServerWithConfig(cfg)

	req, _ := http.NewRequest("GET", "/api/v1/status", nil)
	rr := httptest.NewRecorder()
	s.Router().ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("Status endpoint returned %d, want 200", rr.Code)
	}

	var resp map[string]interface{}
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("Failed to unmarshal status response: %v", err)
	}

	// Check system.uptime_seconds exists (explicit unit) and is a number (seconds)
	system, ok := resp["system"].(map[string]interface{})
	if !ok {
		t.Fatal("system field missing or not an object")
	}

	if _, ok := system["uptime_seconds"]; !ok {
		t.Error("system.uptime_seconds field missing (should use explicit seconds unit)")
	} else if val, ok := system["uptime_seconds"].(float64); !ok || val < 0 {
		t.Errorf("system.uptime_seconds should be a non-negative number, got %v", system["uptime_seconds"])
	}

	// OLD: system.uptime (raw nanoseconds) should NOT exist
	if _, ok := system["uptime"]; ok {
		t.Error("system.uptime field should not exist (raw nanoseconds not allowed); use uptime_seconds instead")
	}

	// Check router.latency_ms exists (explicit unit) and is a number (milliseconds)
	router, ok := resp["router"].(map[string]interface{})
	if !ok {
		t.Fatal("router field missing or not an object")
	}

	if _, ok := router["latency_ms"]; !ok {
		t.Error("router.latency_ms field missing (should use explicit milliseconds unit)")
	} else if val, ok := router["latency_ms"].(float64); !ok || val < 0 {
		t.Errorf("router.latency_ms should be a non-negative number, got %v", router["latency_ms"])
	}

	// OLD: router.latency (raw nanoseconds) should NOT exist
	if _, ok := router["latency"]; ok {
		t.Error("router.latency field should not exist (raw nanoseconds not allowed); use latency_ms instead")
	}

	// Check hestoria.uptime_seconds exists (explicit unit) and is a number (seconds)
	hestoria, ok := resp["hestoria"].(map[string]interface{})
	if !ok {
		t.Fatal("hestoria field missing or not an object")
	}

	if _, ok := hestoria["uptime_seconds"]; !ok {
		t.Error("hestoria.uptime_seconds field missing (should use explicit seconds unit)")
	} else if val, ok := hestoria["uptime_seconds"].(float64); !ok || val < 0 {
		t.Errorf("hestoria.uptime_seconds should be a non-negative number, got %v", hestoria["uptime_seconds"])
	}

	// OLD: hestoria.uptime (raw nanoseconds) should NOT exist
	if _, ok := hestoria["uptime"]; ok {
		t.Error("hestoria.uptime field should not exist (raw nanoseconds not allowed); use uptime_seconds instead")
	}
}

// TestAPI_MetricsEndpoint_ExplicitDurationUnits verifies metrics endpoint also uses explicit duration units
func TestAPI_MetricsEndpoint_ExplicitDurationUnits(t *testing.T) {
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080

	s := NewTestServerWithConfig(cfg)

	req, _ := http.NewRequest("GET", "/api/v1/metrics", nil)
	rr := httptest.NewRecorder()
	s.Router().ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("Metrics endpoint returned %d, want 200", rr.Code)
	}

	var resp map[string]interface{}
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("Failed to unmarshal metrics response: %v", err)
	}

	system, ok := resp["system"].(map[string]interface{})
	if !ok {
		t.Fatal("system field missing or not an object")
	}

	// Metrics should also use explicit duration units
	if _, ok := system["uptime_seconds"]; !ok {
		t.Error("metrics system.uptime_seconds field missing (should use explicit seconds unit)")
	}

	if _, ok := system["uptime"]; ok {
		t.Error("metrics system.uptime field should not exist (raw nanoseconds not allowed)")
	}
}

// TestAPI_ServiceLinkContext_IncludesAllURLs verifies service links include local, VPN, and public URLs
func TestAPI_ServiceLinkContext_IncludesAllURLs(t *testing.T) {
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080
	cfg.Services = []config.ServiceConfig{
		{Name: "test-service", Description: "Test Service", Icon: "test", URL: "http://test.local", LocalURL: "http://test.local", VPNURL: "https://test.vpn", PublicURL: "https://test.public", HealthCheck: "/health", Order: 1, Visible: true},
	}

	s := NewTestServerWithConfig(cfg)

	req, _ := http.NewRequest("GET", "/api/v1/services", nil)
	rr := httptest.NewRecorder()
	s.Router().ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("Services endpoint returned %d, want 200", rr.Code)
	}

	var resp map[string]interface{}
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("Failed to unmarshal services response: %v", err)
	}

	services, ok := resp["services"].([]interface{})
	if !ok {
		t.Fatal("services field missing or not an array")
	}

	for _, svc := range services {
		svcMap, ok := svc.(map[string]interface{})
		if !ok {
			continue
		}

		// Check all three URL fields are present
		urlFields := []string{"local_url", "vpn_url", "public_url"}
		for _, field := range urlFields {
			if _, ok := svcMap[field]; !ok {
				t.Errorf("service.%s field missing", field)
			}
		}
	}
}
