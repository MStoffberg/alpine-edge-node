package collectors

import (
	"os/exec"
	"testing"
	"time"
)

func TestRouterCollector_ParseReachabilityResult(t *testing.T) {
	tests := []struct {
		name          string
		reachable     bool
		latency       time.Duration
		timestamp     time.Time
		wantReachable bool
		wantLatency   time.Duration
		wantTimestamp time.Time
	}{
		{
			name:          "reachable with latency",
			reachable:     true,
			latency:       800 * time.Microsecond,
			timestamp:     time.Date(2026, 11, 28, 10, 30, 0, 0, time.UTC),
			wantReachable: true,
			wantLatency:   800 * time.Microsecond,
			wantTimestamp: time.Date(2026, 11, 28, 10, 30, 0, 0, time.UTC),
		},
		{
			name:          "unreachable",
			reachable:     false,
			latency:       0,
			timestamp:     time.Date(2026, 11, 28, 10, 25, 0, 0, time.UTC),
			wantReachable: false,
			wantLatency:   0,
			wantTimestamp: time.Date(2026, 11, 28, 10, 25, 0, 0, time.UTC),
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			result := RouterReachabilityResult{
				Reachable: tt.reachable,
				Latency:   tt.latency,
				Timestamp: tt.timestamp,
			}

			if result.Reachable != tt.wantReachable {
				t.Errorf("Reachable = %v, want %v", result.Reachable, tt.wantReachable)
			}
			if result.Latency != tt.wantLatency {
				t.Errorf("Latency = %v, want %v", result.Latency, tt.wantLatency)
			}
			if !result.Timestamp.Equal(tt.wantTimestamp) {
				t.Errorf("Timestamp = %v, want %v", result.Timestamp, tt.wantTimestamp)
			}
		})
	}
}

func TestRouterCollector_CalculateObservedAvailability(t *testing.T) {
	now := time.Date(2026, 11, 28, 12, 0, 0, 0, time.UTC)

	tests := []struct {
		name           string
		checks         []RouterReachabilityResult
		window         time.Duration
		wantPercentage float64
	}{
		{
			name: "all reachable",
			checks: []RouterReachabilityResult{
				{Reachable: true, Timestamp: now.Add(-5 * time.Minute)},
				{Reachable: true, Timestamp: now.Add(-10 * time.Minute)},
				{Reachable: true, Timestamp: now.Add(-15 * time.Minute)},
			},
			window:         20 * time.Minute,
			wantPercentage: 100,
		},
		{
			name: "half reachable",
			checks: []RouterReachabilityResult{
				{Reachable: true, Timestamp: now.Add(-5 * time.Minute)},
				{Reachable: false, Timestamp: now.Add(-10 * time.Minute)},
				{Reachable: true, Timestamp: now.Add(-15 * time.Minute)},
				{Reachable: false, Timestamp: now.Add(-20 * time.Minute)},
			},
			window:         25 * time.Minute,
			wantPercentage: 50,
		},
		{
			name: "none reachable",
			checks: []RouterReachabilityResult{
				{Reachable: false, Timestamp: now.Add(-5 * time.Minute)},
				{Reachable: false, Timestamp: now.Add(-10 * time.Minute)},
			},
			window:         15 * time.Minute,
			wantPercentage: 0,
		},
		{
			name:           "empty checks",
			checks:         []RouterReachabilityResult{},
			window:         10 * time.Minute,
			wantPercentage: 100.0, // Function returns 100.0 for empty results
		},
		{
			name: "checks outside window",
			checks: []RouterReachabilityResult{
				{Reachable: true, Timestamp: now.Add(-60 * time.Minute)},
				{Reachable: true, Timestamp: now.Add(-70 * time.Minute)},
			},
			window:         30 * time.Minute,
			wantPercentage: 100.0, // All checks outside window -> returns 100.0
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			percentage := CalculateObservedAvailability(tt.checks, tt.window, now)
			if percentage != tt.wantPercentage {
				t.Errorf("CalculateObservedAvailability() = %f, want %f", percentage, tt.wantPercentage)
			}
		})
	}
}

func TestRouterCollector_DetectDefaultGateway(t *testing.T) {
	// This test is informational - it will only pass on systems with a default route
	// It's here to verify the function doesn't panic
	t.Run("detect gateway", func(t *testing.T) {
		gateway, err := DetectDefaultGateway()
		if err != nil {
			t.Logf("No default gateway found (expected in test env): %v", err)
			return
		}
		if gateway == "" {
			t.Errorf("Expected non-empty gateway")
		}
		t.Logf("Detected gateway: %s", gateway)
	})
}

func TestRouterCollector_CheckReachability(t *testing.T) {
	// Test reachability check against a known local IP
	// Using 127.0.0.1 which should be reachable
	t.Run("icmp reachable", func(t *testing.T) {
		reachable, latency, _ := func() (bool, time.Duration, string) {
			start := time.Now()
			cmd := exec.Command("ping", "-c", "1", "-W", "2", "127.0.0.1")
			err := cmd.Run()
			return err == nil, time.Since(start), ""
		}()
		if !reachable {
			t.Errorf("Expected 127.0.0.1 to be reachable via ICMP")
		}
		if latency <= 0 {
			t.Errorf("Expected positive latency, got %v", latency)
		}
		t.Logf("ICMP reachable: %v, latency: %v", reachable, latency)
	})
}

func TestRouterCollector_AutoDetectConfig(t *testing.T) {
	t.Run("auto-detect enabled uses default route", func(t *testing.T) {
		c := NewRouterCollector(RouterConfig{
			AutoDetect:    true,
			MonitorMethod: "icmp",
		})
		// Just verify it doesn't panic and config is set
		if !c.config.AutoDetect {
			t.Errorf("Expected AutoDetect to be true")
		}
		if c.config.MonitorMethod != "icmp" {
			t.Errorf("Expected MonitorMethod to be icmp, got %s", c.config.MonitorMethod)
		}
	})

	t.Run("static IP when auto-detect disabled", func(t *testing.T) {
		c := NewRouterCollector(RouterConfig{
			IP:            "192.168.1.1",
			AutoDetect:    false,
			MonitorMethod: "tcp:80",
		})
		if c.config.AutoDetect {
			t.Errorf("Expected AutoDetect to be false")
		}
		if c.config.IP != "192.168.1.1" {
			t.Errorf("Expected IP to be 192.168.1.1, got %s", c.config.IP)
		}
		if c.config.MonitorMethod != "tcp:80" {
			t.Errorf("Expected MonitorMethod to be tcp:80, got %s", c.config.MonitorMethod)
		}
	})

	t.Run("override uses explicit IP when auto-detect enabled", func(t *testing.T) {
		c := NewRouterCollector(RouterConfig{
			IP:            "10.10.10.10",
			AutoDetect:    true,
			Override:      true,
			MonitorMethod: "icmp",
		})
		if !c.config.Override {
			t.Errorf("Expected Override to be true")
		}
		if c.config.IP != "10.10.10.10" {
			t.Errorf("Expected IP to be 10.10.10.10, got %s", c.config.IP)
		}
		// Override should take precedence over auto-detect
		if !c.config.AutoDetect {
			t.Errorf("Expected AutoDetect to still be true (override is separate)")
		}
	})

	t.Run("detection interval is configurable", func(t *testing.T) {
		c := NewRouterCollector(RouterConfig{
			AutoDetect:        true,
			MonitorMethod:     "icmp",
			DetectionInterval: 10 * time.Minute,
		})
		if c.detectInterval != 10*time.Minute {
			t.Errorf("Expected detectInterval to be 10m, got %v", c.detectInterval)
		}
	})
}
