package api

import (
	"embed"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/MStoffberg/alpine-edge-node/internal/collectors"
	"github.com/MStoffberg/alpine-edge-node/internal/config"
)

func TestAPI_HealthEndpoint(t *testing.T) {
	mux := setupTestMux()

	req, _ := http.NewRequest("GET", "/health", nil)
	rr := httptest.NewRecorder()
	mux.ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Errorf("Health endpoint returned %d, want 200", rr.Code)
	}

	var resp map[string]string
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Errorf("Failed to unmarshal health response: %v", err)
	}
	if resp["status"] != "healthy" {
		t.Errorf("Health status = %q, want healthy", resp["status"])
	}
}

func TestAPI_StatusEndpoint(t *testing.T) {
	mux := setupTestMux()

	req, _ := http.NewRequest("GET", "/api/v1/status", nil)
	rr := httptest.NewRecorder()
	mux.ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Errorf("Status endpoint returned %d, want 200", rr.Code)
	}

	var resp StatusResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Errorf("Failed to unmarshal status response: %v", err)
	}

	if resp.Node.Hostname != "edge-node" {
		t.Errorf("Node hostname = %q, want edge-node", resp.Node.Hostname)
	}
	if resp.Node.HouseName != "House 1" {
		t.Errorf("Node house name = %q, want House 1", resp.Node.HouseName)
	}
}

func TestAPI_MetricsEndpoint(t *testing.T) {
	mux := setupTestMux()

	req, _ := http.NewRequest("GET", "/api/v1/metrics", nil)
	rr := httptest.NewRecorder()
	mux.ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Errorf("Metrics endpoint returned %d, want 200", rr.Code)
	}

	var resp MetricsResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Errorf("Failed to unmarshal metrics response: %v", err)
	}

	if resp.System == nil {
		t.Error("System metrics should not be nil")
	}
	if resp.System.UptimeSeconds <= 0 {
		t.Errorf("System uptime should be positive, got %v", resp.System.UptimeSeconds)
	}
	if resp.System.CPUPercent < 0 || resp.System.CPUPercent > 100 {
		t.Errorf("CPU percent out of range: %f", resp.System.CPUPercent)
	}
	if resp.System.MemoryTotal <= 0 {
		t.Errorf("Memory total should be positive: %d", resp.System.MemoryTotal)
	}
}

func TestAPI_DiscoveryEndpoint(t *testing.T) {
	mux := setupTestMux()

	req, _ := http.NewRequest("GET", "/api/v1/discovery", nil)
	rr := httptest.NewRecorder()
	mux.ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Errorf("Discovery endpoint returned %d, want 200", rr.Code)
	}

	var resp DiscoveryResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Errorf("Failed to unmarshal discovery response: %v", err)
	}

	if resp.Services == nil {
		t.Error("Services should not be nil")
	}
}

func TestAPI_ServicesEndpoint(t *testing.T) {
	mux := setupTestMux()

	req, _ := http.NewRequest("GET", "/api/v1/services", nil)
	rr := httptest.NewRecorder()
	mux.ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Errorf("Services endpoint returned %d, want 200", rr.Code)
	}

	var resp ServicesResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Errorf("Failed to unmarshal services response: %v", err)
	}

	if resp.Services == nil {
		t.Error("Services should not be nil")
	}
}

func TestAPI_ConfigEndpoint(t *testing.T) {
	mux := setupTestMux()

	req, _ := http.NewRequest("GET", "/api/v1/config", nil)
	rr := httptest.NewRecorder()
	mux.ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Errorf("Config endpoint returned %d, want 200", rr.Code)
	}

	var resp ConfigResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Errorf("Failed to unmarshal config response: %v", err)
	}

	if resp.Dashboard.Port != 80 {
		t.Errorf("Dashboard port = %d, want 80", resp.Dashboard.Port)
	}
}

func TestAPI_SecurityHeaders(t *testing.T) {
	mux := setupTestMux()

	req, _ := http.NewRequest("GET", "/api/v1/status", nil)
	rr := httptest.NewRecorder()
	mux.ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Errorf("Status endpoint returned %d, want 200", rr.Code)
	}

	// Check security headers are present (no wildcard CORS for same-origin)
	if rr.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Error("X-Content-Type-Options header missing")
	}
	if rr.Header().Get("X-Frame-Options") != "DENY" {
		t.Error("X-Frame-Options header missing")
	}
	if rr.Header().Get("Referrer-Policy") != "strict-origin-when-cross-origin" {
		t.Error("Referrer-Policy header missing")
	}
	if rr.Header().Get("Content-Security-Policy") == "" {
		t.Error("Content-Security-Policy header missing")
	}
	// No CORS headers for same-origin dashboard
	if rr.Header().Get("Access-Control-Allow-Origin") != "" {
		t.Errorf("Unexpected Access-Control-Allow-Origin header: %s", rr.Header().Get("Access-Control-Allow-Origin"))
	}
}

