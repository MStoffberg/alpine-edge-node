package collectors

import (
	"context"
	"encoding/json"
	"fmt"
	"os/exec"
	"sync"
	"time"
)

type NetBirdStatus struct {
	Status              string        `json:"status"`
	ManagementConnected bool          `json:"management_connected"`
	VPNIP               string        `json:"peer_ip"`
	Peers               []NetBirdPeer `json:"peers"`
	Version             string        `json:"version"`

	// Honest state fields
	Configured  bool      `json:"configured"`
	Available   bool      `json:"available"`
	Healthy     bool      `json:"healthy"`
	Stale       bool      `json:"stale"`
	Error       string    `json:"error"`
	LastSuccess time.Time `json:"last_success,omitempty"`
	CollectedAt time.Time `json:"collected_at,omitempty"`
}

type NetBirdPeer struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Connected bool   `json:"connected"`
	Direct    bool   `json:"direct"`
}

func ParseNetBirdStatusJSON(input string) (*NetBirdStatus, error) {
	return parseNetBirdStatus([]byte(input))
}

type netBirdStatusWire struct {
	Status              string          `json:"status"`
	ManagementConnected bool            `json:"management_connected"`
	VPNIP               string          `json:"peer_ip"`
	Peers               json.RawMessage `json:"peers"`
	Version             string          `json:"version"`
	CLIVersion          string          `json:"cliVersion"`
	DaemonVersion       string          `json:"daemonVersion"`
	DaemonStatus        string          `json:"daemonStatus"`
	NetBirdIP           string          `json:"netbirdIp"`
	Management          struct {
		Connected bool `json:"connected"`
	} `json:"management"`
}

type netBirdPeersWire struct {
	Details []NetBirdPeer `json:"details"`
}

func parseNetBirdStatus(input []byte) (*NetBirdStatus, error) {
	var wire netBirdStatusWire
	if err := json.Unmarshal(input, &wire); err != nil {
		return nil, fmt.Errorf("unmarshal netbird status: %w", err)
	}
	status := &NetBirdStatus{
		Status:              wire.Status,
		ManagementConnected: wire.ManagementConnected || wire.Management.Connected,
		VPNIP:               wire.VPNIP,
		Version:             wire.Version,
	}
	if wire.DaemonStatus != "" {
		status.Status = wire.DaemonStatus
	}
	if wire.NetBirdIP != "" {
		status.VPNIP = wire.NetBirdIP
	}
	if wire.DaemonVersion != "" {
		status.Version = wire.DaemonVersion
	} else if wire.CLIVersion != "" {
		status.Version = wire.CLIVersion
	}
	if len(wire.Peers) > 0 && string(wire.Peers) != "null" {
		if wire.Peers[0] == '[' {
			if err := json.Unmarshal(wire.Peers, &status.Peers); err != nil {
				return nil, fmt.Errorf("unmarshal netbird peers: %w", err)
			}
		} else {
			var peers netBirdPeersWire
			if err := json.Unmarshal(wire.Peers, &peers); err != nil {
				return nil, fmt.Errorf("unmarshal netbird peers: %w", err)
			}
			status.Peers = peers.Details
		}
	}
	return status, nil
}

type NetBirdCollector struct {
	mu      sync.RWMutex
	UseCLI  bool
	current *NetBirdStatus
}

func NewNetBirdCollector(useCLI bool) *NetBirdCollector {
	return &NetBirdCollector{
		UseCLI: useCLI,
	}
}

func (c *NetBirdCollector) Collect() (*NetBirdStatus, error) {
	if c.UseCLI {
		return c.CollectCLI()
	}
	// HTTP mode deprecated - return unavailable
	return &NetBirdStatus{}, fmt.Errorf("HTTP collection deprecated, use CLI mode")
}

func (c *NetBirdCollector) CollectCLI() (*NetBirdStatus, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	cmd := exec.CommandContext(ctx, "netbird", "status", "--json")
	output, err := cmd.Output()
	if err != nil {
		// Return unavailable state on error
		if ctx.Err() == context.DeadlineExceeded {
			return &NetBirdStatus{
				Configured:  true,
				Available:   false,
				Healthy:     false,
				Stale:       false,
				Error:       "netbird status --json timed out after 10s",
				CollectedAt: time.Now(),
			}, fmt.Errorf("netbird status --json timed out: %w", err)
		}
		if ctx.Err() == context.Canceled {
			return &NetBirdStatus{
				Configured:  true,
				Available:   false,
				Healthy:     false,
				Stale:       false,
				Error:       "netbird status --json cancelled",
				CollectedAt: time.Now(),
			}, fmt.Errorf("netbird status --json cancelled: %w", err)
		}
		return &NetBirdStatus{
			Configured:  true,
			Available:   false,
			Healthy:     false,
			Stale:       false,
			Error:       fmt.Sprintf("netbird status --json failed: %v", err),
			CollectedAt: time.Now(),
		}, fmt.Errorf("netbird status --json failed: %w", err)
	}

	status, err := parseNetBirdStatus(output)
	if err != nil {
		return &NetBirdStatus{
			Configured:  true,
			Available:   false,
			Healthy:     false,
			Stale:       false,
			Error:       fmt.Sprintf("parse netbird status json: %v", err),
			CollectedAt: time.Now(),
		}, fmt.Errorf("parse netbird status json: %w", err)
	}

	// Populate honest state fields on success
	now := time.Now()
	status.Configured = true
	status.Available = true
	status.Healthy = status.ManagementConnected
	status.Stale = false
	status.Error = ""
	status.LastSuccess = now
	status.CollectedAt = now

	c.mu.Lock()
	c.current = status
	c.mu.Unlock()

	return status, nil
}

func (c *NetBirdCollector) Get() *NetBirdStatus {
	c.mu.RLock()
	defer c.mu.RUnlock()
	if c.current == nil {
		// Never collected
		return &NetBirdStatus{
			Configured:  true,
			Available:   false,
			Healthy:     false,
			Stale:       false,
			Error:       "never collected",
			CollectedAt: time.Now(),
		}
	}
	// Return a copy
	peers := make([]NetBirdPeer, len(c.current.Peers))
	copy(peers, c.current.Peers)
	now := time.Now()
	age := now.Sub(c.current.CollectedAt)
	stale := age > 5*time.Minute
	offline := age > 15*time.Minute

	return &NetBirdStatus{
		Status:              c.current.Status,
		ManagementConnected: c.current.ManagementConnected,
		VPNIP:               c.current.VPNIP,
		Peers:               peers,
		Version:             c.current.Version,
		Configured:          true,
		Available:           !offline,
		Healthy:             !offline && c.current.ManagementConnected && c.current.Error == "",
		Stale:               stale && !offline,
		Error:               c.current.Error,
		LastSuccess:         c.current.LastSuccess,
		CollectedAt:         c.current.CollectedAt,
	}
}

func (c *NetBirdCollector) Start(ctx context.Context, intervalSeconds int) {
	if intervalSeconds <= 0 {
		intervalSeconds = 120
	}
	ticker := time.NewTicker(time.Duration(intervalSeconds) * time.Second)
	defer ticker.Stop()

	collect := func() {
		status, _ := c.Collect()
		if status != nil {
			c.mu.Lock()
			c.current = status
			c.mu.Unlock()
		}
	}

	// Initial collection
	collect()

	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			collect()
		}
	}
}
