package collectors

import (
	"context"
	"fmt"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

type SystemInfo struct {
	UptimeSeconds float64 `json:"uptime_seconds"`
	CPUPercent    float64 `json:"cpu_percent"`
	MemoryTotal   uint64  `json:"memory_total"`
	MemoryUsed    uint64  `json:"memory_used"`
	MemoryFree    uint64  `json:"memory_free"`

	// Honest state fields
	Configured  bool      `json:"configured"`
	Available   bool      `json:"available"`
	Healthy     bool      `json:"healthy"`
	Stale       bool      `json:"stale"`
	Error       string    `json:"error"`
	LastSuccess time.Time `json:"last_success,omitempty"`
	CollectedAt time.Time `json:"collected_at,omitempty"`
}

type SystemCollector struct {
	mu           sync.RWMutex
	lastCPUTime  time.Time
	lastCPUTotal uint64
	lastCPUIdle  uint64
	current      *SystemInfo
}

func NewSystemCollector() *SystemCollector {
	return &SystemCollector{}
}

func (c *SystemCollector) Collect() (*SystemInfo, error) {
	// Read uptime
	uptimeData, err := os.ReadFile("/proc/uptime")
	if err != nil {
		return nil, fmt.Errorf("read uptime: %w", err)
	}
	uptimeFields := strings.Fields(string(uptimeData))
	if len(uptimeFields) < 1 {
		return nil, fmt.Errorf("invalid uptime format")
	}
	uptimeSeconds, err := strconv.ParseFloat(uptimeFields[0], 64)
	if err != nil {
		return nil, fmt.Errorf("parse uptime: %w", err)
	}

	// Read CPU stats from /proc/stat
	cpuData, err := os.ReadFile("/proc/stat")
	if err != nil {
		return nil, fmt.Errorf("read cpu stat: %w", err)
	}
	cpuLines := strings.Split(string(cpuData), "\n")
	if len(cpuLines) < 1 {
		return nil, fmt.Errorf("invalid cpu stat format")
	}
	cpuFields := strings.Fields(cpuLines[0])
	if len(cpuFields) < 8 || cpuFields[0] != "cpu" {
		return nil, fmt.Errorf("invalid cpu stat header")
	}

	var total, idle uint64
	for i := 1; i < len(cpuFields); i++ {
		val, err := strconv.ParseUint(cpuFields[i], 10, 64)
		if err != nil {
			return nil, fmt.Errorf("parse cpu field %d: %w", i, err)
		}
		total += val
		if i == 4 { // idle is the 4th field (index 4, 1-based)
			idle = val
		}
	}

	var cpuPercent float64
	if c.lastCPUTime.IsZero() {
		// First call, can't calculate delta yet
		cpuPercent = 0
	} else {
		totalDelta := total - c.lastCPUTotal
		idleDelta := idle - c.lastCPUIdle
		if totalDelta > 0 {
			cpuPercent = float64(totalDelta-idleDelta) / float64(totalDelta) * 100
		}
	}

	c.lastCPUTime = time.Now()
	c.lastCPUTotal = total
	c.lastCPUIdle = idle

	// Read memory info from /proc/meminfo
	memData, err := os.ReadFile("/proc/meminfo")
	if err != nil {
		return nil, fmt.Errorf("read meminfo: %w", err)
	}

	var memTotal, memFree, memAvailable, buffers, cached uint64
	memLines := strings.Split(string(memData), "\n")
	for _, line := range memLines {
		fields := strings.Fields(line)
		if len(fields) < 2 {
			continue
		}
		key := fields[0]
		val, err := strconv.ParseUint(fields[1], 10, 64)
		if err != nil {
			continue
		}
		switch key {
		case "MemTotal:":
			memTotal = val * 1024 // Convert KB to bytes
		case "MemFree:":
			memFree = val * 1024
		case "MemAvailable:":
			memAvailable = val * 1024
		case "Buffers:":
			buffers = val * 1024
		case "Cached:":
			cached = val * 1024
		}
	}

	// Calculate used memory (total - available is more accurate than total - free)
	var memUsed uint64
	if memAvailable > 0 {
		if memTotal > memAvailable {
			memUsed = memTotal - memAvailable
		}
	} else {
		// Fallback: total - free - buffers - cached
		if memTotal > memFree+buffers+cached {
			memUsed = memTotal - memFree - buffers - cached
		}
	}

	info := &SystemInfo{
		UptimeSeconds: uptimeSeconds,
		CPUPercent:    cpuPercent,
		MemoryTotal:   memTotal,
		MemoryUsed:    memUsed,
		MemoryFree:    memFree,
		Configured:    true,
		Available:     true,
		Healthy:       true,
		Stale:         false,
		Error:         "",
		LastSuccess:   time.Now(),
		CollectedAt:   time.Now(),
	}

	c.mu.Lock()
	c.current = info
	c.mu.Unlock()

	return info, nil
}

func (c *SystemCollector) Get() *SystemInfo {
	c.mu.RLock()
	defer c.mu.RUnlock()
	if c.current == nil {
		// Return zero values if no collection has happened yet
		return &SystemInfo{
			Configured: true,
			Available:  false,
			Healthy:    false,
			Stale:      false,
			Error:      "never collected",
		}
	}
	now := time.Now()
	age := now.Sub(c.current.CollectedAt)
	stale := age > 5*time.Minute
	offline := age > 15*time.Minute

	return &SystemInfo{
		UptimeSeconds: c.current.UptimeSeconds,
		CPUPercent:    c.current.CPUPercent,
		MemoryTotal:   c.current.MemoryTotal,
		MemoryUsed:    c.current.MemoryUsed,
		MemoryFree:    c.current.MemoryFree,
		Configured:    true,
		Available:     !offline,
		Healthy:       !offline && c.current.Error == "",
		Stale:         stale && !offline,
		Error:         c.current.Error,
		LastSuccess:   c.current.LastSuccess,
		CollectedAt:   c.current.CollectedAt,
	}
}

func (c *SystemCollector) Start(ctx context.Context, intervalSeconds int) {
	if intervalSeconds <= 0 {
		intervalSeconds = 15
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
