package main

import (
	"context"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/reflect-p2p/reflect/server/internal/config"
	"github.com/reflect-p2p/reflect/server/internal/ratelimit"
	"github.com/reflect-p2p/reflect/server/internal/session"
	"github.com/reflect-p2p/reflect/server/internal/ws"
)

func main() {
	cfg, err := config.Load()
	if err != nil {
		log.Fatalf("configuration error: %v", err)
	}

	mgr := session.NewManager(cfg)
	limiter := ratelimit.New(cfg.MaxJoinPerMinPerIP, cfg.MaxFailedAttempts)
	srv := ws.NewServer(cfg, mgr, limiter)

	httpServer := &http.Server{
		Addr:              cfg.ListenAddr,
		Handler:           srv.Routes(),
		ReadHeaderTimeout: 10 * time.Second,
	}

	stopSweep := make(chan struct{})
	go func() {
		ticker := time.NewTicker(30 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ticker.C:
				mgr.SweepExpired()
			case <-stopSweep:
				return
			}
		}
	}()

	go func() {
		log.Printf("reflect signaling server listening on %s (STUN-only)", cfg.ListenAddr)
		if err := httpServer.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatalf("server failed: %v", err)
		}
	}()

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	<-sigCh

	close(stopSweep)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = httpServer.Shutdown(ctx)
}
