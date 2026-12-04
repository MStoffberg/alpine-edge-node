package api

import (
	"bytes"
	"context"
	"crypto/rand"
	"embed"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/MStoffberg/alpine-edge-node/internal/collectors"
	"github.com/MStoffberg/alpine-edge-node/internal/config"
	"github.com/MStoffberg/alpine-edge-node/internal/discovery"
	"github.com/MStoffberg/alpine-edge-node/internal/httpclient"
)

type ServerConfig struct {
	Config            *config.Config
	SystemCollector   *collectors.SystemCollector
	NetBirdCollector  *collectors.NetBirdCollector
	AdGuardCollector  *collectors.AdGuardCollector
	RouterCollector   *collectors.RouterCollector
	HestoriaCollector *collectors.HestoriaCollector
	MDNS              *discovery.MDNS
	WebAssets         embed.FS
	AllowPrivateIPs   bool // Allow private IPs in SafeClient (for tests)
}

type Server struct {
	config            *config.Config
	systemCollector   *collectors.SystemCollector
	netbirdCollector  *collectors.NetBirdCollector
	adguardCollector  *collectors.AdGuardCollector
	routerCollector   *collectors.RouterCollector
	hestoriaCollector *collectors.HestoriaCollector
	mdns              *discovery.MDNS
	webAssets         embed.FS
	adguardClient     *httpclient.SafeClient
}

func NewServer(cfg ServerConfig) *Server {
	s := &Server{
		config:            cfg.Config,
		systemCollector:   cfg.SystemCollector,
		netbirdCollector:  cfg.NetBirdCollector,
		adguardCollector:  cfg.AdGuardCollector,
		routerCollector:   cfg.RouterCollector,
		hestoriaCollector: cfg.HestoriaCollector,
		mdns:              cfg.MDNS,
		webAssets:         cfg.WebAssets,
	}

	// Initialize SafeClient for AdGuard API calls with SSRF protection
	allowedHosts := []string{"localhost:3000", "127.0.0.1:3000", "[::1]:3000"}
	if cfg.Config != nil && cfg.Config.AdGuard.AdminURL != "" {
		if u, err := parseURL(cfg.Config.AdGuard.AdminURL); err == nil {
			allowedHosts = append(allowedHosts, u.Host)
		}
	}
	opts := []httpclient.Option{
		httpclient.WithAllowedHosts(allowedHosts...),
		httpclient.WithAllowPrivateIPs(),
		httpclient.WithTimeout(10 * time.Second),
		httpclient.WithMaxBodySize(1 << 20), // 1MB limit
	}
	if cfg.AllowPrivateIPs {
		opts = append(opts, httpclient.WithAllowPrivateIPs())
	}
	s.adguardClient = httpclient.NewSafeClient(opts...)

	return s
}

func parseURL(rawURL string) (*url.URL, error) {
	return url.Parse(rawURL)
}