func TestAPI_ConfigEndpoint_RedactsSecrets(t *testing.T) {
	s := NewTestServerWithSecrets()
	mux := s.Router()

	req, _ := http.NewRequest("GET", "/api/v1/config", nil)
	rr := httptest.NewRecorder()
	mux.ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Errorf("Config endpoint returned %d, want 200", rr.Code)
	}

	var resp ConfigResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Errorf("Failed to unmarshal config response: %v", err)
	}

	// SNMPCommunity must be redacted (empty string)
	if resp.Router.SNMPCommunity != "" {
		t.Errorf("SNMPCommunity not redacted: got %q", resp.Router.SNMPCommunity)
	}

	// AdGuard password must be redacted (not in response)
	if resp.AdGuard.Password != "" {
		t.Errorf("AdGuard password not redacted: got %q", resp.AdGuard.Password)
	}
}

func TestAPI_NoWriteAPI(t *testing.T) {
	s := NewTestServer()
	mux := s.Router()

	// Test POST on various endpoints - should return 405 Method Not Allowed
	endpoints := []string{
		"/health",
		"/api/v1/status",
		"/api/v1/metrics",
		"/api/v1/discovery",
		"/api/v1/services",
		"/api/v1/config",
	}

	for _, ep := range endpoints {
		req, _ := http.NewRequest("POST", ep, nil)
		rr := httptest.NewRecorder()
		mux.ServeHTTP(rr, req)

		if rr.Code != http.StatusMethodNotAllowed {
			t.Errorf("POST %s returned %d, want 405 Method Not Allowed", ep, rr.Code)
		}
	}

	// Test PUT, PATCH, DELETE also return 405
	for _, method := range []string{"PUT", "PATCH", "DELETE"} {
		req, _ := http.NewRequest(method, "/api/v1/config", nil)
		rr := httptest.NewRecorder()
		mux.ServeHTTP(rr, req)

		if rr.Code != http.StatusMethodNotAllowed {
			t.Errorf("%s /api/v1/config returned %d, want 405", method, rr.Code)
		}
	}
}

func containsMethod(methods string, method string) bool {
	for _, m := range splitMethods(methods) {
		if m == method {
			return true
		}
	}
	return false
}

func splitMethods(methods string) []string {
	var result []string
	for _, m := range strings.Split(methods, ",") {
		result = append(result, strings.TrimSpace(m))
	}
	return result
}

func NewTestServer() *Server {
	cfg := config.DefaultConfig()
	s := &Server{
		config:    cfg,
		webAssets: mustLoadWebAssets(),
	}
	return s
}

func NewTestServerWithSecrets() *Server {
	cfg := config.DefaultConfig()
	cfg.Router.SNMPCommunity = "secret-community"
	cfg.AdGuard.Password = "secret-password"
	s := &Server{
		config:    cfg,
		webAssets: mustLoadWebAssets(),
	}
	return s
}

func NewTestServerWithConfig(cfg *config.Config) *Server {
	sysCollector := collectors.NewSystemCollector()
	netbirdCollector := collectors.NewNetBirdCollector(cfg.NetBird.UseCLI)
	adguardCollector := collectors.NewAdGuardCollector(cfg.AdGuard.AdminURL, cfg.AdGuard.Password)
	routerCollector := collectors.NewRouterCollector(collectors.RouterConfig{
		IP:                 cfg.Router.IP,
		AutoDetect:         cfg.Router.AutoDetect,
		Override:           cfg.Router.Override,
		MonitorMethod:      cfg.Router.MonitorMethod,
		DetectionInterval:  time.Duration(cfg.Router.DetectionInterval) * time.Second,
		PingInterval:       10,
		AvailabilityWindow: 24 * time.Hour,
	})
	hestoriaCollector := collectors.NewHestoriaCollector(cfg.Hestoria.APIURL)

	s := NewServer(ServerConfig{
		Config:            cfg,
		SystemCollector:   sysCollector,
		NetBirdCollector:  netbirdCollector,
		AdGuardCollector:  adguardCollector,
		RouterCollector:   routerCollector,
		HestoriaCollector: hestoriaCollector,
		WebAssets:         mustLoadWebAssets(),
	})
	return s
}

