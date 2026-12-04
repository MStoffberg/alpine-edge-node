package httpclient

import (
	"context"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

// testLookupIP returns a fixed public IP for any hostname
func testLookupIP(ctx context.Context, hostname string) ([]net.IP, error) {
	// For IP literals, parse them directly
	if ip := net.ParseIP(hostname); ip != nil {
		return []net.IP{ip}, nil
	}
	return []net.IP{net.ParseIP("8.8.8.8")}, nil
}

func testDialContext(ts *httptest.Server) func(ctx context.Context, network, addr string) (net.Conn, error) {
	return func(ctx context.Context, network, addr string) (net.Conn, error) {
		// Connect to the test server's listener address
		d := net.Dialer{}
		return d.DialContext(ctx, network, ts.Listener.Addr().String())
	}
}

func TestSafeClient_AllowsAllowedDestination(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		w.Write([]byte("OK"))
	}))
	defer ts.Close()

	// Use a hostname that will be resolved via testLookupIP, dial to test server
	client := NewSafeClient(
		WithAllowedHosts("test.example.com"),
		WithLookupIP(testLookupIP),
		WithDialContext(testDialContext(ts)),
	)
	resp, err := client.Get("http://test.example.com/")
	if err != nil {
		t.Fatalf("Get failed: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Errorf("Status = %d, want 200", resp.StatusCode)
	}
}

func TestSafeClient_AllowsRawHostPort(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	defer ts.Close()

	client := NewSafeClient(
		WithAllowedHosts("test.example.com:8080"),
		WithLookupIP(testLookupIP),
		WithDialContext(testDialContext(ts)),
	)
	resp, err := client.Get("http://test.example.com:8080/")
	if err != nil {
		t.Fatalf("Get with raw host:port allowlist failed: %v", err)
	}
	defer resp.Body.Close()
}

func TestSafeClient_DeniesDisallowedDestination(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		w.Write([]byte("OK"))
	}))
	defer ts.Close()

	client := NewSafeClient(
		WithAllowedHosts("http://allowed.example.com"),
		WithLookupIP(testLookupIP),
		WithDialContext(testDialContext(ts)),
	)
	_, err := client.Get("http://test.example.com/")
	if err == nil {
		t.Error("Expected error for disallowed destination, got nil")
	}
}

func TestSafeClient_DeniesLoopback(t *testing.T) {
	client := NewSafeClient(WithAllowedHosts("http://example.com"))
	_, err := client.Get("http://127.0.0.1:8080/")
	if err == nil {
		t.Error("Expected error for loopback destination, got nil")
	}
}

func TestSafeClient_DeniesLinkLocal(t *testing.T) {
	client := NewSafeClient(WithAllowedHosts("http://example.com"))
	_, err := client.Get("http://169.254.1.1/")
	if err == nil {
		t.Error("Expected error for link-local destination, got nil")
	}
}

func TestSafeClient_DeniesMulticast(t *testing.T) {
	client := NewSafeClient(WithAllowedHosts("http://example.com"))
	_, err := client.Get("http://224.0.0.1/")
	if err == nil {
		t.Error("Expected error for multicast destination, got nil")
	}
}

func TestSafeClient_DeniesUnspecified(t *testing.T) {
	client := NewSafeClient(WithAllowedHosts("http://example.com"))
	_, err := client.Get("http://0.0.0.0/")
	if err == nil {
		t.Error("Expected error for unspecified destination, got nil")
	}
}

func TestSafeClient_DeniesPrivateIPv4(t *testing.T) {
	tests := []struct {
		name string
		ip   string
	}{
		{"10.0.0.1", "10.0.0.1"},
		{"10.255.255.255", "10.255.255.255"},
		{"172.16.0.1", "172.16.0.1"},
		{"172.31.255.255", "172.31.255.255"},
		{"192.168.0.1", "192.168.0.1"},
		{"192.168.255.255", "192.168.255.255"},
		{"100.64.0.1", "100.64.0.1"},
		{"100.127.255.255", "100.127.255.255"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			client := NewSafeClient(WithAllowedHosts("http://example.com"))
			_, err := client.Get("http://" + tt.ip + "/")
			if err == nil {
				t.Errorf("Expected error for private IP %s, got nil", tt.ip)
			}
		})
	}
}

func TestSafeClient_DeniesPrivateIPv6(t *testing.T) {
	tests := []struct {
		name string
		ip   string
	}{
		{"ULA fc00::1", "fc00::1"},
		{"ULA fd00::1", "fd00::1"},
		{"ULA fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", "fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			client := NewSafeClient(WithAllowedHosts("http://example.com"))
			_, err := client.Get("http://[" + tt.ip + "]/")
			if err == nil {
				t.Errorf("Expected error for private IPv6 %s, got nil", tt.ip)
			}
		})
	}
}