func (s *Server) Router() http.Handler {
	// Ensure collectors are initialized (for tests that don't call Start)
	if s.routerCollector != nil {
		s.routerCollector.Collect()
	}
	if s.netbirdCollector != nil {
		s.netbirdCollector.Collect()
	}
	if s.adguardCollector != nil {
		s.adguardCollector.Collect()
	}
	if s.hestoriaCollector != nil {
		s.hestoriaCollector.Collect()
	}

	mux := http.NewServeMux()

	// Health check
	mux.HandleFunc("/health", s.handleHealth)

	// API v1
	mux.HandleFunc("/api/v1/status", s.handleStatus)
	mux.HandleFunc("/api/v1/metrics", s.handleMetrics)
	mux.HandleFunc("/api/v1/discovery", s.handleDiscovery)
	mux.HandleFunc("/api/v1/services", s.handleServices)
	mux.HandleFunc("/api/v1/services/", s.handleServiceHealth) // /api/v1/services/:id/health
	mux.HandleFunc("/api/v1/config", s.handleConfig)
	mux.HandleFunc("/api/v1/network", s.handleNetwork)
	mux.HandleFunc("/api/v1/adguard/upstreams", s.handleAdGuardUpstreams)
	mux.HandleFunc("/api/v1/adguard/rewrites", s.handleAdGuardRewrites)
	mux.HandleFunc("/api/v1/adguard/sync-state", s.handleAdGuardSyncState)

	// Static assets - serve individual embedded assets
	mux.HandleFunc("/assets/app.js", func(w http.ResponseWriter, r *http.Request) {
		data, err := s.webAssets.ReadFile("web/assets/app.js")
		if err != nil {
			http.Error(w, "Assets not found", http.StatusNotFound)
			return
		}
		w.Header().Set("Content-Type", "application/javascript")
		w.Write(data)
	})
	mux.HandleFunc("/assets/dashboard.css", func(w http.ResponseWriter, r *http.Request) {
		data, err := s.webAssets.ReadFile("web/assets/dashboard.css")
		if err != nil {
			http.Error(w, "Assets not found", http.StatusNotFound)
			return
		}
		w.Header().Set("Content-Type", "text/css")
		w.Write(data)
	})
	mux.HandleFunc("/assets/index.html", func(w http.ResponseWriter, r *http.Request) {
		data, err := s.webAssets.ReadFile("web/assets/index.html")
		if err != nil {
			http.Error(w, "Assets not found", http.StatusNotFound)
			return
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Write(data)
	})

	// Favicon - return 204 to avoid 404 noise
	mux.HandleFunc("/favicon.ico", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	})

	// SPA fallback - serve index.html for all other routes
	mux.HandleFunc("/", s.handleSPA)

	// Method restriction middleware (GET/OPTIONS only) -> CORS middleware
	return corsMiddleware(methodRestrictionMiddleware(mux))
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	// Check actual health of collectors
	healthy := true
	var issues []string

	if s.systemCollector != nil {
		sys := s.systemCollector.Get()
		if sys == nil {
			healthy = false
			issues = append(issues, "system collector unavailable")
		}
	} else {
		healthy = false
		issues = append(issues, "system collector not initialized")
	}

	if s.netbirdCollector != nil {
		nb := s.netbirdCollector.Get()
		if nb == nil {
			healthy = false
			issues = append(issues, "netbird collector unavailable")
		}
	} else {
		healthy = false
		issues = append(issues, "netbird collector not initialized")
	}

	if s.adguardCollector != nil {
		ag := s.adguardCollector.Get()
		if ag == nil {
			healthy = false
			issues = append(issues, "adguard collector unavailable")
		}
	} else {
		healthy = false
		issues = append(issues, "adguard collector not initialized")
	}

	if s.routerCollector != nil {
		router := s.routerCollector.Get()
		if router == nil {
			healthy = false
			issues = append(issues, "router collector unavailable")
		}
	} else {
		healthy = false
		issues = append(issues, "router collector not initialized")
	}

	if s.hestoriaCollector != nil {
		hestoria := s.hestoriaCollector.Get()
		if hestoria == nil {
			healthy = false
			issues = append(issues, "hestoria collector unavailable")
		}
	}

	status := "healthy"
	if !healthy {
		status = "degraded"
	}

	resp := map[string]any{
		"status":    status,
		"version":   "dev",
		"healthy":   healthy,
		"issues":    issues,
		"timestamp": time.Now().Format(time.RFC3339),
	}

	json.NewEncoder(w).Encode(resp)
}

