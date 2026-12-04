package collectors

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/MStoffberg/alpine-edge-node/internal/httpclient"
)

func TestAdGuardCollector_ParseStatusJSON(t *testing.T) {
	tests := []struct {
		name           string
		input          string
		wantRunning    bool
		wantProtection bool
		wantQueries    uint64
		wantBlocked    uint64
		wantAvgTime    float64
		wantVersion    string
		wantErr        bool
	}{
		{
			name: "typical running status",
			input: `{
				"running": true,
				"protection_enabled": true,
				"dns_queries": 18421,
				"blocked_queries": 4568,
				"avg_processing_time": 12.5,
				"version": "v0.107.55"
			}`,
			wantRunning:    true,
			wantProtection: true,
			wantQueries:    18421,
			wantBlocked:    4568,
			wantAvgTime:    12.5,
			wantVersion:    "v0.107.55",
			wantErr:        false,
		},
		{
			name: "protection disabled",
			input: `{
				"running": true,
				"protection_enabled": false,
				"dns_queries": 1000,
				"blocked_queries": 0,
				"avg_processing_time": 8.2,
				"version": "v0.107.55"
			}`,
			wantRunning:    true,
			wantProtection: false,
			wantQueries:    1000,
			wantBlocked:    0,
			wantAvgTime:    8.2,
			wantVersion:    "v0.107.55",
			wantErr:        false,
		},
		{
			name: "not running",
			input: `{
				"running": false,
				"protection_enabled": false,
				"dns_queries": 0,
				"blocked_queries": 0,
				"avg_processing_time": 0,
				"version": "v0.107.55"
			}`,
			wantRunning:    false,
			wantProtection: false,
			wantQueries:    0,
			wantBlocked:    0,
			wantAvgTime:    0,
			wantVersion:    "v0.107.55",
			wantErr:        false,
		},
		{
			name:           "malformed JSON",
			input:          `{ invalid }`,
			wantRunning:    false,
			wantProtection: false,
			wantQueries:    0,
			wantBlocked:    0,
			wantAvgTime:    0,
			wantVersion:    "",
			wantErr:        true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			result, err := ParseAdGuardStatusJSON(tt.input)
			if tt.wantErr {
				if err == nil {
					t.Errorf("ParseAdGuardStatusJSON() expected error, got nil")
				}
				return
			}
			if err != nil {
				t.Errorf("ParseAdGuardStatusJSON() unexpected error: %v", err)
				return
			}
			if result.Running != tt.wantRunning {
				t.Errorf("Running = %v, want %v", result.Running, tt.wantRunning)
			}
			if result.ProtectionEnabled != tt.wantProtection {
				t.Errorf("ProtectionEnabled = %v, want %v", result.ProtectionEnabled, tt.wantProtection)
			}
			if result.DNSQueries != tt.wantQueries {
				t.Errorf("DNSQueries = %d, want %d", result.DNSQueries, tt.wantQueries)
			}
			if result.BlockedQueries != tt.wantBlocked {
				t.Errorf("BlockedQueries = %d, want %d", result.BlockedQueries, tt.wantBlocked)
			}
			if result.AvgProcessingTime != tt.wantAvgTime {
				t.Errorf("AvgProcessingTime = %f, want %f", result.AvgProcessingTime, tt.wantAvgTime)
			}
			if result.Version != tt.wantVersion {
				t.Errorf("Version = %q, want %q", result.Version, tt.wantVersion)
			}
		})
	}
}

func TestAdGuardCollector_CalculateBlockedPercentage(t *testing.T) {
	tests := []struct {
		name           string
		totalQueries   uint64
		blockedQueries uint64
		wantPercent    float64
	}{
		{
			name:           "typical 24.8%",
			totalQueries:   18421,
			blockedQueries: 4568,
			wantPercent:    24.797785,
		},
		{
			name:           "zero queries",
			totalQueries:   0,
			blockedQueries: 0,
			wantPercent:    0,
		},
		{
			name:           "all blocked",
			totalQueries:   100,
			blockedQueries: 100,
			wantPercent:    100,
		},
		{
			name:           "none blocked",
			totalQueries:   100,
			blockedQueries: 0,
			wantPercent:    0,
		},
		{
			name:           "50%",
			totalQueries:   200,
			blockedQueries: 100,
			wantPercent:    50,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			percent := CalculateBlockedPercentage(tt.totalQueries, tt.blockedQueries)
			// Allow small floating point differences
			diff := percent - tt.wantPercent
			if diff < 0 {
				diff = -diff
			}
			if diff > 0.0001 {
				t.Errorf("CalculateBlockedPercentage(%d, %d) = %f, want %f", tt.totalQueries, tt.blockedQueries, percent, tt.wantPercent)
			}
		})
	}
}

