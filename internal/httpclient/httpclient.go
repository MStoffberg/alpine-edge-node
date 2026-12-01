package httpclient

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// SafeClient is an HTTP client that prevents SSRF by validating destinations
// against an allowlist and denying dangerous addresses.
type SafeClient struct {
	client          *http.Client
	allowedHosts    map[string]bool // normalized host:port
	maxRedirects    int
	maxBodySize     int64
	resolver        *net.Resolver
	customLookupIP  func(context.Context, string) ([]net.IP, error)
	allowPrivateIPs bool // for testing only - allows private/loopback IPs
}

// Options for configuring SafeClient
type Option func(*SafeClient)

func WithAllowedHosts(hosts ...string) Option {
	return func(c *SafeClient) {
		c.allowedHosts = make(map[string]bool)
		for _, h := range hosts {
			host := ""
			if u, err := url.Parse(h); err == nil && u.Host != "" {
				host = normalizeHost(u.Host)
			} else {
				host = normalizeHost(h)
			}
			if host != "" {
				c.allowedHosts[host] = true
			}
		}
	}
}

func WithMaxRedirects(n int) Option {
	return func(c *SafeClient) {
		c.maxRedirects = n
	}
}

func WithTimeout(d time.Duration) Option {
	return func(c *SafeClient) {
		c.client.Timeout = d
	}
}

func WithMaxBodySize(n int64) Option {
	return func(c *SafeClient) {
		c.maxBodySize = n
	}
}

// WithResolver allows injecting a custom resolver for testing.
func WithResolver(r *net.Resolver) Option {
	return func(c *SafeClient) {
		c.resolver = r
	}
}

// WithLookupIP allows injecting a custom IP lookup function for testing.
// The function should return a list of IPs for a given hostname.
func WithLookupIP(fn func(context.Context, string) ([]net.IP, error)) Option {
	return func(c *SafeClient) {
		c.customLookupIP = fn
	}
}

// WithAllowPrivateIPs allows private and loopback IPs for testing purposes.
// WARNING: This weakens SSRF protection and should only be used in tests.
func WithAllowPrivateIPs() Option {
	return func(c *SafeClient) {
		c.allowPrivateIPs = true
	}
}

// WithDialContext allows injecting a custom dialer for the HTTP client.
// This is primarily for testing to control where connections go.
func WithDialContext(fn func(ctx context.Context, network, addr string) (net.Conn, error)) Option {
	return func(c *SafeClient) {
		c.client.Transport = &http.Transport{
			DialContext: fn,
		}
	}
}

// NewSafeClient creates a new SSRF-safe HTTP client.
// By default, all destinations are denied unless explicitly allowed via WithAllowedHosts.
func NewSafeClient(opts ...Option) *SafeClient {
	c := &SafeClient{
		client: &http.Client{
			Timeout: 10 * time.Second,
			CheckRedirect: func(req *http.Request, via []*http.Request) error {
				if len(via) >= 10 {
					return errors.New("too many redirects")
				}
				return nil
			},
		},
		maxRedirects: 10,
		maxBodySize:  1024 * 1024, // 1MB default
		resolver:     &net.Resolver{},
	}
	for _, opt := range opts {
		opt(c)
	}

	// Override CheckRedirect to validate each redirect destination
	c.client.CheckRedirect = func(req *http.Request, via []*http.Request) error {
		if len(via) >= c.maxRedirects {
			return errors.New("too many redirects")
		}
		if err := c.validateDestination(req.URL); err != nil {
			return fmt.Errorf("redirect to disallowed destination: %w", err)
		}
		return nil
	}

	return c
}

// Get performs a GET request with SSRF protection.
func (c *SafeClient) Get(targetURL string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(context.Background(), http.MethodGet, targetURL, nil)
	if err != nil {
		return nil, fmt.Errorf("create request: %w", err)
	}
	return c.Do(req)
}

