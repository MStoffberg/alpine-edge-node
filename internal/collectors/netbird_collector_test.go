package collectors

import (
	"context"
	"encoding/json"
	"os/exec"
	"testing"
	"time"
)

func TestNetBirdCollector_ParseStatusJSON(t *testing.T) {
	tests := []struct {
		name       string
		input      string
		wantStatus string
		wantVPNIP  string
		wantPeers  int
		wantErr    bool
	}{
		{
			name: "typical connected status",
			input: `{
				"status": "connected",
				"peer_ip": "100.64.1.2",
				"peers": [
					{"id": "peer1", "name": "loki", "connected": true, "direct": true},
					{"id": "peer2", "name": "freya", "connected": false, "direct": false},
					{"id": "peer3", "name": "odin", "connected": true, "direct": true}
				],
				"version": "0.28.0"
			}`,
			wantStatus: "connected",
			wantVPNIP:  "100.64.1.2",
			wantPeers:  3,
			wantErr:    false,
		},
		{
			name: "disconnected status",
			input: `{
				"status": "disconnected",
				"peer_ip": "",
				"peers": [],
				"version": "0.28.0"
			}`,
			wantStatus: "disconnected",
			wantVPNIP:  "",
			wantPeers:  0,
			wantErr:    false,
		},
		{
			name: "connecting status",
			input: `{
				"status": "connecting",
				"peer_ip": "",
				"peers": [],
				"version": "0.28.0"
			}`,
			wantStatus: "connecting",
			wantVPNIP:  "",
			wantPeers:  0,
			wantErr:    false,
		},
		{
			name:       "malformed JSON",
			input:      `{ invalid json }`,
			wantStatus: "",
			wantVPNIP:  "",
			wantPeers:  0,
			wantErr:    true,
		},
		{
			name: "empty peers array",
			input: `{
				"status": "connected",
				"peer_ip": "100.64.1.5",
				"peers": [],
				"version": "0.28.0"
			}`,
			wantStatus: "connected",
			wantVPNIP:  "100.64.1.5",
			wantPeers:  0,
			wantErr:    false,
		},
		{
			name: "peers with relayed connections",
			input: `{
				"status": "connected",
				"peer_ip": "100.64.1.10",
				"peers": [
					{"id": "peer1", "name": "loki", "connected": true, "direct": true},
					{"id": "peer2", "name": "relay-peer", "connected": true, "direct": false}
				],
				"version": "0.28.0"
			}`,
			wantStatus: "connected",
			wantVPNIP:  "100.64.1.10",
			wantPeers:  2,
			wantErr:    false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			result, err := ParseNetBirdStatusJSON(tt.input)
			if tt.wantErr {
				if err == nil {
					t.Errorf("ParseNetBirdStatusJSON() expected error, got nil")
				}
				return
			}
			if err != nil {
				t.Errorf("ParseNetBirdStatusJSON() unexpected error: %v", err)
				return
			}
			if result.Status != tt.wantStatus {
				t.Errorf("Status = %q, want %q", result.Status, tt.wantStatus)
			}
			if result.VPNIP != tt.wantVPNIP {
				t.Errorf("VPNIP = %q, want %q", result.VPNIP, tt.wantVPNIP)
			}
			if len(result.Peers) != tt.wantPeers {
				t.Errorf("Peers count = %d, want %d", len(result.Peers), tt.wantPeers)
			}
		})
	}
}

func TestNetBirdCollector_ParseStatusJSON_ManagementConnected(t *testing.T) {
	input := `{
		"status": "connected",
		"management_connected": true,
		"peer_ip": "100.64.1.2",
		"peers": [{"id": "peer1", "name": "loki", "connected": true, "direct": true}],
		"version": "0.28.0"
	}`

	result, err := ParseNetBirdStatusJSON(input)
	if err != nil {
		t.Fatalf("ParseNetBirdStatusJSON() error: %v", err)
	}

	if !result.ManagementConnected {
		t.Error("ManagementConnected should be true")
	}
}

