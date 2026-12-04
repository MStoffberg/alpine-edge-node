package collectors

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"sync"
	"time"

	"github.com/MStoffberg/alpine-edge-node/internal/httpclient"
)

type AdGuardStatus struct {
	Running           bool    `json:"running"`
	ProtectionEnabled bool    `json:"protection_enabled"`
	DNSQueries        uint64  `json:"dns_queries"`
	BlockedQueries    uint64  `json:"blocked_queries"`
	AvgProcessingTime float64 `json:"avg_processing_time"`
	Version           string  `json:"version"`

	// Honest state fields
	Configured  bool      `json:"configured"`
	Available   bool      `json:"available"`
	Healthy     bool      `json:"healthy"`
	Stale       bool      `json:"stale"`
	Error       string    `json:"error"`
	LastSuccess time.Time `json:"last_success,omitempty"`
	CollectedAt time.Time `json:"collected_at,omitempty"`
}

type AdGuardUpstream struct {
	Address string `json:"address"`
	Enabled bool   `json:"enabled"`
}

func ParseAdGuardStatusJSON(input string) (*AdGuardStatus, error) {
	var status AdGuardStatus
	if err := json.Unmarshal([]byte(input), &status); err != nil {
		return nil, fmt.Errorf("unmarshal adguard status: %w", err)
	}
	return &status, nil
}

func CalculateBlockedPercentage(totalQueries, blockedQueries uint64) float64 {
	if totalQueries == 0 {
		return 0
	}
	return float64(blockedQueries) / float64(totalQueries) * 100
}

func ParseAdGuardUpstreamsJSON(input string) ([]AdGuardUpstream, error) {
	var data struct {
		Upstreams []AdGuardUpstream `json:"upstreams"`
	}
	if err := json.Unmarshal([]byte(input), &data); err != nil {
		return nil, fmt.Errorf("unmarshal adguard upstreams: %w", err)
	}
	return data.Upstreams, nil
}

type AdGuardCollector struct {
	mu        sync.RWMutex
	apiURL    string
	password  string
	client    *httpclient.SafeClient
	current   *AdGuardStatus
	upstreams []AdGuardUpstream
}

func NewAdGuardCollector(apiURL, password string) *AdGuardCollector {
	// No default API URL - integrations must be explicitly configured
	// Parse the API URL to get the allowed host
	allowedHosts := []string{}
	if apiURL != "" {
		if u, err := url.Parse(apiURL); err == nil {
			allowedHosts = append(allowedHosts, u.Host)
		}
	}
	// Allow loopback for tests
	allowedHosts = append(allowedHosts, "localhost:3000", "127.0.0.1:3000", "[::1]:3000")
	return &AdGuardCollector{
		apiURL:   apiURL,
		password: password,
		client: httpclient.NewSafeClient(
			httpclient.WithAllowedHosts(allowedHosts...),
			httpclient.WithAllowPrivateIPs(),
			httpclient.WithTimeout(5*time.Second),
		),
	}
}

// NewAdGuardCollectorWithClient creates a collector with a custom HTTP client (for testing).
func NewAdGuardCollectorWithClient(apiURL, password string, client *httpclient.SafeClient) *AdGuardCollector {
	return &AdGuardCollector{
		apiURL:   apiURL,
		password: password,
		client:   client,
	}
}

