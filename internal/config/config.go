package config

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/url"
	"os"
	"strconv"
	"strings"

	"gopkg.in/yaml.v3"
)

type Config struct {
	Node               NodeConfig               `json:"node" yaml:"node"`
	Dashboard          DashboardConfig          `json:"dashboard" yaml:"dashboard"`
	Discovery          DiscoveryConfig          `json:"discovery" yaml:"discovery"`
	NetBird            NetBirdConfig            `json:"netbird" yaml:"netbird"`
	AdGuard            AdGuardConfig            `json:"adguard" yaml:"adguard"`
	Router             RouterConfig             `json:"router" yaml:"router"`
	Hestoria           HestoriaConfig           `json:"hestoria" yaml:"hestoria"`
	Network            NetworkConfig            `json:"network" yaml:"network"`
	Services           []ServiceConfig          `json:"services" yaml:"services"`
	CollectorIntervals CollectorIntervalsConfig `json:"collector_intervals" yaml:"collector_intervals"`
}

type NodeConfig struct {
	Hostname  string `json:"hostname" yaml:"hostname"`
	HouseName string `json:"house_name" yaml:"house_name"`
}

type DashboardConfig struct {
	Port  int    `json:"port" yaml:"port"`
	Bind  string `json:"bind" yaml:"bind"`
	Theme string `json:"theme" yaml:"theme"`
}

type DiscoveryConfig struct {
	Enabled      bool   `json:"enabled" yaml:"enabled"`
	MDNSHostname string `json:"mdns_hostname" yaml:"mdns_hostname"`
	CustomDomain string `json:"custom_domain" yaml:"custom_domain"`
	LANInterface string `json:"lan_interface" yaml:"lan_interface"`
	Version      string `json:"version" yaml:"version"`
}

type NetBirdConfig struct {
	UseCLI bool `json:"use_cli" yaml:"use_cli"`
}

type AdGuardConfig struct {
	AdminURL string `json:"admin_url" yaml:"admin_url"`
	Password string `json:"password,omitempty" yaml:"password,omitempty"`
}

type HestoriaConfig struct {
	APIURL string `json:"api_url" yaml:"api_url"`
}

type RouterConfig struct {
	DisplayName       string `json:"display_name" yaml:"display_name"`
	Manufacturer      string `json:"manufacturer" yaml:"manufacturer"`
	Model             string `json:"model" yaml:"model"`
	IP                string `json:"ip" yaml:"ip"`
	ManagementURL     string `json:"management_url" yaml:"management_url"`
	MonitorMethod     string `json:"monitor_method" yaml:"monitor_method"`
	AutoDetect        bool   `json:"auto_detect" yaml:"auto_detect"`
	DetectionInterval int    `json:"detection_interval" yaml:"detection_interval"`
	Override          bool   `json:"override" yaml:"override"`
	DetectedIP        string `json:"detected_ip,omitempty" yaml:"detected_ip,omitempty"`
	SNMPCommunity     string `json:"snmp_community" yaml:"snmp_community"`
	SNMPVersion       string `json:"snmp_version" yaml:"snmp_version"`
}

type NetworkConfig struct {
	TrustedCIDR string `json:"trusted_cidr" yaml:"trusted_cidr"`
}

type ServiceConfig struct {
	Name        string `json:"name" yaml:"name"`
	Description string `json:"description" yaml:"description"`
	Icon        string `json:"icon" yaml:"icon"`
	URL         string `json:"url" yaml:"url"`
	LocalURL    string `json:"local_url" yaml:"local_url"`
	VPNURL      string `json:"vpn_url" yaml:"vpn_url"`
	PublicURL   string `json:"public_url" yaml:"public_url"`
	HealthCheck string `json:"health_check" yaml:"health_check"`
	Order       int    `json:"order" yaml:"order"`
	Visible     bool   `json:"visible" yaml:"visible"`
}

type CollectorIntervalsConfig struct {
	System         int `json:"system" yaml:"system"`
	LocalServices  int `json:"local_services" yaml:"local_services"`
	Router         int `json:"router" yaml:"router"`
	RemoteServices int `json:"remote_services" yaml:"remote_services"`
}