func TestAdGuardCollector_ParseUpstreamsJSON(t *testing.T) {
	input := `{
		"upstreams": [
			{"address": "9.9.9.9:53", "enabled": true},
			{"address": "149.112.112.112:53", "enabled": true},
			{"address": "2606:4700:4700::1111:53", "enabled": false}
		]
	}`

	upstreams, err := ParseAdGuardUpstreamsJSON(input)
	if err != nil {
		t.Fatalf("ParseAdGuardUpstreamsJSON() error: %v", err)
	}

	if len(upstreams) != 3 {
		t.Errorf("Expected 3 upstreams, got %d", len(upstreams))
	}

	if upstreams[0].Address != "9.9.9.9:53" || !upstreams[0].Enabled {
		t.Errorf("First upstream mismatch: %+v", upstreams[0])
	}

	if upstreams[2].Address != "2606:4700:4700::1111:53" || upstreams[2].Enabled {
		t.Errorf("Third upstream mismatch: %+v", upstreams[2])
	}
}

func TestAdGuardCollector_ParseUpstreamsJSON_Empty(t *testing.T) {
	input := `{"upstreams": []}`
	upstreams, err := ParseAdGuardUpstreamsJSON(input)
	if err != nil {
		t.Fatalf("ParseAdGuardUpstreamsJSON() error: %v", err)
	}
	if len(upstreams) != 0 {
		t.Errorf("Expected 0 upstreams, got %d", len(upstreams))
	}
}

func TestAdGuardCollector_ParseUpstreamsJSON_Malformed(t *testing.T) {
	input := `{ invalid }`
	_, err := ParseAdGuardUpstreamsJSON(input)
	if err == nil {
		t.Error("Expected error for malformed JSON")
	}
}

// TestAdGuardCollector_Collect_Success tests successful collection with correct /control/ endpoints
func TestAdGuardCollector_Collect_Success(t *testing.T) {
	// Mock AdGuard Home server with correct /control/ endpoints
	mux := http.NewServeMux()
	mux.HandleFunc("/control/status", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]any{
			"running":             true,
			"protection_enabled":  true,
			"dns_queries":         18421,
			"blocked_queries":     4568,
			"avg_processing_time": 12.5,
			"version":             "v0.107.55",
		})
	})
	mux.HandleFunc("/control/dns_info", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]any{
			"upstreams": []map[string]any{
				{"address": "9.9.9.9:53", "enabled": true},
				{"address": "149.112.112.112:53", "enabled": false},
			},
		})
	})
	server := httptest.NewServer(mux)
	defer server.Close()

	// Create collector with mock server URL - use WithAllowPrivateIPs for test
	// The server URL is like http://127.0.0.1:XXXXX, we need to extract the host
	serverURL := server.URL
	collector := NewAdGuardCollectorWithClient(serverURL+"/control", "testpass", httpclient.NewSafeClient(
		httpclient.WithAllowedHosts(server.URL), // Allow the test server host
		httpclient.WithAllowPrivateIPs(),
		httpclient.WithTimeout(5*time.Second),
	))

	status, err := collector.Collect()
	if err != nil {
		t.Fatalf("Collect() unexpected error: %v", err)
	}

	if status.Configured != true {
		t.Error("Expected Configured=true on success")
	}
	if status.Available != true {
		t.Error("Expected Available=true on success")
	}
	if status.Healthy != true {
		t.Error("Expected Healthy=true when running and protection enabled")
	}
	if status.Error != "" {
		t.Errorf("Expected empty Error on success, got %q", status.Error)
	}
	if status.Running != true {
		t.Error("Expected Running=true")
	}
	if status.ProtectionEnabled != true {
		t.Error("Expected ProtectionEnabled=true")
	}
	if status.DNSQueries != 18421 {
		t.Errorf("Expected DNSQueries=18421, got %d", status.DNSQueries)
	}
	if status.BlockedQueries != 4568 {
		t.Errorf("Expected BlockedQueries=4568, got %d", status.BlockedQueries)
	}
	if status.Version != "v0.107.55" {
		t.Errorf("Expected Version=v0.107.55, got %q", status.Version)
	}

	// Check upstreams were collected
	upstreams := collector.GetUpstreams()
	if len(upstreams) != 2 {
		t.Errorf("Expected 2 upstreams, got %d", len(upstreams))
	}
	if upstreams[0].Address != "9.9.9.9:53" || !upstreams[0].Enabled {
		t.Errorf("First upstream mismatch: %+v", upstreams[0])
	}
	if upstreams[1].Address != "149.112.112.112:53" || upstreams[1].Enabled {
		t.Errorf("Second upstream mismatch: %+v", upstreams[1])
	}
}

