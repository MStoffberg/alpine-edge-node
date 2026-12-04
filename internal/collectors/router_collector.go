package collectors

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os/exec"
	"strings"
	"sync"
	"time"
)

type RouterReachabilityResult struct {
	Reachable bool
	Latency   time.Duration
	Timestamp time.Time
	Error     string
	Method    string
	TargetIP  string
}

type RouterInfo struct {
	DisplayName   string    `json:"display_name"`
	IP            string    `json:"ip"`
	DetectedIP    string    `json:"detected_ip"`
	AutoDetect    bool      `json:"auto_detect"`
	Override      bool      `json:"override"`
	Reachable     bool      `json:"reachable"`
	LatencyMs     float64   `json:"latency_ms"`
	LastSuccess   time.Time `json:"last_success,omitempty"`
	Availability  float64   `json:"availability"`
	MonitorMethod string    `json:"monitor_method"`

	// Honest state fields
	Configured  bool      `json:"configured"`
	Available   bool      `json:"available"`
	Healthy     bool      `json:"healthy"`
	Stale       bool      `json:"stale"`
	Error       string    `json:"error"`
	CollectedAt time.Time `json:"collected_at,omitempty"`
}

func ParseReachabilityResult(input string) (*RouterReachabilityResult, error) {
	var result RouterReachabilityResult
	if err := json.Unmarshal([]byte(input), &result); err != nil {
		return nil, fmt.Errorf("unmarshal reachability result: %w", err)
	}
	return &result, nil
}

func CalculateObservedAvailability(results []RouterReachabilityResult, window time.Duration, now time.Time) float64 {
	if len(results) == 0 {
		return 100.0
	}

	cutoff := now.Add(-window)
	var total, successful int
	for _, r := range results {
		if r.Timestamp.After(cutoff) {
			total++
			if r.Reachable {
				successful++
			}
		}
	}

	if total == 0 {
		return 100.0
	}
	return float64(successful) / float64(total) * 100
}

func DetectDefaultGateway() (string, error) {
	cmd := exec.Command("ip", "-4", "route", "show", "default")
	output, err := cmd.Output()
	if err != nil {
		return "", fmt.Errorf("failed to run ip route: %w", err)
	}

	lines := strings.Split(string(output), "\n")
	for _, line := range lines {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "default via ") {
			parts := strings.Fields(line)
			if len(parts) >= 3 {
				gateway := parts[2]
				if ip := net.ParseIP(gateway); ip != nil {
					return gateway, nil
				}
			}
		}
	}
	return "", fmt.Errorf("no default gateway found")
}

type RouterCollector struct {
	mu             sync.RWMutex
	config         RouterConfig
	client         *http.Client
	current        *RouterInfo
	history        []RouterReachabilityResult
	maxHistory     int
	lastDetect     time.Time
	detectInterval time.Duration
}

type RouterConfig struct {
	IP                 string
	AutoDetect         bool
	Override           bool
	MonitorMethod      string
	DetectionInterval  time.Duration
	PingInterval       int
	AvailabilityWindow time.Duration
}

func NewRouterCollector(config RouterConfig) *RouterCollector {
	if config.PingInterval <= 0 {
		config.PingInterval = 10
	}
	if config.AvailabilityWindow <= 0 {
		config.AvailabilityWindow = 24 * time.Hour
	}
	if config.MonitorMethod == "" {
		config.MonitorMethod = "icmp"
	}
	if config.DetectionInterval <= 0 {
		config.DetectionInterval = 5 * time.Minute
	}
	return &RouterCollector{
		config:         config,
		client:         &http.Client{Timeout: 5 * time.Second},
		maxHistory:     1000,
		detectInterval: config.DetectionInterval,
	}
}

func (c *RouterCollector) detectGateway() (string, error) {
	// If override is set and explicit IP is configured, use it
	if c.config.Override && c.config.IP != "" {
		return c.config.IP, nil
	}
	if !c.config.AutoDetect {
		return c.config.IP, nil
	}
	gateway, err := DetectDefaultGateway()
	if err != nil {
		return "", err
	}
	return gateway, nil
}