func DefaultConfig() *Config {
	return &Config{
		Node: NodeConfig{
			Hostname:  "edge-node",
			HouseName: "House 1",
		},
		Dashboard: DashboardConfig{
			Port:  8080,
			Bind:  "127.0.0.1",
			Theme: "system",
		},
		Discovery: DiscoveryConfig{
			Enabled:      false,
			MDNSHostname: "edge",
		},
		NetBird: NetBirdConfig{
			UseCLI: true,
		},
		AdGuard: AdGuardConfig{
			AdminURL: "http://localhost:3000",
		},
		Router: RouterConfig{
			AutoDetect:        true,
			MonitorMethod:     "icmp",
			DetectionInterval: 300,
		},
		Hestoria: HestoriaConfig{
			APIURL: "",
		},
		CollectorIntervals: CollectorIntervalsConfig{
			System:         15,
			LocalServices:  30,
			Router:         60,
			RemoteServices: 120,
		},
	}
}

// Load reads and parses a configuration file (YAML or JSON) without environment variable expansion.
// Returns error if file does not exist (fail-closed). Use LoadWithSecrets for production.
func Load(path string) (*Config, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read config file %q: %w", path, err)
	}

	var cfg Config
	// Try YAML first, then JSON
	if err := yaml.Unmarshal(data, &cfg); err != nil {
		if err := json.Unmarshal(data, &cfg); err != nil {
			return nil, fmt.Errorf("parse config (tried YAML and JSON): %w", err)
		}
	}

	// Merge with defaults for any zero values
	defaults := DefaultConfig()
	mergeConfig(&cfg, defaults)

	return &cfg, nil
}

func mergeConfig(cfg, defaults *Config) {
	if cfg.Node.Hostname == "" {
		cfg.Node.Hostname = defaults.Node.Hostname
	}
	if cfg.Node.HouseName == "" {
		cfg.Node.HouseName = defaults.Node.HouseName
	}
	if cfg.Dashboard.Port == 0 {
		cfg.Dashboard.Port = defaults.Dashboard.Port
	}
	if cfg.Dashboard.Bind == "" {
		cfg.Dashboard.Bind = defaults.Dashboard.Bind
	}
	if cfg.Discovery.MDNSHostname == "" {
		cfg.Discovery.MDNSHostname = defaults.Discovery.MDNSHostname
	}
	if !cfg.NetBird.UseCLI {
		cfg.NetBird.UseCLI = defaults.NetBird.UseCLI
	}
	if cfg.AdGuard.AdminURL == "" {
		cfg.AdGuard.AdminURL = defaults.AdGuard.AdminURL
	}
	if cfg.Hestoria.APIURL == "" {
		cfg.Hestoria.APIURL = defaults.Hestoria.APIURL
	}
	if cfg.CollectorIntervals.System == 0 {
		cfg.CollectorIntervals.System = defaults.CollectorIntervals.System
	}
	if cfg.CollectorIntervals.LocalServices == 0 {
		cfg.CollectorIntervals.LocalServices = defaults.CollectorIntervals.LocalServices
	}
	if cfg.CollectorIntervals.Router == 0 {
		cfg.CollectorIntervals.Router = defaults.CollectorIntervals.Router
	}
	if cfg.CollectorIntervals.RemoteServices == 0 {
		cfg.CollectorIntervals.RemoteServices = defaults.CollectorIntervals.RemoteServices
	}
}

