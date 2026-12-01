package config

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestConfig_Validate(t *testing.T) {
	tests := []struct {
		name      string
		config    *Config
		wantValid bool
	}{
		{
			name: "valid minimal config",
			config: &Config{
				Node: NodeConfig{
					Hostname:  "edge-node",
					HouseName: "House 1",
				},
				Dashboard: DashboardConfig{
					Port: 8080,
					Bind: "127.0.0.1",
				},
				Discovery: DiscoveryConfig{
					Enabled:      false,
					MDNSHostname: "edge",
				},
				CollectorIntervals: CollectorIntervalsConfig{
					System:         15,
					LocalServices:  30,
					Router:         60,
					RemoteServices: 120,
				},
			},
			wantValid: true,
		},
		{
			name: "valid full config",
			config: &Config{
				Node: NodeConfig{
					Hostname:  "edge-node",
					HouseName: "House 1",
				},
				Dashboard: DashboardConfig{
					Port: 8080,
					Bind: "127.0.0.1",
				},
				Discovery: DiscoveryConfig{
					Enabled:      true,
					MDNSHostname: "edge-house1",
					CustomDomain: "edge.house1.arpa",
					LANInterface: "eth0",
				},
				NetBird: NetBirdConfig{
					UseCLI: true,
				},
				AdGuard: AdGuardConfig{
					AdminURL: "http://localhost:3000",
				},
				Router: RouterConfig{
					DisplayName:   "House Router",
					IP:            "192.168.1.1",
					ManagementURL: "http://192.168.1.1",
				},
				Services: []ServiceConfig{
					{
						Name:     "Hestoria",
						URL:      "https://hestoria.local",
						LocalURL: "http://192.168.1.10:5173",
						VPNURL:   "https://hestoria.netbird",
						Order:    1,
						Visible:  true,
					},
				},
				CollectorIntervals: CollectorIntervalsConfig{
					System:         15,
					LocalServices:  30,
					Router:         60,
					RemoteServices: 120,
				},
			},
			wantValid: true,
		},
		{
			name: "invalid empty hostname",
			config: &Config{
				Node: NodeConfig{
					Hostname:  "",
					HouseName: "House 1",
				},
				Dashboard: DashboardConfig{
					Port: 8080,
					Bind: "0.0.0.0",
				},
			},
			wantValid: false,
		},
		{
			name: "invalid zero port",
			config: &Config{
				Node: NodeConfig{
					Hostname:  "edge-node",
					HouseName: "House 1",
				},
				Dashboard: DashboardConfig{
					Port: 0,
					Bind: "0.0.0.0",
				},
			},
			wantValid: false,
		},
		{
			name: "invalid port too high",
			config: &Config{
				Node: NodeConfig{
					Hostname:  "edge-node",
					HouseName: "House 1",
				},
				Dashboard: DashboardConfig{
					Port: 70000,
					Bind: "0.0.0.0",
				},
			},
			wantValid: false,
		},
		{
			name: "invalid empty bind",
			config: &Config{
				Node: NodeConfig{
					Hostname:  "edge-node",
					HouseName: "House 1",
				},
				Dashboard: DashboardConfig{
					Port: 8080,
					Bind: "",
				},
			},
			wantValid: false,
		},
		{
			name: "invalid empty house name",
			config: &Config{
				Node: NodeConfig{
					Hostname:  "edge-node",
					HouseName: "",
				},
				Dashboard: DashboardConfig{
					Port: 8080,
					Bind: "0.0.0.0",
				},
			},
			wantValid: false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			err := tt.config.Validate()
			if tt.wantValid {
				if err != nil {
					t.Errorf("Validate() unexpected error: %v", err)
				}
			} else {
				if err == nil {
					t.Errorf("Validate() expected error, got nil")
				}
			}
		})
	}
}