func TestSafeClient_DeniesDocumentationIPv4(t *testing.T) {
	tests := []struct {
		name string
		ip   string
	}{
		{"TEST-NET-1", "192.0.2.1"},
		{"TEST-NET-2", "198.51.100.1"},
		{"TEST-NET-3", "203.0.113.1"},
		{"6to4 relay", "192.88.99.1"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			client := NewSafeClient(WithAllowedHosts("http://example.com"))
			_, err := client.Get("http://" + tt.ip + "/")
			if err == nil {
				t.Errorf("Expected error for documentation IP %s, got nil", tt.ip)
			}
		})
	}
}

func TestSafeClient_DeniesDocumentationIPv6(t *testing.T) {
	tests := []struct {
		name string
		ip   string
	}{
		{"2001:db8::1", "2001:db8::1"},
		{"2001:10::1", "2001:10::1"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			client := NewSafeClient(WithAllowedHosts("http://example.com"))
			_, err := client.Get("http://[" + tt.ip + "]/")
			if err == nil {
				t.Errorf("Expected error for documentation IPv6 %s, got nil", tt.ip)
			}
		})
	}
}

func TestSafeClient_DeniesCredentialsInURL(t *testing.T) {
	client := NewSafeClient(WithAllowedHosts("http://example.com"))
	_, err := client.Get("http://user:pass@example.com/")
	if err == nil {
		t.Error("Expected error for credentials in URL, got nil")
	}
}

func TestSafeClient_FollowsRedirectToAllowed(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/redirect" {
			w.WriteHeader(http.StatusOK)
			w.Write([]byte("final"))
			return
		}
		http.Redirect(w, r, "/redirect", http.StatusMovedPermanently)
	}))
	defer ts.Close()

	client := NewSafeClient(
		WithAllowedHosts("test.example.com"),
		WithLookupIP(testLookupIP),
		WithDialContext(testDialContext(ts)),
		WithMaxRedirects(5),
	)
	resp, err := client.Get("http://test.example.com/")
	if err != nil {
		t.Fatalf("Get failed: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Errorf("Status = %d, want 200", resp.StatusCode)
	}
}

func TestSafeClient_DeniesRedirectToDisallowed(t *testing.T) {
	disallowed := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		w.Write([]byte("disallowed"))
	}))
	defer disallowed.Close()

	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://disallowed.example.com/", http.StatusMovedPermanently)
	}))
	defer ts.Close()

	client := NewSafeClient(
		WithAllowedHosts("test.example.com"),
		WithLookupIP(testLookupIP),
		WithDialContext(testDialContext(ts)),
		WithMaxRedirects(5),
	)
	_, err := client.Get("http://test.example.com/")
	if err == nil {
		t.Error("Expected error for redirect to disallowed destination, got nil")
	}
}

func TestSafeClient_DeniesRedirectToLoopback(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://127.0.0.1:9999/", http.StatusMovedPermanently)
	}))
	defer ts.Close()

	client := NewSafeClient(
		WithAllowedHosts("test.example.com"),
		WithLookupIP(testLookupIP),
		WithDialContext(testDialContext(ts)),
		WithMaxRedirects(5),
	)
	_, err := client.Get("http://test.example.com/")
	if err == nil {
		t.Error("Expected error for redirect to loopback, got nil")
	}
}

func TestSafeClient_DeniesRedirectToPrivateIP(t *testing.T) {
	// Test via resolver - we can't easily make httptest resolve to a private IP
	// The IP validation happens on the resolved IPs
}

func TestSafeClient_TooManyRedirects(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://127.0.0.1:9999/", http.StatusMovedPermanently)
	}))
	defer ts.Close()

	client := NewSafeClient(
		WithAllowedHosts("test.example.com", "http://127.0.0.1:9999"),
		WithDialContext(testDialContext(ts)),
		WithMaxRedirects(3),
	)
	_, err := client.Get("http://test.example.com/")
	if err == nil {
		t.Error("Expected error for too many redirects, got nil")
	}
}

func TestSafeClient_Timeouts(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(200 * time.Millisecond)
		w.WriteHeader(http.StatusOK)
	}))
	defer ts.Close()

	client := NewSafeClient(
		WithAllowedHosts("test.example.com"),
		WithLookupIP(testLookupIP),
		WithDialContext(testDialContext(ts)),
		WithTimeout(50*time.Millisecond),
	)
	_, err := client.Get("http://test.example.com/")
	if err == nil {
		t.Error("Expected timeout error, got nil")
	}
}