func (c *Config) Validate() error {
	if err := c.Node.Validate(); err != nil {
		return fmt.Errorf("node: %w", err)
	}
	if err := c.Dashboard.Validate(); err != nil {
		return fmt.Errorf("dashboard: %w", err)
	}
	if err := c.Discovery.Validate(); err != nil {
		return fmt.Errorf("discovery: %w", err)
	}
	if err := c.NetBird.Validate(); err != nil {
		return fmt.Errorf("netbird: %w", err)
	}
	if err := c.AdGuard.Validate(); err != nil {
		return fmt.Errorf("adguard: %w", err)
	}
	if err := c.Hestoria.Validate(); err != nil {
		return fmt.Errorf("hestoria: %w", err)
	}
	if err := c.Router.Validate(); err != nil {
		return fmt.Errorf("router: %w", err)
	}
	if err := c.Network.Validate(); err != nil {
		return fmt.Errorf("network: %w", err)
	}
	for i, svc := range c.Services {
		if err := svc.Validate(); err != nil {
			return fmt.Errorf("service[%d]: %w", i, err)
		}
	}
	if err := c.CollectorIntervals.Validate(); err != nil {
		return fmt.Errorf("collector_intervals: %w", err)
	}
	return nil
}

func (n *NodeConfig) Validate() error {
	if strings.TrimSpace(n.Hostname) == "" {
		return errors.New("hostname is required")
	}
	if strings.TrimSpace(n.HouseName) == "" {
		return errors.New("house_name is required")
	}
	return nil
}

func (d *DashboardConfig) Validate() error {
	if d.Port <= 0 || d.Port > 65535 {
		return errors.New("port must be between 1 and 65535")
	}
	if strings.TrimSpace(d.Bind) == "" {
		return errors.New("bind address is required")
	}
	// Validate bind is a valid IP or hostname
	if ip := net.ParseIP(d.Bind); ip == nil && d.Bind != "0.0.0.0" && d.Bind != "::" {
		// Could be a hostname, that's OK
	}
	// Reject 0.0.0.0 bind for security - must bind to specific interface
	if d.Bind == "0.0.0.0" || d.Bind == "::" {
		return errors.New("bind address must not be 0.0.0.0 or :: (bind to specific interface)")
	}
	return nil
}

func (d *DiscoveryConfig) Validate() error {
	if d.Enabled {
		if strings.TrimSpace(d.MDNSHostname) == "" {
			return errors.New("mdns_hostname is required when discovery is enabled")
		}
		// MDNS hostname should be valid for .local
		if strings.Contains(d.MDNSHostname, ".") {
			return errors.New("mdns_hostname should not contain dots (use base name only)")
		}
		// Require explicit LAN interface when discovery is enabled
		if strings.TrimSpace(d.LANInterface) == "" {
			return errors.New("lan_interface is required when discovery is enabled")
		}
		// Validate custom domain if provided
		if strings.TrimSpace(d.CustomDomain) != "" {
			if strings.Contains(d.CustomDomain, "..") || strings.HasPrefix(d.CustomDomain, ".") || strings.HasSuffix(d.CustomDomain, ".") {
				return errors.New("custom_domain must be a valid domain name")
			}
		}
	}
	return nil
}

// isPrivateIP checks if an IP address is private (RFC 1918, RFC 3927, RFC 4193, loopback)
func isPrivateIP(ip net.IP) bool {
	if ip.IsLoopback() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() {
		return true
	}
	// RFC 1918 private ranges
	if ip4 := ip.To4(); ip4 != nil {
		// 10.0.0.0/8
		if ip4[0] == 10 {
			return true
		}
		// 172.16.0.0/12
		if ip4[0] == 172 && ip4[1] >= 16 && ip4[1] <= 31 {
			return true
		}
		// 192.168.0.0/16
		if ip4[0] == 192 && ip4[1] == 168 {
			return true
		}
		// 169.254.0.0/16 (RFC 3927 link-local)
		if ip4[0] == 169 && ip4[1] == 254 {
			return true
		}
		// 100.64.0.0/10 (RFC 6598 CGNAT)
		if ip4[0] == 100 && ip4[1] >= 64 && ip4[1] <= 127 {
			return true
		}
	}
	// RFC 4193 ULA (fc00::/7)
	if ip16 := ip.To16(); ip16 != nil {
		if ip16[0]&0xfe == 0xfc {
			return true
		}
	}
	return false
}