func TestConfig_DefaultValues(t *testing.T) {
	config := DefaultConfig()

	if config.Dashboard.Port != 8080 {
		t.Errorf("Default dashboard port = %d, want 8080", config.Dashboard.Port)
	}
	if config.Dashboard.Bind != "127.0.0.1" {
		t.Errorf("Default dashboard bind = %q, want 127.0.0.1", config.Dashboard.Bind)
	}
	if config.Discovery.Enabled != false {
		t.Errorf("Default discovery enabled = %v, want false", config.Discovery.Enabled)
	}
	if config.Discovery.MDNSHostname != "edge" {
		t.Errorf("Default MDNS hostname = %q, want edge", config.Discovery.MDNSHostname)
	}
	if !config.NetBird.UseCLI {
		t.Errorf("Default NetBird UseCLI = %v, want true", config.NetBird.UseCLI)
	}
	if config.CollectorIntervals.System != 15 {
		t.Errorf("Default system interval = %d, want 15", config.CollectorIntervals.System)
	}
	if config.CollectorIntervals.LocalServices != 30 {
		t.Errorf("Default local services interval = %d, want 30", config.CollectorIntervals.LocalServices)
	}
	if config.CollectorIntervals.Router != 60 {
		t.Errorf("Default router interval = %d, want 60", config.CollectorIntervals.Router)
	}
	if config.CollectorIntervals.RemoteServices != 120 {
		t.Errorf("Default remote services interval = %d, want 120", config.CollectorIntervals.RemoteServices)
	}
}

func TestConfig_Load_WithSecretsFile(t *testing.T) {
	tmpDir := t.TempDir()
	configPath := filepath.Join(tmpDir, "config.yaml")
	secretsPath := filepath.Join(tmpDir, "secrets.yaml")

	// Write public config (no secrets)
	configContent := `
node:
  hostname: "edge-node"
  house_name: "House 1"
dashboard:
  port: 8080
  bind: "127.0.0.1"
discovery:
  enabled: true
  mdns_hostname: "edge"
  lan_interface: "eth0"
netbird:
  use_cli: true
adguard:
  admin_url: "http://localhost:3000"
router:
  ip: "192.168.1.1"
  snmp_community: "public"
collector_intervals:
  system: 15
  local_services: 30
  router: 60
  remote_services: 120
`
	if err := os.WriteFile(configPath, []byte(configContent), 0o644); err != nil {
		t.Fatalf("write config: %v", err)
	}

	// Write secrets file (root-only, 0600)
	secretsContent := `
adguard:
  password: "secret-password"
router:
  snmp_community: "private-community"
`
	if err := os.WriteFile(secretsPath, []byte(secretsContent), 0o600); err != nil {
		t.Fatalf("write secrets: %v", err)
	}

	// Load should merge both files
	cfg, err := LoadWithSecrets(configPath, secretsPath)
	if err != nil {
		t.Fatalf("LoadWithSecrets failed: %v", err)
	}

	if cfg.AdGuard.Password != "secret-password" {
		t.Errorf("AdGuard password = %q, want %q", cfg.AdGuard.Password, "secret-password")
	}
	if cfg.Router.SNMPCommunity != "private-community" {
		t.Errorf("Router SNMP community = %q, want %q", cfg.Router.SNMPCommunity, "private-community")
	}
}

func TestConfig_Load_SecretsFileOptional(t *testing.T) {
	tmpDir := t.TempDir()
	configPath := filepath.Join(tmpDir, "config.yaml")
	secretsPath := filepath.Join(tmpDir, "secrets.yaml") // doesn't exist

	configContent := `
node:
  hostname: "edge-node"
  house_name: "House 1"
dashboard:
  port: 8080
  bind: "127.0.0.1"
discovery:
  enabled: true
  mdns_hostname: "edge"
  lan_interface: "eth0"
collector_intervals:
  system: 15
  local_services: 30
  router: 60
  remote_services: 120
`
	if err := os.WriteFile(configPath, []byte(configContent), 0o644); err != nil {
		t.Fatalf("write config: %v", err)
	}

	// Should load without secrets file
	cfg, err := LoadWithSecrets(configPath, secretsPath)
	if err != nil {
		t.Fatalf("LoadWithSecrets failed: %v", err)
	}

	if cfg.AdGuard.Password != "" {
		t.Errorf("AdGuard password should be empty, got %q", cfg.AdGuard.Password)
	}
}