func (c *RouterCollector) checkReachability(targetIP, method string) (bool, time.Duration, string) {
	var latency time.Duration
	var err error
	var reachable bool

	start := time.Now()

	switch method {
	case "icmp":
		cmd := exec.Command("ping", "-c", "1", "-W", "2", targetIP)
		err = cmd.Run()
		latency = time.Since(start)
		reachable = err == nil
		if !reachable {
			return false, latency, "icmp timeout"
		}
	case "tcp:80", "tcp:443", "tcp:22":
		port := strings.TrimPrefix(method, "tcp:")
		conn, err := net.DialTimeout("tcp", targetIP+":"+port, 2*time.Second)
		latency = time.Since(start)
		reachable = err == nil
		if conn != nil {
			conn.Close()
		}
		if !reachable {
			return false, latency, fmt.Sprintf("tcp/%s connection failed", port)
		}
	default:
		// Fallback to ICMP
		cmd := exec.Command("ping", "-c", "1", "-W", "2", targetIP)
		err = cmd.Run()
		latency = time.Since(start)
		reachable = err == nil
		if !reachable {
			return false, latency, "icmp timeout (fallback)"
		}
	}

	return reachable, latency, ""
}

func (c *RouterCollector) Collect() (*RouterInfo, error) {
	targetIP, err := c.detectGateway()
	if err != nil {
		// If auto-detect fails and we have a static IP, use that
		if c.config.IP != "" {
			targetIP = c.config.IP
		} else {
			return nil, fmt.Errorf("failed to determine router IP: %w", err)
		}
	}

	method := c.config.MonitorMethod
	if method == "" {
		method = "icmp"
	}

	reachable, latency, checkErr := c.checkReachability(targetIP, method)

	latencyMs := float64(latency.Milliseconds())

	result := RouterReachabilityResult{
		Reachable: reachable,
		Latency:   latency,
		Timestamp: time.Now(),
		Method:    method,
		TargetIP:  targetIP,
	}
	if checkErr != "" {
		result.Error = checkErr
	}

	c.mu.Lock()
	c.history = append(c.history, result)
	if len(c.history) > c.maxHistory {
		c.history = c.history[1:]
	}
	c.mu.Unlock()

	availability := CalculateObservedAvailability(c.history, c.config.AvailabilityWindow, time.Now())

	var lastSuccess time.Time
	if reachable {
		lastSuccess = time.Now()
	} else {
		c.mu.RLock()
		for i := len(c.history) - 1; i >= 0; i-- {
			if c.history[i].Reachable {
				lastSuccess = c.history[i].Timestamp
				break
			}
		}
		c.mu.RUnlock()
	}

	now := time.Now()
	info := &RouterInfo{
		DisplayName:   "Router",
		IP:            c.config.IP,
		DetectedIP:    targetIP,
		AutoDetect:    c.config.AutoDetect,
		Override:      c.config.Override,
		Reachable:     reachable,
		LatencyMs:     latencyMs,
		LastSuccess:   lastSuccess,
		Availability:  availability,
		MonitorMethod: method,
		Configured:    c.config.IP != "" || c.config.AutoDetect,
		Available:     true,
		Healthy:       reachable && checkErr == "",
		Stale:         false,
		Error:         checkErr,
		CollectedAt:   now,
	}

	c.mu.Lock()
	c.current = info
	c.mu.Unlock()

	return info, nil
}

func (c *RouterCollector) Get() *RouterInfo {
	c.mu.RLock()
	defer c.mu.RUnlock()
	if c.current == nil {
		// Never collected
		return &RouterInfo{
			Configured:  c.config.IP != "" || c.config.AutoDetect,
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

	return &RouterInfo{
		DisplayName:   c.current.DisplayName,
		IP:            c.current.IP,
		DetectedIP:    c.current.DetectedIP,
		AutoDetect:    c.current.AutoDetect,
		Override:      c.current.Override,
		Reachable:     c.current.Reachable,
		LatencyMs:     c.current.LatencyMs,
		LastSuccess:   c.current.LastSuccess,
		Availability:  c.current.Availability,
		MonitorMethod: c.current.MonitorMethod,
		Configured:    c.current.Configured,
		Available:     !offline,
		Healthy:       !offline && c.current.Reachable && c.current.Error == "",
		Stale:         stale && !offline,
		Error:         c.current.Error,
		CollectedAt:   c.current.CollectedAt,
	}
}

func (c *RouterCollector) GetHistory() []RouterReachabilityResult {
	c.mu.RLock()
	defer c.mu.RUnlock()
	result := make([]RouterReachabilityResult, len(c.history))
	copy(result, c.history)
	return result
}

func (c *RouterCollector) Start(ctx context.Context, intervalSeconds int) {
	if intervalSeconds <= 0 {
		intervalSeconds = 60
	}
	ticker := time.NewTicker(time.Duration(intervalSeconds) * time.Second)
	defer ticker.Stop()

	detectTicker := time.NewTicker(c.detectInterval)
	defer detectTicker.Stop()

	// Initial collection
	c.Collect()

	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			c.Collect()
		case <-detectTicker.C:
			// Re-detect gateway in case of DHCP changes
			if c.config.AutoDetect {
				c.Collect()
			}
		}
	}
}