// Do performs an HTTP request with SSRF protection.
func (c *SafeClient) Do(req *http.Request) (*http.Response, error) {
	if err := c.validateDestination(req.URL); err != nil {
		return nil, err
	}

	resp, err := c.client.Do(req)
	if err != nil {
		return nil, err
	}

	// Limit response body size
	if c.maxBodySize > 0 {
		resp.Body = io.NopCloser(io.LimitReader(resp.Body, c.maxBodySize))
	}

	return resp, nil
}

// validateDestination checks if a URL is allowed.
// Denies: non-http/https schemes, credentials in URL, loopback, link-local, multicast, unspecified, private ranges, and non-allowlisted hosts.
// Fail-closed: if no allowlist is configured, all destinations are denied.
// Resolves hostnames and validates all resolved IPs to prevent DNS rebinding.
func (c *SafeClient) validateDestination(u *url.URL) error {
	// Only allow http/https
	if u.Scheme != "http" && u.Scheme != "https" {
		return errors.New("only http and https schemes are allowed")
	}

	// Deny credentials in URL
	if u.User != nil {
		return errors.New("credentials in URL are not allowed")
	}

	host := normalizeHost(u.Host)
	if host == "" {
		return errors.New("empty host")
	}

	// Extract hostname (without port) for resolution
	hostname := host
	if h, _, err := net.SplitHostPort(host); err == nil {
		hostname = h
	} else if strings.HasPrefix(host, "[") && strings.Contains(host, "]") {
		// IPv6 without port: [::1]
		hostname = strings.Trim(host, "[]")
	}

	// Resolve hostname to IPs to prevent DNS rebinding
	ips, err := c.resolveHost(context.Background(), hostname)
	if err != nil {
		return fmt.Errorf("resolve host %q: %w", hostname, err)
	}

	// Validate all resolved IPs against prohibited ranges
	for _, ip := range ips {
		if err := validateIP(ip, c.allowPrivateIPs); err != nil {
			return fmt.Errorf("resolved IP %s for %s: %w", ip.String(), hostname, err)
		}
	}

	// If no allowlist configured, deny all (fail-closed)
	if len(c.allowedHosts) == 0 {
		return errors.New("no allowlist configured, all destinations denied")
	}

	// Check allowlist - if explicitly allowed, we still validated IPs above
	if c.allowedHosts[host] {
		return nil
	}
	return errors.New("destination not in allowlist")
}

// resolveHost resolves a hostname to IP addresses using the configured resolver.
func (c *SafeClient) resolveHost(ctx context.Context, hostname string) ([]net.IP, error) {
	// Skip resolution for IP literals
	if ip := net.ParseIP(hostname); ip != nil {
		return []net.IP{ip}, nil
	}

	// Use custom lookup function if provided (for testing)
	if c.customLookupIP != nil {
		return c.customLookupIP(ctx, hostname)
	}

	// Remove IPv6 brackets if present
	hostname = strings.Trim(hostname, "[]")

	ips, err := c.resolver.LookupIP(ctx, "ip", hostname)
	if err != nil {
		return nil, err
	}
	if len(ips) == 0 {
		return nil, errors.New("no IP addresses resolved")
	}
	return ips, nil
}

// validateIP checks if an IP address is in a prohibited range.
// Returns error if IP is loopback, link-local, multicast, unspecified, or private (RFC 1918 / RFC 4193).
// If allowPrivate is true, private and loopback IPs are allowed (for testing).
func validateIP(ip net.IP, allowPrivate bool) error {
	if !allowPrivate {
		// Check for loopback (127.0.0.0/8, ::1/128)
		if ip.IsLoopback() {
			return errors.New("loopback address not allowed")
		}

		// Check for unspecified (0.0.0.0, ::)
		if ip.IsUnspecified() {
			return errors.New("unspecified address not allowed")
		}

		// Check for multicast (224.0.0.0/4, ff00::/8)
		if ip.IsMulticast() {
			return errors.New("multicast address not allowed")
		}

		// Check for link-local (169.254.0.0/16, fe80::/10)
		if ip.IsLinkLocalUnicast() {
			return errors.New("link-local address not allowed")
		}

		// Check for private ranges (RFC 1918 for IPv4, RFC 4193 for IPv6)
		if isPrivateIP(ip) {
			return errors.New("private address not allowed")
		}
	}

	// Check for documentation/reserved ranges (always blocked)
	if isDocumentationIP(ip) {
		return errors.New("documentation/reserved address not allowed")
	}

	return nil
}

