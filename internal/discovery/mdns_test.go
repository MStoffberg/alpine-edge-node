package discovery

import (
	"testing"
	"time"
)

// TestMDNS_ParseServiceRecord tests parsing of mDNS service records.
func TestMDNS_ParseServiceRecord(t *testing.T) {
	tests := []struct {
		name          string
		serviceType   string
		hostname      string
		port          int
		txtRecords    map[string]string
		wantName      string
		wantHostname  string
		wantPort      int
		wantHouseName string
		wantNodeType  string
		wantErr       bool
	}{
		{
			name:        "standard edge node",
			serviceType: "_edge-node._tcp.local",
			hostname:    "edge-house1.local",
			port:        8080,
			txtRecords: map[string]string{
				"house":   "House 1",
				"type":    "edge",
				"version": "1.0.0",
			},
			wantName:      "edge-house1",
			wantHostname:  "edge-house1.local",
			wantPort:      8080,
			wantHouseName: "House 1",
			wantNodeType:  "edge",
			wantErr:       false,
		},
		{
			name:        "edge node with custom domain",
			serviceType: "_edge-node._tcp.local",
			hostname:    "edge-house2.local",
			port:        8080,
			txtRecords: map[string]string{
				"house":   "House 2",
				"type":    "edge",
				"domain":  "edge.house2.arpa",
				"version": "1.0.0",
			},
			wantName:      "edge-house2",
			wantHostname:  "edge-house2.local",
			wantPort:      8080,
			wantHouseName: "House 2",
			wantNodeType:  "edge",
			wantErr:       false,
		},
		{
			name:        "router advertisement",
			serviceType: "_edge-router._tcp.local",
			hostname:    "router-house1.local",
			port:        80,
			txtRecords: map[string]string{
				"house":        "House 1",
				"type":         "router",
				"model":        "ER-X",
				"manufacturer": "Ubiquiti",
				"version":      "1.0.0",
			},
			wantName:      "router-house1",
			wantHostname:  "router-house1.local",
			wantPort:      80,
			wantHouseName: "House 1",
			wantNodeType:  "router",
			wantErr:       false,
		},
		{
			name:        "missing house name",
			serviceType: "_edge-node._tcp.local",
			hostname:    "edge-unknown.local",
			port:        8080,
			txtRecords: map[string]string{
				"type": "edge",
			},
			wantName:      "edge-unknown",
			wantHostname:  "edge-unknown.local",
			wantPort:      8080,
			wantHouseName: "",
			wantNodeType:  "edge",
			wantErr:       false,
		},
		{
			name:        "malformed service type",
			serviceType: "_invalid._tcp.local",
			hostname:    "edge.local",
			port:        8080,
			txtRecords:  map[string]string{},
			wantName:    "",
			wantErr:     true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			result, err := ParseMDNSServiceRecord(tt.serviceType, tt.hostname, tt.port, tt.txtRecords)
			if tt.wantErr {
				if err == nil {
					t.Errorf("ParseMDNSServiceRecord() expected error, got nil")
				}
				return
			}
			if err != nil {
				t.Errorf("ParseMDNSServiceRecord() unexpected error: %v", err)
				return
			}
			if result.Name != tt.wantName {
				t.Errorf("Name = %q, want %q", result.Name, tt.wantName)
			}
			if result.Hostname != tt.wantHostname {
				t.Errorf("Hostname = %q, want %q", result.Hostname, tt.wantHostname)
			}
			if result.Port != tt.wantPort {
				t.Errorf("Port = %d, want %d", result.Port, tt.wantPort)
			}
			if result.HouseName != tt.wantHouseName {
				t.Errorf("HouseName = %q, want %q", result.HouseName, tt.wantHouseName)
			}
			if result.NodeType != tt.wantNodeType {
				t.Errorf("NodeType = %q, want %q", result.NodeType, tt.wantNodeType)
			}
		})
	}
}

// TestMDNS_FilterEdgeServices tests filtering of edge/router services.
func TestMDNS_FilterEdgeServices(t *testing.T) {
	services := []MDNSService{
		{Name: "edge-house1", Hostname: "edge-house1.local", Port: 8080, NodeType: "edge", HouseName: "House 1"},
		{Name: "edge-house2", Hostname: "edge-house2.local", Port: 8080, NodeType: "edge", HouseName: "House 2"},
		{Name: "router-house1", Hostname: "router-house1.local", Port: 80, NodeType: "router", HouseName: "House 1"},
		{Name: "random-printer", Hostname: "printer.local", Port: 631, NodeType: "printer", HouseName: ""},
		{Name: "edge-house3", Hostname: "edge-house3.local", Port: 8080, NodeType: "edge", HouseName: "House 3"},
	}

	edgeServices := FilterEdgeServices(services)
	if len(edgeServices) != 4 {
		t.Errorf("FilterEdgeServices() = %d, want 4", len(edgeServices))
	}
	for _, svc := range edgeServices {
		if svc.NodeType != "edge" && svc.NodeType != "router" {
			t.Errorf("Unexpected node type in filtered: %s", svc.NodeType)
		}
	}
}