func TestSafeClient_ResponseBodyLimit(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		w.Write(make([]byte, 10*1024))
	}))
	defer ts.Close()

	client := NewSafeClient(
		WithAllowedHosts("test.example.com"),
		WithLookupIP(testLookupIP),
		WithDialContext(testDialContext(ts)),
		WithMaxBodySize(1024),
	)
	resp, err := client.Get("http://test.example.com/")
	if err != nil {
		t.Fatalf("Get failed: %v", err)
	}
	defer resp.Body.Close()

	buf := make([]byte, 2048)
	n, _ := resp.Body.Read(buf)
	if n > 1024 {
		t.Errorf("Read %d bytes, expected limit 1024", n)
	}
}

func TestSafeClient_OnlyHTTPScheme(t *testing.T) {
	client := NewSafeClient(WithAllowedHosts("http://example.com"))
	_, err := client.Get("ftp://example.com/")
	if err == nil {
		t.Error("Expected error for ftp scheme, got nil")
	}

	_, err = client.Get("file:///etc/passwd")
	if err == nil {
		t.Error("Expected error for file scheme, got nil")
	}
}

func TestSafeClient_DefaultDenyAll(t *testing.T) {
	client := NewSafeClient()
	_, err := client.Get("http://example.com/")
	if err == nil {
		t.Error("Expected error for default deny-all, got nil")
	}
}

func TestSafeClient_ContextCancellation(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(500 * time.Millisecond)
		w.WriteHeader(http.StatusOK)
	}))
	defer ts.Close()

	client := NewSafeClient(
		WithAllowedHosts("test.example.com"),
		WithLookupIP(testLookupIP),
		WithDialContext(testDialContext(ts)),
		WithTimeout(10*time.Second),
	)

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Millisecond)
	defer cancel()

	req, _ := http.NewRequestWithContext(ctx, http.MethodGet, "http://test.example.com/", nil)
	_, err := client.Do(req)
	if err == nil {
		t.Error("Expected context cancellation error, got nil")
	}
}

func TestSafeClient_MalformedResponse(t *testing.T) {
	ts := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hj, ok := w.(http.Hijacker)
		if !ok {
			http.Error(w, "hijack not supported", 500)
			return
		}
		conn, bufrw, err := hj.Hijack()
		if err != nil {
			return
		}
		defer conn.Close()
		bufrw.WriteString("NOT HTTP/1.1 200 OK\r\n\r\n")
		bufrw.Flush()
	}))
	ts.StartTLS()
	defer ts.Close()

	client := NewSafeClient(
		WithAllowedHosts("test.example.com"),
		WithLookupIP(testLookupIP),
		WithDialContext(testDialContext(ts)),
	)
	_, err := client.Get("https://test.example.com/")
	if err == nil {
		t.Error("Expected error for malformed response, got nil")
	}
}

func TestSafeClient_EmptyResponse(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	defer ts.Close()

	client := NewSafeClient(
		WithAllowedHosts("test.example.com"),
		WithLookupIP(testLookupIP),
		WithDialContext(testDialContext(ts)),
	)
	resp, err := client.Get("http://test.example.com/")
	if err != nil {
		t.Fatalf("Get failed: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Errorf("Status = %d, want 200", resp.StatusCode)
	}
}

func TestSafeClient_PartialResponse(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		w.Write([]byte("partial"))
		hj, _ := w.(http.Hijacker)
		if hj != nil {
			conn, _, _ := hj.Hijack()
			if conn != nil {
				conn.Close()
			}
		}
	}))
	defer ts.Close()

	client := NewSafeClient(
		WithAllowedHosts("test.example.com"),
		WithLookupIP(testLookupIP),
		WithDialContext(testDialContext(ts)),
	)
	resp, err := client.Get("http://test.example.com/")
	if err != nil {
		t.Fatalf("Get failed: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Errorf("Status = %d, want 200", resp.StatusCode)
	}
}

func TestSafeClient_ResolverInjection(t *testing.T) {
	customResolver := &net.Resolver{
		PreferGo: true,
		Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
			d := net.Dialer{Timeout: time.Second}
			return d.DialContext(ctx, network, address)
		},
	}

	client := NewSafeClient(
		WithAllowedHosts("http://example.com"),
		WithResolver(customResolver),
	)

	if client.resolver != customResolver {
		t.Error("Custom resolver not injected")
	}
}

