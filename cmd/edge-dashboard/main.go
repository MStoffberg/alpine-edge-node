package main

import (
	"context"
	"embed"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/MStoffberg/alpine-edge-node/internal/api"
	"github.com/MStoffberg/alpine-edge-node/internal/collectors"
	"github.com/MStoffberg/alpine-edge-node/internal/config"
	"github.com/MStoffberg/alpine-edge-node/internal/discovery"
)

//go:embed web/assets/index.html web/assets/app.js web/assets/dashboard.css
var webAssets embed.FS

var (
	version = "dev"
	commit  = "none"
	date    = "unknown"
)

func main() {
	var (
		configPath  string
		secretsPath string
		showVer     bool
	)

	flag.StringVar(&configPath, "config", "/etc/edge-dashboard/config.yaml", "Path to configuration file")
	flag.StringVar(&secretsPath, "secrets", "/etc/edge-dashboard/secrets.yaml", "Path to optional secrets file")
	flag.BoolVar(&showVer, "version", false, "Show version and exit")
	flag.Parse()

	if showVer {
		fmt.Printf("edge-dashboard %s (commit: %s, built: %s)\n", version, commit, date)
		os.Exit(0)
	}

	// Load configuration
	cfg, err := config.LoadWithSecrets(configPath, secretsPath)
	if err != nil {
		log.Fatalf("Failed to load config: %v", err)
	}

	if err := cfg.Validate(); err != nil {
		log.Fatalf("Invalid configuration: %v", err)
	}

	// Initialize collectors
	sysCollector := collectors.NewSystemCollector()
	netbirdCollector := collectors.NewNetBirdCollector(cfg.NetBird.UseCLI)
	adguardCollector := collectors.NewAdGuardCollector(cfg.AdGuard.AdminURL, cfg.AdGuard.Password)
	routerCollector := collectors.NewRouterCollector(collectors.RouterConfig{
		IP:                 cfg.Router.IP,
		AutoDetect:         cfg.Router.AutoDetect,
		Override:           cfg.Router.Override,
		MonitorMethod:      cfg.Router.MonitorMethod,
		DetectionInterval:  time.Duration(cfg.Router.DetectionInterval) * time.Second,
		PingInterval:       10,
		AvailabilityWindow: 24 * time.Hour,
	})
	var hestoriaCollector *collectors.HestoriaCollector
	if cfg.Hestoria.APIURL != "" {
		hestoriaCollector = collectors.NewHestoriaCollector(cfg.Hestoria.APIURL)
	}

	// Initialize mDNS discovery
	var mdns *discovery.MDNS
	if cfg.Discovery.Enabled {
		mdnsConfig := discovery.MDNSConfig{
			Hostname:    cfg.Discovery.MDNSHostname,
			Port:        cfg.Dashboard.Port,
			ServiceType: "_edge-node._tcp.local",
			Interface:   cfg.Discovery.LANInterface,
		}
		mdns = discovery.NewMDNS(mdnsConfig)
	}

	// Create API server
	server := api.NewServer(api.ServerConfig{
		Config:            cfg,
		SystemCollector:   sysCollector,
		NetBirdCollector:  netbirdCollector,
		AdGuardCollector:  adguardCollector,
		RouterCollector:   routerCollector,
		HestoriaCollector: hestoriaCollector,
		MDNS:              mdns,
		WebAssets:         webAssets,
	})

	// Start background collectors
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	go sysCollector.Start(ctx, cfg.CollectorIntervals.System)
	go netbirdCollector.Start(ctx, cfg.CollectorIntervals.RemoteServices)
	go adguardCollector.Start(ctx, cfg.CollectorIntervals.LocalServices)
	go routerCollector.Start(ctx, cfg.CollectorIntervals.Router)
	if hestoriaCollector != nil {
		go hestoriaCollector.Start(ctx, cfg.CollectorIntervals.RemoteServices)
	}

	if mdns != nil {
		go func() {
			if err := mdns.Start(); err != nil {
				log.Printf("mDNS error: %v", err)
			}
		}()
		defer mdns.Stop()
	}

	// HTTP server
	addr := fmt.Sprintf("%s:%d", cfg.Dashboard.Bind, cfg.Dashboard.Port)
	httpServer := &http.Server{
		Addr:              addr,
		Handler:           server.Router(),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      10 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	// Start server
	go func() {
		log.Printf("Starting edge-dashboard on %s", addr)
		if err := httpServer.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatalf("Server failed: %v", err)
		}
	}()

	// Wait for shutdown signal
	sigChan := make(chan os.Signal, 1)
	signal.Notify(sigChan, syscall.SIGINT, syscall.SIGTERM)
	<-sigChan

	log.Println("Shutting down...")
	cancel()

	shutdownCtx, shutdownCancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer shutdownCancel()

	if err := httpServer.Shutdown(shutdownCtx); err != nil {
		log.Printf("Server shutdown error: %v", err)
	}

	log.Println("Stopped")
}