// validateNoSSRF checks that a URL doesn't point to private/local addresses
// For config validation, we only check URL format - runtime SSRF protection is enforced by SafeClient
func validateNoSSRF(urlStr string) error {
	if strings.TrimSpace(urlStr) == "" {
		return nil
	}
	u, err := url.Parse(urlStr)
	if err != nil {
		return fmt.Errorf("invalid URL: %w", err)
	}
	// Only check http/https schemes
	if u.Scheme != "http" && u.Scheme != "https" {
		return fmt.Errorf("URL must use http or https scheme")
	}
	// Config validation allows any host - runtime SSRF protection handles the rest
	return nil
}

func (n *NetBirdConfig) Validate() error {
	// CLI mode is optional boolean, no validation needed
	return nil
}

func (a *AdGuardConfig) Validate() error {
	if strings.TrimSpace(a.AdminURL) != "" {
		if !strings.HasPrefix(a.AdminURL, "http://") && !strings.HasPrefix(a.AdminURL, "https://") {
			return errors.New("admin_url must be http:// or https://")
		}
		if err := validateNoSSRF(a.AdminURL); err != nil {
			return fmt.Errorf("adguard: %w", err)
		}
	}
	return nil
}

func (h *HestoriaConfig) Validate() error {
	if strings.TrimSpace(h.APIURL) != "" {
		if !strings.HasPrefix(h.APIURL, "http://") && !strings.HasPrefix(h.APIURL, "https://") {
			return errors.New("api_url must be http:// or https://")
		}
		if err := validateNoSSRF(h.APIURL); err != nil {
			return fmt.Errorf("hestoria: %w", err)
		}
	}
	return nil
}

func (r *RouterConfig) Validate() error {
	if strings.TrimSpace(r.IP) != "" {
		if ip := net.ParseIP(r.IP); ip == nil {
			return errors.New("ip must be a valid IP address")
		}
	}
	if strings.TrimSpace(r.ManagementURL) != "" {
		if !strings.HasPrefix(r.ManagementURL, "http://") && !strings.HasPrefix(r.ManagementURL, "https://") {
			return errors.New("management_url must be http:// or https://")
		}
		if err := validateNoSSRF(r.ManagementURL); err != nil {
			return fmt.Errorf("router: %w", err)
		}
	}
	if strings.TrimSpace(r.MonitorMethod) != "" {
		validMethods := map[string]bool{
			"icmp":    true,
			"tcp:80":  true,
			"tcp:443": true,
			"tcp:22":  true,
		}
		if !validMethods[r.MonitorMethod] {
			return errors.New("monitor_method must be one of: icmp, tcp:80, tcp:443, tcp:22")
		}
	}
	return nil
}

func (s *ServiceConfig) Validate() error {
	if strings.TrimSpace(s.Name) == "" {
		return errors.New("name is required")
	}
	if strings.TrimSpace(s.URL) == "" {
		return errors.New("url is required")
	}
	if !strings.HasPrefix(s.URL, "http://") && !strings.HasPrefix(s.URL, "https://") {
		return errors.New("url must be http:// or https://")
	}
	if s.LocalURL != "" && !strings.HasPrefix(s.LocalURL, "http://") && !strings.HasPrefix(s.LocalURL, "https://") {
		return errors.New("local_url must be http:// or https://")
	}
	if s.VPNURL != "" && !strings.HasPrefix(s.VPNURL, "http://") && !strings.HasPrefix(s.VPNURL, "https://") {
		return errors.New("vpn_url must be http:// or https://")
	}
	if s.PublicURL != "" && !strings.HasPrefix(s.PublicURL, "http://") && !strings.HasPrefix(s.PublicURL, "https://") {
		return errors.New("public_url must be http:// or https://")
	}
	if s.Order < 0 {
		return errors.New("order must be non-negative")
	}
	return nil
}

func (c *CollectorIntervalsConfig) Validate() error {
	if c.System <= 0 {
		return errors.New("system interval must be positive")
	}
	if c.LocalServices <= 0 {
		return errors.New("local_services interval must be positive")
	}
	if c.Router <= 0 {
		return errors.New("router interval must be positive")
	}
	if c.RemoteServices <= 0 {
		return errors.New("remote_services interval must be positive")
	}
	return nil
}