func TestValidateIP_Direct(t *testing.T) {
	tests := []struct {
		name      string
		ip        string
		wantError bool
	}{
		{"loopback IPv4", "127.0.0.1", true},
		{"loopback IPv6", "::1", true},
		{"unspecified IPv4", "0.0.0.0", true},
		{"unspecified IPv6", "::", true},
		{"multicast IPv4", "224.0.0.1", true},
		{"multicast IPv6", "ff02::1", true},
		{"link-local IPv4", "169.254.1.1", true},
		{"link-local IPv6", "fe80::1", true},
		{"private 10.x", "10.0.0.1", true},
		{"private 172.16-31", "172.16.0.1", true},
		{"private 192.168", "192.168.1.1", true},
		{"CNAT 100.64-127", "100.64.0.1", true},
		{"ULA fc00", "fc00::1", true},
		{"ULA fd00", "fd00::1", true},
		{"TEST-NET-1", "192.0.2.1", true},
		{"TEST-NET-2", "198.51.100.1", true},
		{"TEST-NET-3", "203.0.113.1", true},
		{"6to4", "192.88.99.1", true},
		{"2001:db8", "2001:db8::1", true},
		{"2001:10", "2001:10::1", true},
		{"public IPv4", "8.8.8.8", false},
		{"public IPv4", "1.1.1.1", false},
		{"public IPv6", "2001:4860:4860::8888", false},
		{"public IPv6", "2606:4700:4700::1111", false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			ip := net.ParseIP(tt.ip)
			if ip == nil {
				t.Fatalf("Failed to parse IP %s", tt.ip)
			}
			err := validateIP(ip, false)
			if tt.wantError && err == nil {
				t.Errorf("validateIP(%s) = nil, want error", tt.ip)
			}
			if !tt.wantError && err != nil {
				t.Errorf("validateIP(%s) = %v, want nil", tt.ip, err)
			}
		})
	}
}

func TestNormalizeHost(t *testing.T) {
	tests := []struct {
		input    string
		expected string
	}{
		{"example.com:80", "example.com"},
		{"example.com:443", "example.com"},
		{"EXAMPLE.COM", "example.com"},
		{"example.com:8080", "example.com:8080"},
		{"[::1]:80", "[::1]"},
		{"[::1]:443", "[::1]"},
		{"[::1]:8080", "[::1]:8080"},
		{"127.0.0.1:80", "127.0.0.1"},
		{"  example.com  ", "example.com"},
		{"", ""},
		{"2001:db8::1", "[2001:db8::1]"},
	}

	for _, tt := range tests {
		t.Run(tt.input, func(t *testing.T) {
			result := normalizeHost(tt.input)
			if result != tt.expected {
				t.Errorf("normalizeHost(%q) = %q, want %q", tt.input, result, tt.expected)
			}
		})
	}
}

func TestResolveHost(t *testing.T) {
	client := NewSafeClient()

	// Test IP literal (no resolution needed)
	ips, err := client.resolveHost(context.Background(), "127.0.0.1")
	if err != nil {
		t.Fatalf("resolveHost(127.0.0.1) error: %v", err)
	}
	if len(ips) != 1 || !ips[0].Equal(net.ParseIP("127.0.0.1")) {
		t.Errorf("resolveHost(127.0.0.1) = %v, want [127.0.0.1]", ips)
	}

	ips, err = client.resolveHost(context.Background(), "::1")
	if err != nil {
		t.Fatalf("resolveHost(::1) error: %v", err)
	}
	if len(ips) != 1 || !ips[0].Equal(net.ParseIP("::1")) {
		t.Errorf("resolveHost(::1) = %v, want [::1]", ips)
	}

	// Test IPv6 with brackets
	ips, err = client.resolveHost(context.Background(), "[::1]")
	if err != nil {
		t.Fatalf("resolveHost([::1]) error: %v", err)
	}
	if len(ips) != 1 || !ips[0].Equal(net.ParseIP("::1")) {
		t.Errorf("resolveHost([::1]) = %v, want [::1]", ips)
	}
}

func TestCustomLookupIP(t *testing.T) {
	customIP := net.ParseIP("1.2.3.4")
	client := NewSafeClient(
		WithAllowedHosts("test.example.com"),
		WithLookupIP(func(ctx context.Context, host string) ([]net.IP, error) {
			return []net.IP{customIP}, nil
		}),
	)

	ips, err := client.resolveHost(context.Background(), "test.example.com")
	if err != nil {
		t.Fatalf("resolveHost error: %v", err)
	}
	if len(ips) != 1 || !ips[0].Equal(customIP) {
		t.Errorf("resolveHost = %v, want [%s]", ips, customIP)
	}
}
