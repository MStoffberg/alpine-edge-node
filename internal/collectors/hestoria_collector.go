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

type HestoriaStatus struct {
	// Hestoria API's overall health (from external API)
	OverallHealthy bool              `json:"api_healthy"`
	Version        string            `json:"version"`
	UptimeSeconds  float64           `json:"uptime_seconds"`
	Services       []HestoriaService `json:"services"`

	// Honest state fields (collector health)
	Configured  bool      `json:"configured"`
	Available   bool      `json:"available"`
	Healthy     bool      `json:"healthy"`
	Stale       bool      `json:"stale"`
	Error       string    `json:"error"`
	LastSuccess time.Time `json:"last_success,omitempty"`
	CollectedAt time.Time `json:"collected_at,omitempty"`
}

type HestoriaService struct {
	Name   string `json:"name"`
	Status string `json:"status"`
	URL    string `json:"url"`
}

func ParseHestoriaStatusJSON(input string) (*HestoriaStatus, error) {
	var raw struct {
		OverallHealthy bool              `json:"healthy"`
		Version        string            `json:"version"`
		UptimeSeconds  float64           `json:"uptime_seconds"`
		Services       []HestoriaService `json:"services"`
	}
	if err := json.Unmarshal([]byte(input), &raw); err != nil {
		return nil, fmt.Errorf("unmarshal hestoria status: %w", err)
	}
	return &HestoriaStatus{
		OverallHealthy: raw.OverallHealthy,
		Version:        raw.Version,
		UptimeSeconds:  raw.UptimeSeconds,
		Services:       raw.Services,
	}, nil
}

func DetermineOverallHealth(services []HestoriaService) bool {
	for _, svc := range services {
		if svc.Status != "running" {
			return false
		}
	}
	return true
}

type HestoriaCollector struct {
	mu      sync.RWMutex
	apiURL  string
	client  *httpclient.SafeClient
	current *HestoriaStatus
}

func NewHestoriaCollector(apiURL string) *HestoriaCollector {
	// Parse the API URL to get the allowed host
	allowedHosts := []string{}
	if apiURL != "" {
		if u, err := url.Parse(apiURL); err == nil {
			allowedHosts = append(allowedHosts, u.Host)
		}
	}
	return &HestoriaCollector{
		apiURL: apiURL,
		client: httpclient.NewSafeClient(
			httpclient.WithAllowedHosts(allowedHosts...),
			httpclient.WithAllowPrivateIPs(),
			httpclient.WithTimeout(10*time.Second),
		),
	}
}

func (c *HestoriaCollector) Collect() (*HestoriaStatus, error) {
	if c.apiURL == "" {
		status := &HestoriaStatus{Configured: false, Available: false}
		c.mu.Lock()
		c.current = status
		c.mu.Unlock()
		return status, nil
	}
	req, err := http.NewRequest("GET", c.apiURL, nil)
	if err != nil {
		return &HestoriaStatus{
			Configured:  true,
			Available:   false,
			Stale:       false,
			Error:       fmt.Sprintf("create request: %v", err),
			CollectedAt: time.Now(),
		}, fmt.Errorf("create request: %w", err)
	}

	resp, err := c.client.Do(req)
	if err != nil {
		return &HestoriaStatus{
			Configured:  true,
			Available:   false,
			Stale:       false,
			Error:       fmt.Sprintf("fetch hestoria status: %v", err),
			CollectedAt: time.Now(),
		}, fmt.Errorf("fetch hestoria status: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return &HestoriaStatus{
			Configured:  true,
			Available:   false,
			Stale:       false,
			Error:       fmt.Sprintf("hestoria status: %s", resp.Status),
			CollectedAt: time.Now(),
		}, fmt.Errorf("hestoria status: %s", resp.Status)
	}

	var status HestoriaStatus
	if err := json.NewDecoder(resp.Body).Decode(&status); err != nil {
		return &HestoriaStatus{
			Configured:  true,
			Available:   false,
			Stale:       false,
			Error:       fmt.Sprintf("decode hestoria status: %v", err),
			CollectedAt: time.Now(),
		}, fmt.Errorf("decode hestoria status: %w", err)
	}

	// Populate honest state fields on success
	now := time.Now()
	status.Configured = true
	status.Available = true
	status.Healthy = true
	status.Stale = false
	status.Error = ""
	status.LastSuccess = now
	status.CollectedAt = now

	c.mu.Lock()
	c.current = &status
	c.mu.Unlock()

	return &status, nil
}

func (c *HestoriaCollector) Get() *HestoriaStatus {
	c.mu.RLock()
	defer c.mu.RUnlock()
	if c.current == nil {
		// Never collected
		return &HestoriaStatus{
			Configured:  c.apiURL != "",
			Available:   false,
			Healthy:     false,
			Stale:       false,
			Error:       "never collected",
			CollectedAt: time.Now(),
		}
	}
	// Return a copy
	services := make([]HestoriaService, len(c.current.Services))
	copy(services, c.current.Services)
	now := time.Now()
	age := now.Sub(c.current.CollectedAt)
	stale := age > 5*time.Minute
	offline := age > 15*time.Minute

	return &HestoriaStatus{
		OverallHealthy: c.current.OverallHealthy,
		Version:        c.current.Version,
		UptimeSeconds:  c.current.UptimeSeconds,
		Services:       services,
		Configured:     c.current.Configured,
		Available:      c.current.Configured && !offline,
		Healthy:        c.current.Configured && !offline && c.current.Healthy && c.current.Error == "",
		Stale:          c.current.Configured && stale && !offline,
		Error:          c.current.Error,
		LastSuccess:    c.current.LastSuccess,
		CollectedAt:    c.current.CollectedAt,
	}
}

func (c *HestoriaCollector) Start(ctx context.Context, intervalSeconds int) {
	if intervalSeconds <= 0 {
		intervalSeconds = 120
	}
	ticker := time.NewTicker(time.Duration(intervalSeconds) * time.Second)
	defer ticker.Stop()

	// Initial collection
	c.Collect()

	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			c.Collect()
		}
	}
}
