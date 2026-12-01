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

	if resp.Dashboard.Port != 8080 {
		t.Errorf("Dashboard port = %d, want 8080", resp.Dashboard.Port)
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

// TestAdGuardRewritesAPI tests the DNS rewrite API endpoints with a fake AdGuard server
func TestAdGuardRewritesAPI(t *testing.T) {
	// Create a fake AdGuard server that mimics the /control/dns_rewrites API
	rewrites := []map[string]string{} // Empty slice, not nil
	adguard := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/control/dns_rewrites" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		switch r.Method {
		case "GET":
			json.NewEncoder(w).Encode(rewrites)
		case "POST":
			var newRewrites []map[string]string
			if err := json.NewDecoder(r.Body).Decode(&newRewrites); err != nil {
				http.Error(w, "Invalid JSON", http.StatusBadRequest)
				return
			}
			rewrites = newRewrites
			w.WriteHeader(http.StatusOK)
		default:
			http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		}
	}))
	defer adguard.Close()

	// Create test config with AdGuard pointing to fake server
	cfg := config.DefaultConfig()
	cfg.AdGuard.AdminURL = adguard.URL
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080

	s := NewServer(ServerConfig{
		Config:           cfg,
		SystemCollector:  collectors.NewSystemCollector(),
		NetBirdCollector: collectors.NewNetBirdCollector(cfg.NetBird.UseCLI),
		AdGuardCollector: collectors.NewAdGuardCollector(cfg.AdGuard.AdminURL, cfg.AdGuard.Password),
		RouterCollector: collectors.NewRouterCollector(collectors.RouterConfig{
			IP:                 cfg.Router.IP,
			AutoDetect:         cfg.Router.AutoDetect,
			Override:           cfg.Router.Override,
			MonitorMethod:      cfg.Router.MonitorMethod,
			DetectionInterval:  time.Duration(cfg.Router.DetectionInterval) * time.Second,
			PingInterval:       10,
			AvailabilityWindow: 24 * time.Hour,
		}),
		HestoriaCollector: collectors.NewHestoriaCollector(cfg.Hestoria.APIURL),
		WebAssets:         mustLoadWebAssets(),
		AllowPrivateIPs:   true, // Allow private IPs for test AdGuard server
	})
	router := s.Router()

	t.Run("GET returns empty list initially", func(t *testing.T) {
		req, _ := http.NewRequest("GET", "/api/v1/adguard/rewrites", nil)
		rr := httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusOK {
			t.Errorf("GET /rewrites returned %d, want 200", rr.Code)
		}
		var resp map[string]any
		if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
			t.Fatalf("Failed to unmarshal: %v", err)
		}
		rewritesList, ok := resp["rewrites"].([]any)
		if !ok {
			t.Fatalf("rewrites field missing or wrong type, got %T", resp["rewrites"])
		}
		if len(rewritesList) != 0 {
			t.Errorf("Expected empty rewrites list, got %v", rewritesList)
		}
	})

	t.Run("POST adds a new rewrite", func(t *testing.T) {
		body := `{"domain": "test.local", "answer": "192.168.1.100"}`
		req, _ := http.NewRequest("POST", "/api/v1/adguard/rewrites", strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		rr := httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusOK {
			t.Errorf("POST /rewrites returned %d, want 200", rr.Code)
		}
		var resp map[string]any
		if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
			t.Fatalf("Failed to unmarshal: %v", err)
		}
		if resp["message"] != "Rewrite added/updated successfully" {
			t.Errorf("Unexpected message: %v", resp["message"])
		}

		// Verify it was added to fake AdGuard
		if len(rewrites) != 1 {
			t.Errorf("Expected 1 rewrite in AdGuard, got %d", len(rewrites))
		}
		if rewrites[0]["domain"] != "test.local" || rewrites[0]["answer"] != "192.168.1.100" {
			t.Errorf("Rewrite mismatch: %v", rewrites[0])
		}
	})

	t.Run("POST is idempotent - same domain/answer returns success", func(t *testing.T) {
		body := `{"domain": "test.local", "answer": "192.168.1.100"}`
		req, _ := http.NewRequest("POST", "/api/v1/adguard/rewrites", strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		rr := httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusOK {
			t.Errorf("POST duplicate returned %d, want 200", rr.Code)
		}
		var resp map[string]any
		if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
			t.Fatalf("Failed to unmarshal: %v", err)
		}
		// Should indicate already exists
		if !strings.Contains(resp["message"].(string), "already exists") {
			t.Errorf("Expected 'already exists' message, got %v", resp["message"])
		}
	})

	t.Run("POST updates existing rewrite with new answer", func(t *testing.T) {
		body := `{"domain": "test.local", "answer": "192.168.1.101"}`
		req, _ := http.NewRequest("POST", "/api/v1/adguard/rewrites", strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		rr := httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusOK {
			t.Errorf("POST update returned %d, want 200", rr.Code)
		}
		var resp map[string]any
		if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
			t.Fatalf("Failed to unmarshal: %v", err)
		}
		if resp["message"] != "Rewrite added/updated successfully" {
			t.Errorf("Unexpected message: %v", resp["message"])
		}

		// Verify it was updated in fake AdGuard
		if len(rewrites) != 1 {
			t.Errorf("Expected 1 rewrite in AdGuard, got %d", len(rewrites))
		}
		if rewrites[0]["answer"] != "192.168.1.101" {
			t.Errorf("Rewrite not updated: %v", rewrites[0])
		}
	})

	t.Run("POST validates required fields", func(t *testing.T) {
		// Missing domain
		body := `{"answer": "192.168.1.100"}`
		req, _ := http.NewRequest("POST", "/api/v1/adguard/rewrites", strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		rr := httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusBadRequest {
			t.Errorf("POST missing domain returned %d, want 400", rr.Code)
		}

		// Missing answer
		body = `{"domain": "test.local"}`
		req, _ = http.NewRequest("POST", "/api/v1/adguard/rewrites", strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		rr = httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusBadRequest {
			t.Errorf("POST missing answer returned %d, want 400", rr.Code)
		}

		// Invalid domain
		body = `{"domain": "invalid", "answer": "192.168.1.100"}`
		req, _ = http.NewRequest("POST", "/api/v1/adguard/rewrites", strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		rr = httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusBadRequest {
			t.Errorf("POST invalid domain returned %d, want 400", rr.Code)
		}

		// Invalid answer (not an IP)
		body = `{"domain": "test.local", "answer": "not-an-ip"}`
		req, _ = http.NewRequest("POST", "/api/v1/adguard/rewrites", strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		rr = httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusBadRequest {
			t.Errorf("POST invalid answer returned %d, want 400", rr.Code)
		}
	})

	t.Run("DELETE removes a rewrite", func(t *testing.T) {
		// First add a rewrite
		rewrites = []map[string]string{{"domain": "to-delete.local", "answer": "10.0.0.1"}}

		req, _ := http.NewRequest("DELETE", "/api/v1/adguard/rewrites?domain=to-delete.local", nil)
		rr := httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusOK {
			t.Errorf("DELETE returned %d, want 200", rr.Code)
		}
		var resp map[string]any
		if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
			t.Fatalf("Failed to unmarshal: %v", err)
		}
		if resp["message"] != "Rewrite deleted successfully" {
			t.Errorf("Unexpected message: %v", resp["message"])
		}

		// Verify it was removed from fake AdGuard
		if len(rewrites) != 0 {
			t.Errorf("Expected 0 rewrites in AdGuard, got %d", len(rewrites))
		}
	})

	t.Run("DELETE returns 404 for non-existent domain", func(t *testing.T) {
		req, _ := http.NewRequest("DELETE", "/api/v1/adguard/rewrites?domain=nonexistent.local", nil)
		rr := httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusNotFound {
			t.Errorf("DELETE non-existent returned %d, want 404", rr.Code)
		}
	})

	t.Run("DELETE requires domain parameter", func(t *testing.T) {
		req, _ := http.NewRequest("DELETE", "/api/v1/adguard/rewrites", nil)
		rr := httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusBadRequest {
			t.Errorf("DELETE missing domain returned %d, want 400", rr.Code)
		}
	})

	t.Run("GET after modifications returns updated list", func(t *testing.T) {
		// Add a couple rewrites via POST
		rewrites = []map[string]string{
			{"domain": "a.local", "answer": "1.1.1.1"},
			{"domain": "b.local", "answer": "2.2.2.2"},
		}

		req, _ := http.NewRequest("GET", "/api/v1/adguard/rewrites", nil)
		rr := httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusOK {
			t.Errorf("GET returned %d, want 200", rr.Code)
		}
		var resp map[string]any
		if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
			t.Fatalf("Failed to unmarshal: %v", err)
		}
		rewritesList, ok := resp["rewrites"].([]any)
		if !ok {
			t.Fatal("rewrites field missing")
		}
		if len(rewritesList) != 2 {
			t.Errorf("Expected 2 rewrites, got %d", len(rewritesList))
		}
	})

	t.Run("Method not allowed for unsupported methods", func(t *testing.T) {
		req, _ := http.NewRequest("PUT", "/api/v1/adguard/rewrites", nil)
		rr := httptest.NewRecorder()
		router.ServeHTTP(rr, req)

		if rr.Code != http.StatusMethodNotAllowed {
			t.Errorf("PUT returned %d, want 405", rr.Code)
		}
		if rr.Header().Get("Allow") != "GET, POST, DELETE, OPTIONS" {
			t.Errorf("Allow header = %q, want \"GET, POST, DELETE, OPTIONS\"", rr.Header().Get("Allow"))
		}
	})
}
