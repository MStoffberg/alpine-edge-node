package collectors

import (
	"testing"
)

func TestHestoriaCollector_ParseStatusJSON(t *testing.T) {
	tests := []struct {
		name         string
		input        string
		wantHealthy  bool // API's overall healthy
		wantServices []string
		wantVersion  string
		wantUptime   float64
		wantErr      bool
	}{
		{
			name: "typical healthy status",
			input: `{
				"healthy": true,
				"version": "1.2.3",
				"uptime_seconds": 2073600,
				"services": [
					{"name": "home", "status": "running", "url": "https://hestoria.local/home"},
					{"name": "drive", "status": "running", "url": "https://hestoria.local/drive"},
					{"name": "photos", "status": "running", "url": "https://hestoria.local/photos"},
					{"name": "documents", "status": "degraded", "url": "https://hestoria.local/documents"},
					{"name": "office", "status": "running", "url": "https://hestoria.local/office"}
				]
			}`,
			wantHealthy:  true,
			wantServices: []string{"home", "drive", "photos", "documents", "office"},
			wantVersion:  "1.2.3",
			wantUptime:   2073600,
			wantErr:      false,
		},
		{
			name: "unhealthy status",
			input: `{
				"healthy": false,
				"version": "1.2.3",
				"uptime_seconds": 3600,
				"services": [
					{"name": "home", "status": "running", "url": "https://hestoria.local/home"},
					{"name": "drive", "status": "stopped", "url": "https://hestoria.local/drive"}
				]
			}`,
			wantHealthy:  false,
			wantServices: []string{"home", "drive"},
			wantVersion:  "1.2.3",
			wantUptime:   3600,
			wantErr:      false,
		},
		{
			name: "empty services",
			input: `{
				"healthy": true,
				"version": "1.0.0",
				"uptime_seconds": 0,
				"services": []
			}`,
			wantHealthy:  true,
			wantServices: []string{},
			wantVersion:  "1.0.0",
			wantUptime:   0,
			wantErr:      false,
		},
		{
			name:         "malformed JSON",
			input:        `{ invalid }`,
			wantHealthy:  false,
			wantServices: nil,
			wantVersion:  "",
			wantUptime:   0,
			wantErr:      true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			result, err := ParseHestoriaStatusJSON(tt.input)
			if tt.wantErr {
				if err == nil {
					t.Errorf("ParseHestoriaStatusJSON() expected error, got nil")
				}
				return
			}
			if err != nil {
				t.Errorf("ParseHestoriaStatusJSON() unexpected error: %v", err)
				return
			}
			if result.OverallHealthy != tt.wantHealthy {
				t.Errorf("OverallHealthy = %v, want %v", result.OverallHealthy, tt.wantHealthy)
			}
			if len(result.Services) != len(tt.wantServices) {
				t.Errorf("Services count = %d, want %d", len(result.Services), len(tt.wantServices))
			} else {
				for i, svc := range result.Services {
					if svc.Name != tt.wantServices[i] {
						t.Errorf("Service[%d].Name = %q, want %q", i, svc.Name, tt.wantServices[i])
					}
				}
			}
			if result.Version != tt.wantVersion {
				t.Errorf("Version = %q, want %q", result.Version, tt.wantVersion)
			}
			if result.UptimeSeconds != tt.wantUptime {
				t.Errorf("UptimeSeconds = %v, want %v", result.UptimeSeconds, tt.wantUptime)
			}
		})
	}
}

func TestHestoriaCollector_ParseStatusJSON_DegradedService(t *testing.T) {
	input := `{
		"healthy": true,
		"version": "1.2.3",
		"uptime_seconds": 86400,
		"services": [
			{"name": "home", "status": "running", "url": "https://hestoria.local/home"},
			{"name": "photos", "status": "degraded", "url": "https://hestoria.local/photos"}
		]
	}`

	result, err := ParseHestoriaStatusJSON(input)
	if err != nil {
		t.Fatalf("ParseHestoriaStatusJSON() error: %v", err)
	}

	if len(result.Services) != 2 {
		t.Fatalf("Expected 2 services, got %d", len(result.Services))
	}

	if result.Services[0].Status != "running" {
		t.Errorf("Service[0].Status = %q, want running", result.Services[0].Status)
	}
	if result.Services[1].Status != "degraded" {
		t.Errorf("Service[1].Status = %q, want degraded", result.Services[1].Status)
	}
}

func TestHestoriaCollector_DetermineOverallHealth(t *testing.T) {
	tests := []struct {
		name            string
		serviceStatuses []string
		wantHealthy     bool
	}{
		{
			name:            "all running",
			serviceStatuses: []string{"running", "running", "running"},
			wantHealthy:     true,
		},
		{
			name:            "one degraded",
			serviceStatuses: []string{"running", "degraded", "running"},
			wantHealthy:     false,
		},
		{
			name:            "one stopped",
			serviceStatuses: []string{"running", "stopped", "running"},
			wantHealthy:     false,
		},
		{
			name:            "all stopped",
			serviceStatuses: []string{"stopped", "stopped"},
			wantHealthy:     false,
		},
		{
			name:            "empty services",
			serviceStatuses: []string{},
			wantHealthy:     true, // No services = healthy
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			services := make([]HestoriaService, len(tt.serviceStatuses))
			for i, status := range tt.serviceStatuses {
				services[i] = HestoriaService{Name: "svc" + string(rune(i+'1')), Status: status}
			}
			healthy := DetermineOverallHealth(services)
			if healthy != tt.wantHealthy {
				t.Errorf("DetermineOverallHealth() = %v, want %v", healthy, tt.wantHealthy)
			}
		})
	}
}