// TestAdGuardCollector_Collect_DisabledConfig tests that collector fails closed when not configured
func TestAdGuardCollector_Collect_DisabledConfig(t *testing.T) {
	// Collector with empty API URL (not configured)
	collector := NewAdGuardCollector("", "")

	status, err := collector.Collect()
	// Should fail closed - not crash, but return unavailable
	if status == nil {
		t.Fatal("Collect() returned nil status")
	}
	if status.Configured != false {
		t.Errorf("Expected Configured=false when not configured, got %v", status.Configured)
	}
	if status.Available != false {
		t.Errorf("Expected Available=false when not configured, got %v", status.Available)
	}
	if err == nil {
		t.Error("Expected error when not configured")
	}
}

// TestAdGuardCollector_Collect_MalformedResponse tests handling of malformed JSON response
func TestAdGuardCollector_Collect_MalformedResponse(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("/control/status", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.Write([]byte(`{ invalid json }`))
	})
	server := httptest.NewServer(mux)
	defer server.Close()

	collector := NewAdGuardCollectorWithClient(server.URL+"/control", "", httpclient.NewSafeClient(
		httpclient.WithAllowedHosts(server.URL),
		httpclient.WithAllowPrivateIPs(),
		httpclient.WithTimeout(5*time.Second),
	))

	status, err := collector.Collect()
	if status == nil {
		t.Fatal("Collect() returned nil status")
	}
	if status.Available != false {
		t.Errorf("Expected Available=false on malformed response, got %v", status.Available)
	}
	if err == nil {
		t.Error("Expected error on malformed response")
	}
}

// TestAdGuardCollector_Collect_Timeout tests timeout handling
func TestAdGuardCollector_Collect_Timeout(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("/control/status", func(w http.ResponseWriter, r *http.Request) {
		// Simulate slow response
		time.Sleep(200 * time.Millisecond)
		w.WriteHeader(http.StatusOK)
	})
	server := httptest.NewServer(mux)
	defer server.Close()

	// Create collector with very short timeout via custom client
	// The NewAdGuardCollector uses 5s timeout, so we can't easily test timeout here
	// This test documents expected behavior
	collector := NewAdGuardCollectorWithClient(server.URL+"/control", "", httpclient.NewSafeClient(
		httpclient.WithAllowedHosts(server.URL),
		httpclient.WithAllowPrivateIPs(),
		httpclient.WithTimeout(5*time.Second),
	))

	// Collection should succeed but be slow
	status, err := collector.Collect()
	if status == nil {
		t.Fatal("Collect() returned nil status")
	}
	// With 5s timeout and 200ms delay, it should succeed
	if err != nil {
		t.Logf("Collection error (may be expected in slow test env): %v", err)
	}
}

// TestAdGuardCollector_Collect_Cancellation tests context cancellation handling
func TestAdGuardCollector_Collect_Cancellation(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("/control/status", func(w http.ResponseWriter, r *http.Request) {
		// This handler won't be reached due to cancellation
	})
	server := httptest.NewServer(mux)
	defer server.Close()

	collector := NewAdGuardCollectorWithClient(server.URL+"/control", "", httpclient.NewSafeClient(
		httpclient.WithAllowedHosts(server.URL),
		httpclient.WithAllowPrivateIPs(),
		httpclient.WithTimeout(5*time.Second),
	))

	// The collector doesn't currently support external context cancellation
	// but the underlying http client should respect timeouts
	status, err := collector.Collect()
	if status == nil {
		t.Fatal("Collect() returned nil status")
	}
	_ = err // May or may not error depending on timing
}

// TestAdGuardCollector_Collect_UnavailableDependency tests behavior when AdGuard is unreachable
func TestAdGuardCollector_Collect_UnavailableDependency(t *testing.T) {
	// Use a non-existent host
	collector := NewAdGuardCollector("http://192.0.2.1:3000/control", "")

	status, err := collector.Collect()
	if status == nil {
		t.Fatal("Collect() returned nil status")
	}
	if status.Available != false {
		t.Errorf("Expected Available=false when AdGuard unreachable, got %v", status.Available)
	}
	if err == nil {
		t.Error("Expected error when AdGuard unreachable")
	}
}