// TestMDNS_ServiceStaleness tests staleness detection of services.
func TestMDNS_ServiceStaleness(t *testing.T) {
	now := time.Date(2026, 11, 28, 12, 0, 0, 0, time.UTC)

	tests := []struct {
		name      string
		lastSeen  time.Time
		maxAge    time.Duration
		wantStale bool
	}{
		{
			name:      "fresh service",
			lastSeen:  now.Add(-30 * time.Second),
			maxAge:    60 * time.Second,
			wantStale: false,
		},
		{
			name:      "stale service",
			lastSeen:  now.Add(-120 * time.Second),
			maxAge:    60 * time.Second,
			wantStale: true,
		},
		{
			name:      "exactly at boundary",
			lastSeen:  now.Add(-60 * time.Second),
			maxAge:    60 * time.Second,
			wantStale: true, // boundary is stale
		},
		{
			name:      "very old service",
			lastSeen:  now.Add(-24 * time.Hour),
			maxAge:    60 * time.Second,
			wantStale: true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			svc := MDNSService{Name: "test", LastSeen: tt.lastSeen}
			stale := IsStale(svc, tt.maxAge, now)
			if stale != tt.wantStale {
				t.Errorf("IsStale(%v, %v) = %v, want %v", tt.lastSeen, tt.maxAge, stale, tt.wantStale)
			}
		})
	}
}

// TestMDNS_DeduplicateServices tests deduplication of services by name.
func TestMDNS_DeduplicateServices(t *testing.T) {
	services := []MDNSService{
		{Name: "edge-house1", Hostname: "edge-house1.local", Port: 8080, NodeType: "edge", HouseName: "House 1", LastSeen: time.Now().Add(-10 * time.Second)},
		{Name: "edge-house1", Hostname: "edge-house1.local", Port: 8080, NodeType: "edge", HouseName: "House 1", LastSeen: time.Now().Add(-5 * time.Second)}, // newer
		{Name: "edge-house2", Hostname: "edge-house2.local", Port: 8080, NodeType: "edge", HouseName: "House 2", LastSeen: time.Now()},
		{Name: "router-house1", Hostname: "router-house1.local", Port: 80, NodeType: "router", HouseName: "House 1", LastSeen: time.Now().Add(-30 * time.Second)},
	}

	deduped := DeduplicateServices(services)
	if len(deduped) != 3 {
		t.Errorf("DeduplicateServices() = %d, want 3", len(deduped))
	}

	// Check the deduplicated edge-house1 has the newer timestamp
	for _, svc := range deduped {
		if svc.Name == "edge-house1" && svc.LastSeen.Before(time.Now().Add(-7*time.Second)) {
			t.Errorf("edge-house1 should have newer timestamp")
		}
	}
}

// TestMDNS_GetNodeMDNSHostname tests the .local hostname generation.
func TestMDNS_GetNodeMDNSHostname(t *testing.T) {
	tests := []struct {
		name     string
		input    string
		expected string
	}{
		{"already has .local", "edge-house1.local", "edge-house1.local"},
		{"no suffix", "edge-house1", "edge-house1.local"},
		{"empty", "", ".local"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			result := GetNodeMDNSHostname(tt.input)
			if result != tt.expected {
				t.Errorf("GetNodeMDNSHostname(%q) = %q, want %q", tt.input, result, tt.expected)
			}
		})
	}
}

// TestMDNS_ValidServiceType tests the service type validation.
func TestMDNS_ValidServiceType(t *testing.T) {
	tests := []struct {
		name     string
		input    string
		expected bool
	}{
		{"edge node", "_edge-node._tcp.local", true},
		{"edge router", "_edge-router._tcp.local", true},
		{"invalid", "_invalid._tcp.local", false},
		{"empty", "", false},
		{"http", "_http._tcp.local", false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			result := validServiceType(tt.input)
			if result != tt.expected {
				t.Errorf("validServiceType(%q) = %v, want %v", tt.input, result, tt.expected)
			}
		})
	}
}
