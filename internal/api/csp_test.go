package api

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/MStoffberg/alpine-edge-node/internal/config"
)

// TestCSP_AllowsExternalScripts verifies that the CSP header allows loading
// external scripts from /assets/ without requiring 'unsafe-inline'
func TestCSP_AllowsExternalScripts(t *testing.T) {
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080

	s := NewTestServerWithConfig(cfg)

	// Fetch the root page which should contain the CSP header
	req, _ := http.NewRequest("GET", "/", nil)
	rr := httptest.NewRecorder()
	s.Router().ServeHTTP(rr, req)

	csp := rr.Header().Get("Content-Security-Policy")
	if csp == "" {
		t.Fatal("Content-Security-Policy header missing")
	}

	// CSP should allow script-src 'self' for loading from /assets/
	// but should NOT require 'unsafe-inline' since JS is in external file
	if strings.Contains(csp, "script-src") {
		// Extract just the script-src directive
		scriptSrc := ""
		for _, part := range strings.Split(csp, ";") {
			if strings.Contains(strings.TrimSpace(part), "script-src") {
				scriptSrc = strings.TrimSpace(part)
				break
			}
		}
		if strings.Contains(scriptSrc, "'unsafe-inline'") {
			t.Errorf("CSP should not require 'unsafe-inline' for scripts when using external JS file. Got: %s", csp)
		}
		if !strings.Contains(scriptSrc, "'self'") {
			t.Errorf("CSP should allow 'self' for script-src. Got: %s", csp)
		}
	}
}

// TestCSP_BlocksInlineScriptExecution verifies that inline scripts are blocked
// when CSP doesn't include 'unsafe-inline' (regression test)
func TestCSP_BlocksInlineScriptExecution(t *testing.T) {
	// This test documents the expected behavior: inline scripts should not execute
	// when CSP doesn't allow 'unsafe-inline'. The actual enforcement is done by the browser.
	// Here we verify our CSP header is correct.
	cfg := config.DefaultConfig()
	cfg.Dashboard.Bind = "127.0.0.1"
	cfg.Dashboard.Port = 8080

	s := NewTestServerWithConfig(cfg)

	req, _ := http.NewRequest("GET", "/", nil)
	rr := httptest.NewRecorder()
	s.Router().ServeHTTP(rr, req)

	csp := rr.Header().Get("Content-Security-Policy")
	// Our CSP should restrict scripts to 'self' only
	if !strings.Contains(csp, "script-src 'self'") {
		t.Errorf("CSP should restrict scripts to 'self'. Got: %s", csp)
	}
}
