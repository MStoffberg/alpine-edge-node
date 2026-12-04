package discovery

import (
	"errors"
	"time"
)

// ErrInvalidServiceType is returned when the service type is not recognized.
var ErrInvalidServiceType = errors.New("invalid service type")

// MDNSConfig holds configuration for mDNS service advertisement.
type MDNSConfig struct {
	Hostname    string
	Port        int
	ServiceType string
	Interface   string
}

// MDNSService represents a discovered mDNS service.
type MDNSService struct {
	Name         string
	Hostname     string
	Port         int
	NodeType     string
	HouseName    string
	CustomDomain string
	Version      string
	LastSeen     time.Time
}

// DiscoveryError wraps errors with a descriptive message for mDNS discovery.
type DiscoveryError struct {
	msg string
}

func (e *DiscoveryError) Error() string {
	return e.msg
}

// ParseMDNSServiceRecord parses an mDNS service record and returns the service info.
// Supported service types: _edge-node._tcp.local, _edge-router._tcp.local
func ParseMDNSServiceRecord(serviceType, hostname string, port int, txtRecords map[string]string) (*MDNSService, error) {
	var nodeType string
	switch serviceType {
	case "_edge-node._tcp.local":
		nodeType = "edge"
	case "_edge-router._tcp.local":
		nodeType = "router"
	default:
		return nil, &DiscoveryError{msg: "invalid service type"}
	}

	// Extract name from hostname (remove .local suffix)
	name := hostname
	if len(hostname) > 6 && hostname[len(hostname)-6:] == ".local" {
		name = hostname[:len(hostname)-6]
	}

	return &MDNSService{
		Name:         name,
		Hostname:     hostname,
		Port:         port,
		NodeType:     nodeType,
		HouseName:    txtRecords["house"],
		CustomDomain: txtRecords["domain"],
		Version:      txtRecords["version"],
		LastSeen:     time.Now(),
	}, nil
}

// FilterEdgeServices filters a list of MDNSService to only include edge and router types.
func FilterEdgeServices(services []MDNSService) []MDNSService {
	var filtered []MDNSService
	for _, svc := range services {
		if svc.NodeType == "edge" || svc.NodeType == "router" {
			filtered = append(filtered, svc)
		}
	}
	return filtered
}

// IsStale checks if a service has been stale (not seen) for longer than maxAge.
func IsStale(svc MDNSService, maxAge time.Duration, now time.Time) bool {
	return now.Sub(svc.LastSeen) >= maxAge
}

// DeduplicateServices removes duplicate services by name, keeping the one with the most recent LastSeen.
func DeduplicateServices(services []MDNSService) []MDNSService {
	seen := make(map[string]*MDNSService)
	for _, svc := range services {
		key := svc.Name
		if existing, ok := seen[key]; !ok || svc.LastSeen.After(existing.LastSeen) {
			seen[key] = &svc
		}
	}
	result := make([]MDNSService, 0, len(seen))
	for _, svc := range seen {
		result = append(result, *svc)
	}
	return result
}

// validServiceType checks if the service type is a recognized mDNS type.
func validServiceType(st string) bool {
	return st == "_edge-node._tcp.local" || st == "_edge-router._tcp.local"
}

// GetNodeMDNSHostname returns the .local hostname for the node based on the configured hostname.
func GetNodeMDNSHostname(hostname string) string {
	// Ensure the hostname ends with .local for mDNS
	if len(hostname) > 6 && hostname[len(hostname)-6:] == ".local" {
		return hostname
	}
	return hostname + ".local"
}

// GetServiceInfoFromRecord parses an mDNS service record and returns the service info.
// This is used for incoming mDNS service record parsing.
func GetServiceInfoFromRecord(serviceType, hostname string, port int, txtRecords map[string]string) (*MDNSService, error) {
	return ParseMDNSServiceRecord(serviceType, hostname, port, txtRecords)
}

// MDNS manages mDNS service discovery.
// Advertisement and network rules are handled by installer scripts (enable-discovery.sh, enable-network-rules.sh).
// This struct only holds discovered services for API exposure.
type MDNS struct {
	config   MDNSConfig
	services []MDNSService
}

// NewMDNS creates a new MDNS manager.
func NewMDNS(config MDNSConfig) *MDNS {
	return &MDNS{
		config: config,
	}
}

// GetServices returns the currently discovered services.
func (m *MDNS) GetServices() []MDNSService {
	return m.services
}

// Start begins mDNS discovery.
// Advertisement is handled by Avahi daemon via service XML
// Network rules are handled by enable-network-rules.sh
// This method only initializes the discovery state.
func (m *MDNS) Start() error {
	// No-op: mDNS advertisement is handled by Avahi daemon via service XML
	// No-op: network rules are handled by enable-network-rules.sh
	// This keeps the daemon non-privileged (no external commands, no rc-service, no packet filtering)
	return nil
}

// Stop stops mDNS discovery.
// Cleanup is handled by installer scripts.
func (m *MDNS) Stop() error {
	// No-op: cleanup handled by installer scripts
	return nil
}

// UpdateServices updates the list of discovered services.
// This can be called by a background goroutine that receives mDNS data
// from a non-privileged source (e.g., reading from Avahi's D-Bus API or a local socket).
func (m *MDNS) UpdateServices(services []MDNSService) {
	m.services = DeduplicateServices(services)
}