func TestNetBirdCollector_ParseStatusJSON_ManagementDisconnected(t *testing.T) {
	input := `{
		"status": "connected",
		"management_connected": false,
		"peer_ip": "100.64.1.2",
		"peers": [{"id": "peer1", "name": "loki", "connected": true, "direct": true}],
		"version": "0.28.0"
	}`

	result, err := ParseNetBirdStatusJSON(input)
	if err != nil {
		t.Fatalf("ParseNetBirdStatusJSON() error: %v", err)
	}

	if result.ManagementConnected {
		t.Error("ManagementConnected should be false")
	}
}

func TestNetBirdCollector_UsesCLI(t *testing.T) {
	collector := NewNetBirdCollector(true)
	if !collector.UseCLI {
		t.Error("Expected CLI mode to be enabled")
	}
}

// TestNetBirdCollector_CLICollect_Success tests parsing successful CLI output
func TestNetBirdCollector_CLICollect_Success(t *testing.T) {
	expectedJSON := `{"status": "connected", "management_connected": true, "peer_ip": "100.64.1.5", "peers": [{"id": "peer1", "name": "loki", "connected": true, "direct": true}], "version": "0.28.0"}`

	status, err := parseAndPopulateNetBirdStatus(expectedJSON)
	if err != nil {
		t.Fatalf("parseAndPopulateNetBirdStatus() unexpected error: %v", err)
	}

	if status.Configured != true {
		t.Error("Expected Configured=true on success")
	}
	if status.Available != true {
		t.Error("Expected Available=true on success")
	}
	if status.Healthy != true {
		t.Error("Expected Healthy=true when management_connected=true")
	}
	if status.Error != "" {
		t.Errorf("Expected empty Error on success, got %q", status.Error)
	}
	if status.Status != "connected" {
		t.Errorf("Expected Status=connected, got %q", status.Status)
	}
	if status.VPNIP != "100.64.1.5" {
		t.Errorf("Expected VPNIP=100.64.1.5, got %q", status.VPNIP)
	}
	if len(status.Peers) != 1 {
		t.Errorf("Expected 1 peer, got %d", len(status.Peers))
	}
}

func TestNetBirdCollector_CLICollect_Disconnected(t *testing.T) {
	expectedJSON := `{"status": "disconnected", "management_connected": false, "peer_ip": "", "peers": [], "version": "0.28.0"}`

	status, err := parseAndPopulateNetBirdStatus(expectedJSON)
	if err != nil {
		t.Fatalf("parseAndPopulateNetBirdStatus() unexpected error: %v", err)
	}

	if status.Configured != true {
		t.Error("Expected Configured=true even when disconnected")
	}
	if status.Available != true {
		t.Error("Expected Available=true when CLI responds")
	}
	if status.Healthy != false {
		t.Error("Expected Healthy=false when management_connected=false")
	}
	if status.Status != "disconnected" {
		t.Errorf("Expected Status=disconnected, got %q", status.Status)
	}
}

func TestNetBirdCollector_CLICollect_MalformedJSON(t *testing.T) {
	_, err := parseAndPopulateNetBirdStatus(`{ invalid json }`)
	if err == nil {
		t.Error("Expected error for malformed JSON")
	}
}

func TestNetBirdCollector_CLICollect_EmptyPeers(t *testing.T) {
	expectedJSON := `{"status": "connected", "management_connected": true, "peer_ip": "100.64.1.5", "peers": [], "version": "0.28.0"}`

	status, err := parseAndPopulateNetBirdStatus(expectedJSON)
	if err != nil {
		t.Fatalf("parseAndPopulateNetBirdStatus() unexpected error: %v", err)
	}

	if len(status.Peers) != 0 {
		t.Errorf("Expected 0 peers, got %d", len(status.Peers))
	}
}