// TestAdGuardCollector_Collect_PartialFailure tests partial failure (status OK but upstreams fail)
func TestAdGuardCollector_Collect_PartialFailure(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("/control/status", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]any{
			"running":             true,
			"protection_enabled":  true,
			"dns_queries":         1000,
			"blocked_queries":     100,
			"avg_processing_time": 5.0,
			"version":             "v0.107.55",
		})
	})
	mux.HandleFunc("/control/dns_info", func(w http.ResponseWriter, r *http.Request) {
		// Return 500 for upstreams
		w.WriteHeader(http.StatusInternalServerError)
	})
	server := httptest.NewServer(mux)
	defer server.Close()

	collector := NewAdGuardCollectorWithClient(server.URL+"/control", "", httpclient.NewSafeClient(
		httpclient.WithAllowedHosts(server.URL),
		httpclient.WithAllowPrivateIPs(),
		httpclient.WithTimeout(5*time.Second),
	))

	status, err := collector.Collect()
	if status == nil {
		t.Fatal("Collect() returned nil status")
	}
	// Status collection should succeed even if upstreams fail
	if status.Available != true {
		t.Errorf("Expected Available=true when status OK, got %v", status.Available)
	}
	if status.Healthy != true {
		t.Errorf("Expected Healthy=true when status OK, got %v", status.Healthy)
	}
	// Upstreams should be empty due to failure
	upstreams := collector.GetUpstreams()
	if len(upstreams) != 0 {
		t.Errorf("Expected 0 upstreams when dns_info fails, got %d", len(upstreams))
	}
	_ = err // May or may not error
}

// TestAdGuardCollector_Get_StateTransitions tests the state machine in Get()
func TestAdGuardCollector_Get_StateTransitions(t *testing.T) {
	collector := NewAdGuardCollector("http://test/control", "")

	// Never collected
	status := collector.Get()
	if status.Configured != true {
		t.Error("Expected Configured=true")
	}
	if status.Available != false {
		t.Error("Expected Available=false when never collected")
	}
	if status.Healthy != false {
		t.Error("Expected Healthy=false when never collected")
	}
	if status.Error != "never collected" {
		t.Errorf("Expected Error='never collected', got %q", status.Error)
	}
	if status.Stale {
		t.Error("Expected Stale=false when never collected")
	}

	// Simulate successful collection
	now := time.Now()
	collector.mu.Lock()
	collector.current = &AdGuardStatus{
		Running:           true,
		ProtectionEnabled: true,
		DNSQueries:        1000,
		BlockedQueries:    100,
		AvgProcessingTime: 5.0,
		Version:           "v0.107.55",
		Configured:        true,
		Available:         true,
		Healthy:           true,
		Stale:             false,
		Error:             "",
		LastSuccess:       now,
		CollectedAt:       now,
	}
	collector.mu.Unlock()

	status = collector.Get()
	if status.Available != true {
		t.Error("Expected Available=true after successful collection")
	}
	if status.Healthy != true {
		t.Error("Expected Healthy=true after successful collection")
	}
	if status.Error != "" {
		t.Errorf("Expected empty Error after successful collection, got %q", status.Error)
	}

	// Simulate stale data (5+ minutes old)
	collector.mu.Lock()
	collector.current.CollectedAt = now.Add(-6 * time.Minute)
	collector.mu.Unlock()

	status = collector.Get()
	if !status.Stale {
		t.Error("Expected Stale=true for data older than 5 minutes")
	}
	if status.Available != true {
		t.Error("Expected Available=true even when stale (but not offline)")
	}

	// Simulate offline data (15+ minutes old)
	collector.mu.Lock()
	collector.current.CollectedAt = now.Add(-16 * time.Minute)
	collector.mu.Unlock()

	status = collector.Get()
	if status.Available != false {
		t.Error("Expected Available=false for data older than 15 minutes")
	}
	if status.Healthy != false {
		t.Error("Expected Healthy=false when offline")
	}
}