func mustLoadWebAssets() embed.FS {
	// Empty FS for tests - we don't test static assets here
	return embed.FS{}
}

func setupTestMux() http.Handler {
	mux := http.NewServeMux()
	cfg := config.DefaultConfig()

	// Register routes
	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]string{"status": "healthy"})
	})

	mux.HandleFunc("/api/v1/status", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		sysInfo := &collectors.SystemInfo{
			UptimeSeconds: 86400 * 24,
			CPUPercent:    2.4,
			MemoryTotal:   4000000000,
			MemoryUsed:    1640000000,
		}
		json.NewEncoder(w).Encode(StatusResponse{
			Node:   NodeInfo{Hostname: "edge-node", HouseName: "House 1"},
			System: sysInfo,
		})
	})

	mux.HandleFunc("/api/v1/metrics", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		sysInfo := &collectors.SystemInfo{
			UptimeSeconds: 86400 * 24,
			CPUPercent:    2.4,
			MemoryTotal:   4000000000,
			MemoryUsed:    1640000000,
		}
		json.NewEncoder(w).Encode(MetricsResponse{System: sysInfo})
	})

	mux.HandleFunc("/api/v1/discovery", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(DiscoveryResponse{
			Services: []DiscoveryService{},
			Self:     DiscoveryService{Name: "edge-house1", Hostname: "edge-house1.local", Port: 8080, NodeType: "edge"},
		})
	})

	mux.HandleFunc("/api/v1/services", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(ServicesResponse{Services: []ServiceStatus{}})
	})

	mux.HandleFunc("/api/v1/config", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(ConfigResponse{
			Dashboard: cfg.Dashboard,
			Discovery: cfg.Discovery,
			NetBird:   cfg.NetBird,
			AdGuard: config.AdGuardConfig{
				AdminURL: cfg.AdGuard.AdminURL,
				// Password omitted for security
			},
			Router:   cfg.Router,
			Services: cfg.Services,
		})
	})

	// CORS middleware + method restriction
	return corsMiddleware(methodRestrictionMiddleware(mux))
}

// TestAdGuardRewritesAPI verifies the dashboard's DNS-rewrite view is read-only.
func TestAdGuardRewritesAPI(t *testing.T) {
	rewrites := []map[string]string{{"domain": "loki.local", "answer": "192.168.101.143"}}
	adguard := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/control/dns_rewrites" || r.Method != http.MethodGet {
			http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(rewrites)
	}))
	defer adguard.Close()

	cfg := config.DefaultConfig()
	cfg.AdGuard.AdminURL = adguard.URL
	s := NewServer(ServerConfig{
		Config:           cfg,
		SystemCollector:  collectors.NewSystemCollector(),
		NetBirdCollector: collectors.NewNetBirdCollector(cfg.NetBird.UseCLI),
		AdGuardCollector: collectors.NewAdGuardCollector(cfg.AdGuard.AdminURL, cfg.AdGuard.Password),
		RouterCollector:  collectors.NewRouterCollector(collectors.RouterConfig{AutoDetect: true, MonitorMethod: "icmp"}),
		WebAssets:        mustLoadWebAssets(),
		AllowPrivateIPs:  true,
	})
	router := s.Router()

	req := httptest.NewRequest(http.MethodGet, "/api/v1/adguard/rewrites", nil)
	rr := httptest.NewRecorder()
	router.ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("GET returned %d, want 200", rr.Code)
	}
	var response map[string]any
	if err := json.Unmarshal(rr.Body.Bytes(), &response); err != nil {
		t.Fatalf("decode GET response: %v", err)
	}
	if got := len(response["rewrites"].([]any)); got != 1 {
		t.Fatalf("GET returned %d rewrites, want 1", got)
	}

	for _, method := range []string{http.MethodPost, http.MethodDelete, http.MethodPut, http.MethodPatch} {
		req = httptest.NewRequest(method, "/api/v1/adguard/rewrites", strings.NewReader(`{"domain":"x.local","answer":"192.0.2.1"}`))
		rr = httptest.NewRecorder()
		router.ServeHTTP(rr, req)
		if rr.Code != http.StatusMethodNotAllowed {
			t.Errorf("%s returned %d, want 405", method, rr.Code)
		}
		if allow := rr.Header().Get("Allow"); allow != http.MethodGet {
			t.Errorf("%s Allow header = %q, want GET", method, allow)
		}
	}
}