func TestConfig_Load_SecretsFilePermissions(t *testing.T) {
	tmpDir := t.TempDir()
	configPath := filepath.Join(tmpDir, "config.yaml")
	secretsPath := filepath.Join(tmpDir, "secrets.yaml")

	configContent := `node: {hostname: "x", house_name: "y"}`
	if err := os.WriteFile(configPath, []byte(configContent), 0o644); err != nil {
		t.Fatalf("write config: %v", err)
	}

	// Secrets file with too-permissive mode (0644 instead of 0600)
	secretsContent := `adguard: {password: "secret"}`
	if err := os.WriteFile(secretsPath, []byte(secretsContent), 0o644); err != nil {
		t.Fatalf("write secrets: %v", err)
	}

	// Should fail due to insecure permissions
	_, err := LoadWithSecrets(configPath, secretsPath)
	if err == nil {
		t.Error("Expected error for insecure secrets file permissions (0644), got nil")
	}
}

func TestConfig_Load_ConfigMissingDefaultsToZero(t *testing.T) {
	// Missing config file should NOT silently succeed with defaults that bind 0.0.0.0
	// It should require explicit config file
	_, err := LoadWithSecrets("/nonexistent/config.yaml", "/nonexistent/secrets.yaml")
	if err == nil {
		t.Error("Expected error for missing config file, got nil")
	}
}

func TestConfig_Validate_RejectsZeroBind(t *testing.T) {
	cfg := &Config{
		Node:               NodeConfig{Hostname: "x", HouseName: "y"},
		Dashboard:          DashboardConfig{Port: 8080, Bind: "0.0.0.0"},
		Discovery:          DiscoveryConfig{Enabled: false},
		CollectorIntervals: CollectorIntervalsConfig{System: 15, LocalServices: 30, Router: 60, RemoteServices: 120},
	}
	// 0.0.0.0 bind should be rejected for security
	err := cfg.Validate()
	if err == nil {
		t.Error("Expected validation error for 0.0.0.0 bind, got nil")
	}
}

func TestConfig_Validate_RequiresExplicitDiscoveryConfig(t *testing.T) {
	// Discovery enabled should require explicit LAN interface and MDNS hostname
	cfg := &Config{
		Node:               NodeConfig{Hostname: "x", HouseName: "y"},
		Dashboard:          DashboardConfig{Port: 8080, Bind: "127.0.0.1"},
		Discovery:          DiscoveryConfig{Enabled: true, MDNSHostname: "edge"},
		CollectorIntervals: CollectorIntervalsConfig{System: 15, LocalServices: 30, Router: 60, RemoteServices: 120},
	}
	err := cfg.Validate()
	if err == nil {
		t.Error("Expected validation error for missing LAN interface when discovery enabled, got nil")
	}
}

func TestNetworkConfig_Validate(t *testing.T) {
	tests := []struct {
		name       string
		cidr       string
		wantValid  bool
		wantErrMsg string
	}{
		{
			name:      "empty trusted_cidr is valid",
			cidr:      "",
			wantValid: true,
		},
		{
			name:      "valid IPv4 CIDR",
			cidr:      "192.168.1.0/24",
			wantValid: true,
		},
		{
			name:      "valid IPv4 CIDR /16",
			cidr:      "10.0.0.0/8",
			wantValid: true,
		},
		{
			name:      "valid IPv4 CIDR /12",
			cidr:      "172.16.0.0/12",
			wantValid: true,
		},
		{
			name:       "invalid no slash",
			cidr:       "192.168.1.0",
			wantValid:  false,
			wantErrMsg: "must be in CIDR format",
		},
		{
			name:       "invalid IP part",
			cidr:       "notanip/24",
			wantValid:  false,
			wantErrMsg: "invalid trusted_cidr",
		},
		{
			name:       "invalid prefix length",
			cidr:       "192.168.1.0/33",
			wantValid:  false,
			wantErrMsg: "invalid trusted_cidr",
		},
		{
			name:      "valid IPv6 CIDR",
			cidr:      "fd00::/8",
			wantValid: true,
		},
		{
			name:       "invalid IPv6 CIDR",
			cidr:       "notanip/64",
			wantValid:  false,
			wantErrMsg: "invalid trusted_cidr",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			nc := &NetworkConfig{TrustedCIDR: tt.cidr}
			err := nc.Validate()
			if tt.wantValid {
				if err != nil {
					t.Errorf("Validate() unexpected error: %v", err)
				}
			} else {
				if err == nil {
					t.Errorf("Validate() expected error, got nil")
				} else if tt.wantErrMsg != "" && !strings.Contains(err.Error(), tt.wantErrMsg) {
					t.Errorf("Validate() error %q does not contain %q", err.Error(), tt.wantErrMsg)
				}
			}
		})
	}
}