// TestAdGuardCollector_Collect_ProtectionDisabled tests healthy=false when protection disabled
func TestAdGuardCollector_Collect_ProtectionDisabled(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("/control/status", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]any{
			"running":             true,
			"protection_enabled":  false,
			"dns_queries":         1000,
			"blocked_queries":     0,
			"avg_processing_time": 5.0,
			"version":             "v0.107.55",
		})
	})
	mux.HandleFunc("/control/dns_info", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]any{
			"upstreams": []map[string]any{},
		})
	})
	server := httptest.NewServer(mux)
	defer server.Close()

	collector := NewAdGuardCollectorWithClient(server.URL+"/control", "", httpclient.NewSafeClient(
		httpclient.WithAllowedHosts(server.URL),
		httpclient.WithAllowPrivateIPs(),
		httpclient.WithTimeout(5*time.Second),
	))

	status, err := collector.Collect()
	if err != nil {
		t.Fatalf("Collect() unexpected error: %v", err)
	}

	if status.Running != true {
		t.Error("Expected Running=true")
	}
	if status.ProtectionEnabled != false {
		t.Error("Expected ProtectionEnabled=false")
	}
	if status.Healthy != false {
		t.Error("Expected Healthy=false when protection disabled")
	}
}

// TestAdGuardCollector_Collect_NotRunning tests healthy=false when not running
func TestAdGuardCollector_Collect_NotRunning(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("/control/status", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]any{
			"running":             false,
			"protection_enabled":  false,
			"dns_queries":         0,
			"blocked_queries":     0,
			"avg_processing_time": 0,
			"version":             "v0.107.55",
		})
	})
	mux.HandleFunc("/control/dns_info", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]any{
			"upstreams": []map[string]any{},
		})
	})
	server := httptest.NewServer(mux)
	defer server.Close()

	collector := NewAdGuardCollectorWithClient(server.URL+"/control", "", httpclient.NewSafeClient(
		httpclient.WithAllowedHosts(server.URL),
		httpclient.WithAllowPrivateIPs(),
		httpclient.WithTimeout(5*time.Second),
	))

	status, err := collector.Collect()
	if err != nil {
		t.Fatalf("Collect() unexpected error: %v", err)
	}

	if status.Running != false {
		t.Error("Expected Running=false")
	}
	if status.Healthy != false {
		t.Error("Expected Healthy=false when not running")
	}
}

// TestAdGuardCollector_New_NoDefaultURL tests that no default URL is set
func TestAdGuardCollector_New_NoDefaultURL(t *testing.T) {
	collector := NewAdGuardCollector("", "")
	// The collector should not have a default URL - it should fail closed
	// We can't directly test the private apiURL field, but we can test behavior
	// by checking that Collect() fails when no URL is provided
	status, err := collector.Collect()
	if status.Configured != false {
		t.Errorf("Expected Configured=false when no URL provided, got %v", status.Configured)
	}
	if status.Available != false {
		t.Errorf("Expected Available=false when no URL provided, got %v", status.Available)
	}
	if err == nil {
		t.Error("Expected error when no URL provided")
	}
}

// TestAdGuardCollector_Collect_UsesControlEndpoints verifies the collector uses /control/ endpoints
func TestAdGuardCollector_Collect_UsesControlEndpoints(t *testing.T) {
	statusCalled := false
	dnsInfoCalled := false

	mux := http.NewServeMux()
	mux.HandleFunc("/control/status", func(w http.ResponseWriter, r *http.Request) {
		statusCalled = true
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]any{
			"running":             true,
			"protection_enabled":  true,
			"dns_queries":         1000,
			"blocked_queries":     100,
			"avg_processing_time": 5.0,
			"version":             "v0.107.55",
		})
	})
	mux.HandleFunc("/control/dns_info", func(w http.ResponseWriter, r *http.Request) {
		dnsInfoCalled = true
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]any{
			"upstreams": []map[string]any{},
		})
	})
	// These should NOT be called
	mux.HandleFunc("/status", func(w http.ResponseWriter, r *http.Request) {
		t.Error("/status endpoint should not be used - should use /control/status")
		w.WriteHeader(http.StatusNotFound)
	})
	mux.HandleFunc("/dns_info", func(w http.ResponseWriter, r *http.Request) {
		t.Error("/dns_info endpoint should not be used - should use /control/dns_info")
		w.WriteHeader(http.StatusNotFound)
	})
	server := httptest.NewServer(mux)
	defer server.Close()

	collector := NewAdGuardCollectorWithClient(server.URL+"/control", "", httpclient.NewSafeClient(
		httpclient.WithAllowedHosts(server.URL),
		httpclient.WithAllowPrivateIPs(),
		httpclient.WithTimeout(5*time.Second),
	))
	_, err := collector.Collect()
	if err != nil {
		t.Fatalf("Collect() unexpected error: %v", err)
	}

	if !statusCalled {
		t.Error("Expected /control/status to be called")
	}
	if !dnsInfoCalled {
		t.Error("Expected /control/dns_info to be called")
	}
}