// isPrivateIP checks if an IP is in a private range.
func isPrivateIP(ip net.IP) bool {
	// IPv4 private ranges (RFC 1918)
	if ip4 := ip.To4(); ip4 != nil {
		// 10.0.0.0/8
		if ip4[0] == 10 {
			return true
		}
		// 172.16.0.0/12
		if ip4[0] == 172 && ip4[1] >= 16 && ip4[1] <= 31 {
			return true
		}
		// 192.168.0.0/16
		if ip4[0] == 192 && ip4[1] == 168 {
			return true
		}
		// Carrier-grade NAT (RFC 6598) 100.64.0.0/10
		if ip4[0] == 100 && ip4[1] >= 64 && ip4[1] <= 127 {
			return true
		}
		return false
	}

	// IPv6 private ranges (RFC 4193) - Unique Local Addresses (fc00::/7)
	if ip16 := ip.To16(); ip16 != nil && len(ip16) == 16 {
		// fc00::/7 (fc00:: - fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff)
		if (ip16[0] & 0xfe) == 0xfc {
			return true
		}
		// Link-local already checked via IsLinkLocalUnicast
	}
	return false
}

// isDocumentationIP checks if an IP is in a documentation/reserved range.
func isDocumentationIP(ip net.IP) bool {
	// IPv4 documentation ranges (RFC 5737)
	if ip4 := ip.To4(); ip4 != nil {
		// 192.0.2.0/24 (TEST-NET-1)
		if ip4[0] == 192 && ip4[1] == 0 && ip4[2] == 2 {
			return true
		}
		// 198.51.100.0/24 (TEST-NET-2)
		if ip4[0] == 198 && ip4[1] == 51 && ip4[2] == 100 {
			return true
		}
		// 203.0.113.0/24 (TEST-NET-3)
		if ip4[0] == 203 && ip4[1] == 0 && ip4[2] == 113 {
			return true
		}
		// 192.88.99.0/24 (6to4 relay anycast, deprecated)
		if ip4[0] == 192 && ip4[1] == 88 && ip4[2] == 99 {
			return true
		}
	}

	// IPv6 documentation ranges (RFC 3849)
	if ip16 := ip.To16(); ip16 != nil && len(ip16) == 16 {
		// 2001:db8::/32
		if len(ip16) >= 4 && ip16[0] == 0x20 && ip16[1] == 0x01 && ip16[2] == 0x0d && ip16[3] == 0xb8 {
			return true
		}
		// 2001:10::/28 (ORCHID, deprecated) - 2001:0010::/28
		if len(ip16) >= 2 && ip16[0] == 0x20 && ip16[1] == 0x01 && (ip16[2]&0xf0) == 0x00 {
			return true
		}
	}

	return false
}

// normalizeHost normalizes a host:port string for comparison.
func normalizeHost(host string) string {
	host = strings.ToLower(strings.TrimSpace(host))
	if host == "" {
		return ""
	}
	// Handle IPv6 addresses with brackets
	if strings.HasPrefix(host, "[") {
		// Find the closing bracket
		endBracket := strings.Index(host, "]")
		if endBracket != -1 {
			// Check for port after bracket
			if len(host) > endBracket+1 && host[endBracket+1] == ':' {
				port := host[endBracket+2:]
				// Remove default ports
				if port == "80" || port == "443" {
					return host[:endBracket+1]
				}
				return host
			}
			// No port
			return host
		}
	}
	// IPv4 or hostname with port
	if strings.Contains(host, ":") && !strings.Contains(host, "]") {
		parts := strings.Split(host, ":")
		if len(parts) == 2 {
			port := parts[1]
			if port == "80" || port == "443" {
				return parts[0]
			}
		}
	}
	// For IPv6 without brackets and without port (multiple colons)
	if strings.Contains(host, ":") && !strings.Contains(host, "]") && strings.Count(host, ":") > 1 {
		host = "[" + host + "]"
	}
	return host
}