func (c *AdGuardCollector) Collect() (*AdGuardStatus, error) {
	// Fail closed if not configured
	if c.apiURL == "" {
		return &AdGuardStatus{
			Configured:  false,
			Available:   false,
			Healthy:     false,
			Stale:       false,
			Error:       "AdGuard not configured: missing api_url",
			CollectedAt: time.Now(),
		}, fmt.Errorf("AdGuard not configured: missing api_url")
	}

	// Fetch status from /control/status endpoint
	statusURL := c.apiURL + "/status"
	req, err := http.NewRequest("GET", statusURL, nil)
	if err != nil {
		return &AdGuardStatus{
			Configured:  true,
			Available:   false,
			Healthy:     false,
			Stale:       false,
			Error:       fmt.Sprintf("create status request: %v", err),
			CollectedAt: time.Now(),
		}, fmt.Errorf("create status request: %w", err)
	}
	if c.password != "" {
		req.SetBasicAuth("admin", c.password)
	}

	resp, err := c.client.Do(req)
	if err != nil {
		return &AdGuardStatus{
			Configured:  true,
			Available:   false,
			Healthy:     false,
			Stale:       false,
			Error:       fmt.Sprintf("fetch adguard status: %v", err),
			CollectedAt: time.Now(),
		}, fmt.Errorf("fetch adguard status: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return &AdGuardStatus{
			Configured:  true,
			Available:   false,
			Healthy:     false,
			Stale:       false,
			Error:       fmt.Sprintf("adguard status: %s", resp.Status),
			CollectedAt: time.Now(),
		}, fmt.Errorf("adguard status: %s", resp.Status)
	}

	var status AdGuardStatus
	if err := json.NewDecoder(resp.Body).Decode(&status); err != nil {
		return &AdGuardStatus{
			Configured:  true,
			Available:   false,
			Healthy:     false,
			Stale:       false,
			Error:       fmt.Sprintf("decode adguard status: %v", err),
			CollectedAt: time.Now(),
		}, fmt.Errorf("decode adguard status: %w", err)
	}

	// Fetch upstreams from /control/dns_info endpoint (non-blocking, partial failure OK)
	upstreamsURL := c.apiURL + "/dns_info"
	req2, err := http.NewRequest("GET", upstreamsURL, nil)
	if err != nil {
		// Log but don't fail status collection
		return c.finalizeStatus(&status, nil, fmt.Sprintf("create upstreams request: %v", err))
	}
	if c.password != "" {
		req2.SetBasicAuth("admin", c.password)
	}

	resp2, err := c.client.Do(req2)
	if err != nil {
		// Upstreams fetch failed - return status but with error
		return c.finalizeStatus(&status, nil, fmt.Sprintf("fetch adguard upstreams: %v", err))
	}
	defer resp2.Body.Close()

	var upstreams []AdGuardUpstream
	if resp2.StatusCode == http.StatusOK {
		var data struct {
			Upstreams []AdGuardUpstream `json:"upstreams"`
		}
		if err := json.NewDecoder(resp2.Body).Decode(&data); err == nil {
			upstreams = data.Upstreams
		}
	}

	return c.finalizeStatus(&status, upstreams, "")
}

func (c *AdGuardCollector) finalizeStatus(status *AdGuardStatus, upstreams []AdGuardUpstream, upstreamErr string) (*AdGuardStatus, error) {
	now := time.Now()
	status.Configured = true
	status.Available = true
	status.Healthy = status.Running && status.ProtectionEnabled
	status.Stale = false
	status.Error = upstreamErr
	status.LastSuccess = now
	status.CollectedAt = now

	c.mu.Lock()
	c.current = status
	if upstreams != nil {
		c.upstreams = upstreams
	}
	c.mu.Unlock()

	if upstreamErr != "" {
		return status, fmt.Errorf("%s", upstreamErr)
	}
	return status, nil
}

func (c *AdGuardCollector) Get() *AdGuardStatus {
	c.mu.RLock()
	defer c.mu.RUnlock()
	if c.current == nil {
		// Never collected
		return &AdGuardStatus{
			Configured:  true,
			Available:   false,
			Healthy:     false,
			Stale:       false,
			Error:       "never collected",
			CollectedAt: time.Now(),
		}
	}
	now := time.Now()
	age := now.Sub(c.current.CollectedAt)
	stale := age > 5*time.Minute
	offline := age > 15*time.Minute

	return &AdGuardStatus{
		Running:           c.current.Running,
		ProtectionEnabled: c.current.ProtectionEnabled,
		DNSQueries:        c.current.DNSQueries,
		BlockedQueries:    c.current.BlockedQueries,
		AvgProcessingTime: c.current.AvgProcessingTime,
		Version:           c.current.Version,
		Configured:        true,
		Available:         !offline,
		Healthy:           !offline && c.current.Running && c.current.ProtectionEnabled && c.current.Error == "",
		Stale:             stale && !offline,
		Error:             c.current.Error,
		LastSuccess:       c.current.LastSuccess,
		CollectedAt:       c.current.CollectedAt,
	}
}

func (c *AdGuardCollector) GetUpstreams() []AdGuardUpstream {
	c.mu.RLock()
	defer c.mu.RUnlock()
	if c.upstreams == nil {
		return []AdGuardUpstream{}
	}
	result := make([]AdGuardUpstream, len(c.upstreams))
	copy(result, c.upstreams)
	return result
}

func (c *AdGuardCollector) Start(ctx context.Context, intervalSeconds int) {
	if intervalSeconds <= 0 {
		intervalSeconds = 30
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