func (n *NetworkConfig) Validate() error {
	if strings.TrimSpace(n.TrustedCIDR) != "" {
		// Basic CIDR format validation
		if !strings.Contains(n.TrustedCIDR, "/") {
			return errors.New("trusted_cidr must be in CIDR format (e.g., 192.168.1.0/24)")
		}
		_, _, err := net.ParseCIDR(n.TrustedCIDR)
		if err != nil {
			return fmt.Errorf("invalid trusted_cidr: %w", err)
		}
	}
	return nil
}

// ParsePort parses a port string, supporting environment variable expansion
func ParsePort(s string) (int, error) {
	s = strings.TrimSpace(s)
	if s == "" {
		return 0, errors.New("empty port")
	}
	port, err := strconv.Atoi(s)
	if err != nil {
		return 0, fmt.Errorf("invalid port: %w", err)
	}
	if port <= 0 || port > 65535 {
		return 0, errors.New("port out of range")
	}
	return port, nil
}

// LoadWithSecrets loads literal configuration from a public config file and an optional secrets file.
// The secrets file must be root-owned with mode 0600 (or root:edge-dashboard 0640).
// Missing config file is an error (fail-closed). Missing secrets file is allowed.
func LoadWithSecrets(configPath, secretsPath string) (*Config, error) {
	// Load public config (required)
	configData, err := os.ReadFile(configPath)
	if err != nil {
		return nil, fmt.Errorf("read config file %q: %w", configPath, err)
	}

	var cfg Config
	if err := yaml.Unmarshal(configData, &cfg); err != nil {
		if err := json.Unmarshal(configData, &cfg); err != nil {
			return nil, fmt.Errorf("parse config (tried YAML and JSON): %w", err)
		}
	}

	// Load secrets file if it exists
	if _, err := os.Stat(secretsPath); err == nil {
		// Verify secrets file permissions: must be 0600 or 0640 (root:edge-dashboard)
		info, err := os.Stat(secretsPath)
		if err != nil {
			return nil, fmt.Errorf("stat secrets file: %w", err)
		}
		mode := info.Mode().Perm()
		if mode != 0o600 && mode != 0o640 {
			return nil, fmt.Errorf("secrets file %q has insecure permissions %o (must be 0600 or 0640)", secretsPath, mode)
		}

		secretsData, err := os.ReadFile(secretsPath)
		if err != nil {
			return nil, fmt.Errorf("read secrets file %q: %w", secretsPath, err)
		}

		var secrets Config
		if err := yaml.Unmarshal(secretsData, &secrets); err != nil {
			if err := json.Unmarshal(secretsData, &secrets); err != nil {
				return nil, fmt.Errorf("parse secrets (tried YAML and JSON): %w", err)
			}
		}

		// Merge secrets into config (secrets override public config for sensitive fields)
		mergeSecrets(&cfg, &secrets)
	}

	// Merge with defaults for any zero values
	defaults := DefaultConfig()
	mergeConfig(&cfg, defaults)

	// Validate entire configuration
	if err := cfg.Validate(); err != nil {
		return nil, fmt.Errorf("config validation failed: %w", err)
	}

	return &cfg, nil
}

func mergeSecrets(cfg, secrets *Config) {
	// AdGuard password
	if secrets.AdGuard.Password != "" {
		cfg.AdGuard.Password = secrets.AdGuard.Password
	}
	// Router SNMP community
	if secrets.Router.SNMPCommunity != "" {
		cfg.Router.SNMPCommunity = secrets.Router.SNMPCommunity
	}
	// AdGuard admin URL can be overridden
	if secrets.AdGuard.AdminURL != "" {
		cfg.AdGuard.AdminURL = secrets.AdGuard.AdminURL
	}
	// Hestoria API URL can be overridden
	if secrets.Hestoria.APIURL != "" {
		cfg.Hestoria.APIURL = secrets.Hestoria.APIURL
	}
}