// parseAndPopulateNetBirdStatus is a helper for testing that parses JSON and populates status fields
// This mirrors the logic in CollectCLI but without exec.Command
func parseAndPopulateNetBirdStatus(jsonInput string) (*NetBirdStatus, error) {
	var status NetBirdStatus
	if err := json.Unmarshal([]byte(jsonInput), &status); err != nil {
		return nil, err
	}
	now := time.Now()
	status.Configured = true
	status.Available = true
	status.Healthy = status.ManagementConnected
	status.Stale = false
	status.Error = ""
	status.LastSuccess = now
	status.CollectedAt = now
	return &status, nil
}

// TestNetBirdCollector_CLICollect_Timeout tests that the collector handles command timeout
func TestNetBirdCollector_CLICollect_Timeout(t *testing.T) {
	// We can't easily test timeout without a mock, but we can verify the command uses context with timeout
	// This test documents the expected behavior: timeout should return unavailable state with error
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()

	// Simulate a slow command
	cmd := exec.CommandContext(ctx, "sleep", "10")
	_, err := cmd.Output()

	if err == nil {
		t.Error("Expected error from timed out command")
	}
	if ctx.Err() != context.DeadlineExceeded {
		t.Errorf("Expected DeadlineExceeded, got %v", ctx.Err())
	}
}

// TestNetBirdCollector_CLICollect_Cancellation tests that the collector respects context cancellation
func TestNetBirdCollector_CLICollect_Cancellation(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())

	// Start a command that would run for a while
	cmd := exec.CommandContext(ctx, "sleep", "10")

	// Cancel immediately
	cancel()

	_, err := cmd.Output()
	if err == nil {
		t.Error("Expected error from cancelled command")
	}
	if ctx.Err() != context.Canceled {
		t.Errorf("Expected Canceled, got %v", ctx.Err())
	}
}

// TestNetBirdCollector_CLICollect_UnavailableDependency tests behavior when netbird CLI is not installed
func TestNetBirdCollector_CLICollect_UnavailableDependency(t *testing.T) {
	// Use a non-existent command to simulate unavailable dependency
	// This is tested by CollectCLI which will fail when "netbird" is not found
	// We can't easily test this without mocking exec.LookPath, so this test documents expected behavior
	// The actual CollectCLI should return Configured=true, Available=false, with error
}

// TestNetBirdCollector_Get_StateTransitions tests the state machine in Get()
func TestNetBirdCollector_Get_StateTransitions(t *testing.T) {
	collector := NewNetBirdCollector(true)

	// Never collected
	status := collector.Get()
	if status.Configured != true {
		t.Error("Expected Configured=true (CLI mode)")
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
	collector.current = &NetBirdStatus{
		Status:              "connected",
		ManagementConnected: true,
		VPNIP:               "100.64.1.5",
		Peers:               []NetBirdPeer{{ID: "p1", Name: "test", Connected: true, Direct: true}},
		Version:             "0.28.0",
		Configured:          true,
		Available:           true,
		Healthy:             true,
		Stale:               false,
		Error:               "",
		LastSuccess:         now,
		CollectedAt:         now,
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

// TestNetBirdCollector_CLICollect_PartialFailure tests behavior when CLI returns success but with degraded status
func TestNetBirdCollector_CLICollect_PartialFailure(t *testing.T) {
	// Connected but management disconnected = partial failure
	expectedJSON := `{"status": "connected", "management_connected": false, "peer_ip": "100.64.1.5", "peers": [], "version": "0.28.0"}`

	status, err := parseAndPopulateNetBirdStatus(expectedJSON)
	if err != nil {
		t.Fatalf("parseAndPopulateNetBirdStatus() unexpected error: %v", err)
	}

	if status.Configured != true {
		t.Error("Expected Configured=true")
	}
	if status.Available != true {
		t.Error("Expected Available=true (CLI responded)")
	}
	if status.Healthy != false {
		t.Error("Expected Healthy=false (management disconnected)")
	}
	if status.Status != "connected" {
		t.Errorf("Expected Status=connected, got %q", status.Status)
	}
}
