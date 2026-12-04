package collectors

import (
	"testing"
	"time"
)

func TestSystemCollector_Collect(t *testing.T) {
	collector := NewSystemCollector()
	result, err := collector.Collect()
	if err != nil {
		t.Fatalf("Collect() returned error: %v", err)
	}

	if result == nil {
		t.Fatal("Collect() returned nil result")
	}

	// Uptime should be positive
	if result.UptimeSeconds <= 0 {
		t.Errorf("UptimeSeconds should be positive, got %v", result.UptimeSeconds)
	}

	// CPU percent should be between 0 and 100
	if result.CPUPercent < 0 || result.CPUPercent > 100 {
		t.Errorf("CPUPercent should be 0-100, got %.2f", result.CPUPercent)
	}

	// Memory should have total > 0
	if result.MemoryTotal <= 0 {
		t.Errorf("MemoryTotal should be positive, got %d", result.MemoryTotal)
	}

	// Memory used should be <= total
	if result.MemoryUsed > result.MemoryTotal {
		t.Errorf("MemoryUsed (%d) should not exceed MemoryTotal (%d)", result.MemoryUsed, result.MemoryTotal)
	}
}

func TestSystemCollector_Collect_MultipleCalls(t *testing.T) {
	collector := NewSystemCollector()

	result1, err := collector.Collect()
	if err != nil {
		t.Fatalf("First Collect() returned error: %v", err)
	}

	// Small delay to allow CPU sampling
	time.Sleep(100 * time.Millisecond)

	result2, err := collector.Collect()
	if err != nil {
		t.Fatalf("Second Collect() returned error: %v", err)
	}

	// Results should be valid
	if result1.UptimeSeconds <= 0 || result2.UptimeSeconds <= 0 {
		t.Error("UptimeSeconds should be positive on both calls")
	}
}