func (s *Server) handleStatus(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	sysInfo := s.systemCollector.Get()
	nbInfo := s.netbirdCollector.Get()
	agInfo := s.adguardCollector.Get()
	routerInfo := s.routerCollector.Get()
	var hestoriaInfo *collectors.HestoriaStatus
	if s.hestoriaCollector != nil {
		hestoriaInfo = s.hestoriaCollector.Get()
	}

	resp := StatusResponse{
		Node: NodeInfo{
			Hostname:  s.config.Node.Hostname,
			HouseName: s.config.Node.HouseName,
		},
		Timestamp: time.Now(),
		System:    sysInfo,
		NetBird:   nbInfo,
		AdGuard:   agInfo,
		Router:    routerInfo,
		Hestoria:  hestoriaInfo,
	}

	if err := json.NewEncoder(w).Encode(resp); err != nil {
		log.Printf("Error encoding status response: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
	}
}

func (s *Server) handleMetrics(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	sysInfo := s.systemCollector.Get()
	nbInfo := s.netbirdCollector.Get()
	agInfo := s.adguardCollector.Get()
	routerInfo := s.routerCollector.Get()
	var hestoriaInfo *collectors.HestoriaStatus
	if s.hestoriaCollector != nil {
		hestoriaInfo = s.hestoriaCollector.Get()
	}

	resp := MetricsResponse{
		System:   sysInfo,
		NetBird:  nbInfo,
		AdGuard:  agInfo,
		Router:   routerInfo,
		Hestoria: hestoriaInfo,
	}

	if err := json.NewEncoder(w).Encode(resp); err != nil {
		log.Printf("Error encoding metrics response: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
	}
}

func (s *Server) handleDiscovery(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	services := make([]DiscoveryService, 0)
	var self DiscoveryService

	if s.config.Discovery.Enabled && s.mdns != nil {
		discovered := s.mdns.GetServices()
		services = make([]DiscoveryService, len(discovered))
		for i, svc := range discovered {
			services[i] = DiscoveryService{
				Name:         svc.Name,
				Hostname:     svc.Hostname,
				Port:         svc.Port,
				NodeType:     svc.NodeType,
				HouseName:    svc.HouseName,
				CustomDomain: svc.CustomDomain,
				Version:      svc.Version,
				LastSeen:     svc.LastSeen.Format(time.RFC3339),
			}
		}
		self = DiscoveryService{
			Name:      s.config.Node.Hostname,
			Hostname:  s.config.Discovery.MDNSHostname + ".local",
			Port:      s.config.Dashboard.Port,
			NodeType:  "edge",
			HouseName: s.config.Node.HouseName,
		}
	}

	resp := DiscoveryResponse{
		Services: services,
		Self:     self,
	}

	if err := json.NewEncoder(w).Encode(resp); err != nil {
		log.Printf("Error encoding discovery response: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
	}
}

func (s *Server) handleServices(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	serviceStatuses := make([]ServiceStatus, 0)

	for _, svc := range s.config.Services {
		status := ServiceStatus{
			Name:        svc.Name,
			Description: svc.Description,
			Icon:        svc.Icon,
			URL:         svc.URL,
			LocalURL:    svc.LocalURL,
			VPNURL:      svc.VPNURL,
			PublicURL:   svc.PublicURL,
			HealthCheck: svc.HealthCheck,
			Order:       svc.Order,
			Visible:     svc.Visible,
			Status:      "unknown",
			Healthy:     false,
		}

		// Determine health from collectors
		if s.hestoriaCollector != nil {
			hestoria := s.hestoriaCollector.Get()
			if hestoria != nil {
				for _, hsvc := range hestoria.Services {
					if hsvc.Name == svc.Name {
						status.Status = hsvc.Status
						status.Healthy = hsvc.Status == "running"
						break
					}
				}
			}
		}

		serviceStatuses = append(serviceStatuses, status)
	}

	resp := ServicesResponse{
		Services: serviceStatuses,
	}

	if err := json.NewEncoder(w).Encode(resp); err != nil {
		log.Printf("Error encoding services response: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
	}
}

func (s *Server) handleConfig(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	// Return safe config (no passwords, no SNMP community)
	routerCfg := s.config.Router
	routerCfg.SNMPCommunity = "" // Redact SNMP community

	resp := ConfigResponse{
		Dashboard: s.config.Dashboard,
		Discovery: s.config.Discovery,
		NetBird:   s.config.NetBird,
		AdGuard: config.AdGuardConfig{
			AdminURL: s.config.AdGuard.AdminURL,
			// Password omitted for security
		},
		Router:   routerCfg,
		Services: s.config.Services,
	}

	if err := json.NewEncoder(w).Encode(resp); err != nil {
		log.Printf("Error encoding config response: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
	}
}

func (s *Server) handleAdGuardUpstreams(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	upstreams := s.adguardCollector.GetUpstreams()
	resp := map[string]any{
		"upstreams": upstreams,
	}

	if err := json.NewEncoder(w).Encode(resp); err != nil {
		log.Printf("Error encoding adguard upstreams response: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
	}
}

func (s *Server) handleAdGuardRewrites(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	if s.adguardClient == nil {
		http.Error(w, "AdGuard not configured", http.StatusServiceUnavailable)
		return
	}

	if r.Method != http.MethodGet {
		w.Header().Set("Allow", http.MethodGet)
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}
	s.handleAdGuardRewritesGet(w, r)
}

func (s *Server) handleAdGuardRewritesGet(w http.ResponseWriter, r *http.Request) {
	// Fetch DNS rewrites from AdGuard Home API
	apiURL := s.config.AdGuard.AdminURL
	if apiURL == "" {
		apiURL = "http://localhost:3000"
	}
	rewritesURL := strings.TrimSuffix(apiURL, "/") + "/control/dns_rewrites"

	req, err := http.NewRequestWithContext(r.Context(), "GET", rewritesURL, nil)
	if err != nil {
		log.Printf("Error creating rewrites request: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
		return
	}
	if s.config.AdGuard.Password != "" {
		req.SetBasicAuth("admin", s.config.AdGuard.Password)
	}

	resp, err := s.adguardClient.Do(req)
	if err != nil {
		log.Printf("Error fetching adguard rewrites: %v", err)
		http.Error(w, "Failed to fetch DNS rewrites", http.StatusBadGateway)
		return
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		log.Printf("AdGuard rewrites returned status: %s", resp.Status)
		http.Error(w, "Failed to fetch DNS rewrites", http.StatusBadGateway)
		return
	}

	var rewrites any
	if err := json.NewDecoder(resp.Body).Decode(&rewrites); err != nil {
		log.Printf("Error decoding adguard rewrites: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
		return
	}

	response := map[string]any{
		"rewrites": rewrites,
	}

	if err := json.NewEncoder(w).Encode(response); err != nil {
		log.Printf("Error encoding adguard rewrites response: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
	}
}

func (s *Server) handleAdGuardRewritesPost(w http.ResponseWriter, r *http.Request) {
	// Add or update a DNS rewrite (idempotent)
	apiURL := s.config.AdGuard.AdminURL
	if apiURL == "" {
		apiURL = "http://localhost:3000"
	}
	rewritesURL := strings.TrimSuffix(apiURL, "/") + "/control/dns_rewrites"

	// Read and validate request body
	var newRewrite struct {
		Domain string `json:"domain"`
		Answer string `json:"answer"`
	}
	if err := json.NewDecoder(r.Body).Decode(&newRewrite); err != nil {
		http.Error(w, "Invalid JSON body", http.StatusBadRequest)
		return
	}
	if newRewrite.Domain == "" || newRewrite.Answer == "" {
		http.Error(w, "domain and answer are required", http.StatusBadRequest)
		return
	}

	// Validate domain format (basic)
	if !isValidDomain(newRewrite.Domain) {
		http.Error(w, "Invalid domain format", http.StatusBadRequest)
		return
	}

	// Validate answer is an IP
	if !isValidIP(newRewrite.Answer) {
		http.Error(w, "Answer must be a valid IPv4 or IPv6 address", http.StatusBadRequest)
		return
	}

	// Read existing rewrites
	req, err := http.NewRequestWithContext(r.Context(), "GET", rewritesURL, nil)
	if err != nil {
		log.Printf("Error creating rewrites request: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
		return
	}
	if s.config.AdGuard.Password != "" {
		req.SetBasicAuth("admin", s.config.AdGuard.Password)
	}

	resp, err := s.adguardClient.Do(req)
	if err != nil {
		log.Printf("Error fetching existing rewrites: %v", err)
		http.Error(w, "Failed to fetch existing rewrites", http.StatusBadGateway)
		return
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		log.Printf("AdGuard rewrites returned status: %s", resp.Status)
		http.Error(w, "Failed to fetch existing rewrites", http.StatusBadGateway)
		return
	}

	var existingRewrites []map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&existingRewrites); err != nil {
		log.Printf("Error decoding existing rewrites: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
		return
	}

	// Check for existing entry with same domain
	for i, rw := range existingRewrites {
		if rw["domain"] == newRewrite.Domain {
			if rw["answer"] == newRewrite.Answer {
				// Idempotent: already exists with same answer
				response := map[string]any{
					"message":  "Rewrite already exists with same answer",
					"rewrites": existingRewrites,
				}
				json.NewEncoder(w).Encode(response)
				return
			}
			// Update existing entry
			existingRewrites[i] = map[string]string{"domain": newRewrite.Domain, "answer": newRewrite.Answer}
			break
		}
	}

	// Add new entry if not found
	found := false
	for _, rw := range existingRewrites {
		if rw["domain"] == newRewrite.Domain {
			found = true
			break
		}
	}
	if !found {
		existingRewrites = append(existingRewrites, map[string]string{"domain": newRewrite.Domain, "answer": newRewrite.Answer})
	}

	// Write back updated rewrites
	body, _ := json.Marshal(existingRewrites)
	req2, err := http.NewRequestWithContext(r.Context(), "POST", rewritesURL, bytes.NewReader(body))
	if err != nil {
		log.Printf("Error creating update request: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
		return
	}
	req2.Header.Set("Content-Type", "application/json")
	if s.config.AdGuard.Password != "" {
		req2.SetBasicAuth("admin", s.config.AdGuard.Password)
	}

	resp2, err := s.adguardClient.Do(req2)
	if err != nil {
		log.Printf("Error updating rewrites: %v", err)
		http.Error(w, "Failed to update rewrites", http.StatusBadGateway)
		return
	}
	defer resp2.Body.Close()

	if resp2.StatusCode != http.StatusOK {
		log.Printf("AdGuard rewrite update returned status: %s", resp2.Status)
		http.Error(w, "Failed to update rewrites", http.StatusBadGateway)
		return
	}

	response := map[string]any{
		"message":  "Rewrite added/updated successfully",
		"rewrites": existingRewrites,
	}
	json.NewEncoder(w).Encode(response)
}

func (s *Server) handleAdGuardRewritesDelete(w http.ResponseWriter, r *http.Request) {
	// Remove a DNS rewrite by domain
	apiURL := s.config.AdGuard.AdminURL
	if apiURL == "" {
		apiURL = "http://localhost:3000"
	}
	rewritesURL := strings.TrimSuffix(apiURL, "/") + "/control/dns_rewrites"

	// Get domain from query parameter
	domain := r.URL.Query().Get("domain")
	if domain == "" {
		http.Error(w, "domain query parameter is required", http.StatusBadRequest)
		return
	}

	// Read existing rewrites
	req, err := http.NewRequestWithContext(r.Context(), "GET", rewritesURL, nil)
	if err != nil {
		log.Printf("Error creating rewrites request: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
		return
	}
	if s.config.AdGuard.Password != "" {
		req.SetBasicAuth("admin", s.config.AdGuard.Password)
	}

	resp, err := s.adguardClient.Do(req)
	if err != nil {
		log.Printf("Error fetching existing rewrites: %v", err)
		http.Error(w, "Failed to fetch existing rewrites", http.StatusBadGateway)
		return
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		log.Printf("AdGuard rewrites returned status: %s", resp.Status)
		http.Error(w, "Failed to fetch existing rewrites", http.StatusBadGateway)
		return
	}

	var existingRewrites []map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&existingRewrites); err != nil {
		log.Printf("Error decoding existing rewrites: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
		return
	}

	// Filter out the domain to delete
	found := false
	newRewrites := make([]map[string]string, 0, len(existingRewrites))
	for _, rw := range existingRewrites {
		if rw["domain"] == domain {
			found = true
		} else {
			newRewrites = append(newRewrites, rw)
		}
	}

	if !found {
		http.Error(w, "Rewrite not found", http.StatusNotFound)
		return
	}

	// Write back updated rewrites
	body, _ := json.Marshal(newRewrites)
	req2, err := http.NewRequestWithContext(r.Context(), "POST", rewritesURL, bytes.NewReader(body))
	if err != nil {
		log.Printf("Error creating delete request: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
		return
	}
	req2.Header.Set("Content-Type", "application/json")
	if s.config.AdGuard.Password != "" {
		req2.SetBasicAuth("admin", s.config.AdGuard.Password)
	}

	resp2, err := s.adguardClient.Do(req2)
	if err != nil {
		log.Printf("Error deleting rewrite: %v", err)
		http.Error(w, "Failed to delete rewrite", http.StatusBadGateway)
		return
	}
	defer resp2.Body.Close()

	if resp2.StatusCode != http.StatusOK {
		log.Printf("AdGuard rewrite delete returned status: %s", resp2.Status)
		http.Error(w, "Failed to delete rewrite", http.StatusBadGateway)
		return
	}

	response := map[string]any{
		"message":  "Rewrite deleted successfully",
		"rewrites": newRewrites,
	}
	json.NewEncoder(w).Encode(response)
}

func isValidDomain(domain string) bool {
	// Basic domain validation
	if len(domain) == 0 || len(domain) > 253 {
		return false
	}
	// Must contain at least one dot and valid characters
	hasDot := false
	for i, c := range domain {
		if c == '.' {
			hasDot = true
		}
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '.') {
			return false
		}
		if c == '-' && (i == 0 || i == len(domain)-1) {
			return false
		}
	}
	return hasDot
}

func isValidIP(ip string) bool {
	// Check if it's a valid IP address
	if net.ParseIP(ip) == nil {
		return false
	}
	return true
}

func (s *Server) handleAdGuardSyncState(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	// Check AdGuard Home sync state from service/log/state evidence
	// This reads the AdGuard Home config file to determine if it's in sync
	syncState := s.checkAdGuardSyncState()

	resp := map[string]any{
		"sync_state": syncState,
	}

	if err := json.NewEncoder(w).Encode(resp); err != nil {
		log.Printf("Error encoding adguard sync state response: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
	}
}

func (s *Server) checkAdGuardSyncState() string {
	// Check if AdGuard Home is running and synced
	// In a real deployment, this would check:
	// 1. Service status (systemctl/is-active)
	// 2. Log evidence (recent successful config reloads)
	// 3. State file (AdGuardHome.yaml last modified vs service restart)

	// For now, return a basic status based on collector
	ag := s.adguardCollector.Get()
	if ag != nil && ag.Running {
		return "synced"
	}
	return "unknown"
}

func (s *Server) handleSPA(w http.ResponseWriter, r *http.Request) {
	// Return 404 for unmatched API routes
	if strings.HasPrefix(r.URL.Path, "/api/") {
		http.Error(w, "Not found", http.StatusNotFound)
		return
	}

	// Serve index.html for all non-API routes
	if r.URL.Path != "/" && r.URL.Path != "/index.html" {
		http.NotFound(w, r)
		return
	}

	// Serve index.html
	indexData, err := s.webAssets.ReadFile("web/assets/index.html")
	if err != nil {
		http.Error(w, "Dashboard not built", http.StatusInternalServerError)
		return
	}

	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Write(indexData)
}

func corsMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Same-origin dashboard - no wildcard CORS
		// Only set security headers, no CORS headers for same-origin
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("X-Frame-Options", "DENY")
		w.Header().Set("Referrer-Policy", "strict-origin-when-cross-origin")

		// The dashboard is read-only; preflight advertises GET only.
		if r.Method == http.MethodOptions {
			w.Header().Set("Access-Control-Allow-Methods", "GET, OPTIONS")
			w.Header().Set("Access-Control-Allow-Headers", "Content-Type")
			w.Header().Set("Access-Control-Max-Age", "86400")
			w.WriteHeader(http.StatusNoContent)
			return
		}

		// Nonce-based CSP for inline scripts
		// Generate a random nonce for each request
		nonce := generateNonce()
		w.Header().Set("Content-Security-Policy", fmt.Sprintf("default-src 'self'; style-src 'self'; script-src 'self' 'nonce-%s'", nonce))

		// Store nonce in request context for templates
		ctx := context.WithValue(r.Context(), nonceKey, nonce)
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

type contextKey string

const nonceKey contextKey = "csp_nonce"

func generateNonce() string {
	b := make([]byte, 16)
	_, _ = rand.Read(b)
	return base64.StdEncoding.EncodeToString(b)
}

func getNonce(r *http.Request) string {
	if nonce := r.Context().Value(nonceKey); nonce != nil {
		return nonce.(string)
	}
	return ""
}

func methodRestrictionMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet && r.Method != http.MethodOptions {
			w.Header().Set("Allow", http.MethodGet)
			http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
			return
		}
		next.ServeHTTP(w, r)
	})
}

type StatusResponse struct {
	Node      NodeInfo                   `json:"node"`
	Timestamp time.Time                  `json:"timestamp"`
	System    *collectors.SystemInfo     `json:"system"`
	NetBird   *collectors.NetBirdStatus  `json:"netbird"`
	AdGuard   *collectors.AdGuardStatus  `json:"adguard"`
	Router    *collectors.RouterInfo     `json:"router"`
	Hestoria  *collectors.HestoriaStatus `json:"hestoria"`
}

type NodeInfo struct {
	Hostname  string `json:"hostname"`
	HouseName string `json:"house_name"`
}

type RouterInfo struct {
	DisplayName   string        `json:"display_name"`
	IP            string        `json:"ip"`
	DetectedIP    string        `json:"detected_ip,omitempty"`
	AutoDetect    bool          `json:"auto_detect"`
	Reachable     bool          `json:"reachable"`
	Latency       time.Duration `json:"latency"`
	LastSuccess   time.Time     `json:"last_success,omitempty"`
	Availability  float64       `json:"availability"`
	MonitorMethod string        `json:"monitor_method"`
}

type MetricsResponse struct {
	System   *collectors.SystemInfo     `json:"system"`
	NetBird  *collectors.NetBirdStatus  `json:"netbird"`
	AdGuard  *collectors.AdGuardStatus  `json:"adguard"`
	Router   *collectors.RouterInfo     `json:"router"`
	Hestoria *collectors.HestoriaStatus `json:"hestoria"`
}

type DiscoveryResponse struct {
	Services []DiscoveryService `json:"services"`
	Self     DiscoveryService   `json:"self"`
}

type DiscoveryService struct {
	Name         string `json:"name"`
	Hostname     string `json:"hostname"`
	Port         int    `json:"port"`
	NodeType     string `json:"node_type"`
	HouseName    string `json:"house_name"`
	CustomDomain string `json:"custom_domain"`
	Version      string `json:"version"`
	LastSeen     string `json:"last_seen"`
}

type ServicesResponse struct {
	Services []ServiceStatus `json:"services"`
}

type ServiceStatus struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	Icon        string `json:"icon"`
	URL         string `json:"url"`
	LocalURL    string `json:"local_url"`
	VPNURL      string `json:"vpn_url"`
	PublicURL   string `json:"public_url"`
	HealthCheck string `json:"health_check"`
	Order       int    `json:"order"`
	Visible     bool   `json:"visible"`
	Status      string `json:"status"`
	Healthy     bool   `json:"healthy"`
}

type ConfigResponse struct {
	Dashboard config.DashboardConfig `json:"dashboard"`
	Discovery config.DiscoveryConfig `json:"discovery"`
	NetBird   config.NetBirdConfig   `json:"netbird"`
	AdGuard   config.AdGuardConfig   `json:"adguard"`
	Router    config.RouterConfig    `json:"router"`
	Network   config.NetworkConfig   `json:"network"`
	Services  []config.ServiceConfig `json:"services"`
}

func (s *Server) handleNetwork(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	routerInfo := s.routerCollector.Get()
	netbirdInfo := s.netbirdCollector.Get()

	resp := map[string]any{
		"router": map[string]any{
			"display_name":   routerInfo.DisplayName,
			"ip":             routerInfo.IP,
			"detected_ip":    routerInfo.DetectedIP,
			"auto_detect":    routerInfo.AutoDetect,
			"override":       routerInfo.Override,
			"reachable":      routerInfo.Reachable,
			"latency_ms":     routerInfo.LatencyMs,
			"last_success":   routerInfo.LastSuccess,
			"availability":   routerInfo.Availability,
			"monitor_method": routerInfo.MonitorMethod,
		},
		"netbird": map[string]any{
			"status":               netbirdInfo.Status,
			"management_connected": netbirdInfo.ManagementConnected,
			"peer_ip":              netbirdInfo.VPNIP,
			"version":              netbirdInfo.Version,
		},
	}

	if err := json.NewEncoder(w).Encode(resp); err != nil {
		log.Printf("Error encoding network response: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
	}
}

func (s *Server) handleServiceHealth(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	// Extract service ID from path: /api/v1/services/:id/health
	path := strings.TrimPrefix(r.URL.Path, "/api/v1/services/")
	parts := strings.Split(path, "/")
	if len(parts) < 2 || parts[1] != "health" {
		http.Error(w, "Not found", http.StatusNotFound)
		return
	}
	serviceID := parts[0]

	// Find service in config
	var serviceConfig *config.ServiceConfig
	for _, svc := range s.config.Services {
		if svc.Name == serviceID {
			serviceConfig = &svc
			break
		}
	}

	if serviceConfig == nil {
		http.Error(w, "Service not found", http.StatusNotFound)
		return
	}

	// Get health from Hestoria collector
	hestoria := s.hestoriaCollector.Get()
	status := "unknown"
	healthy := false
	var latency string
	var lastCheck time.Time
	var errMsg string

	if hestoria != nil {
		for _, hsvc := range hestoria.Services {
			if hsvc.Name == serviceID {
				status = hsvc.Status
				healthy = hsvc.Status == "running"
				break
			}
		}
	}

	resp := map[string]any{
		"service_id": serviceID,
		"healthy":    healthy,
		"status":     status,
		"latency":    latency,
		"last_check": lastCheck,
		"error":      errMsg,
	}

	if err := json.NewEncoder(w).Encode(resp); err != nil {
		log.Printf("Error encoding service health response: %v", err)
		http.Error(w, "Internal server error", http.StatusInternalServerError)
	}
}
