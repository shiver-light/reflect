package config

import (
	"errors"
	"os"
	"strconv"
	"strings"
	"time"
)

type Config struct {
	ListenAddr         string
	STUNUrls           []string
	SessionTTL         time.Duration
	ConfirmTimeout     time.Duration
	ReconnectGrace     time.Duration
	MaxJoinPerMinPerIP int
	MaxFailedAttempts  int
	AllowedOrigins     []string
}

func Load() (Config, error) {
	cfg := Config{
		ListenAddr:         getEnv("REFLECT_LISTEN_ADDR", ":8080"),
		STUNUrls:           splitCSV(getEnv("REFLECT_STUN_URLS", "stun:stun.l.google.com:19302")),
		SessionTTL:         time.Duration(getEnvInt("REFLECT_SESSION_TTL_SEC", 300)) * time.Second,
		ConfirmTimeout:     time.Duration(getEnvInt("REFLECT_CONFIRM_TIMEOUT_SEC", 60)) * time.Second,
		ReconnectGrace:     time.Duration(getEnvInt("REFLECT_RECONNECT_GRACE_SEC", 15)) * time.Second,
		MaxJoinPerMinPerIP: getEnvInt("REFLECT_MAX_JOIN_PER_MIN", 10),
		MaxFailedAttempts:  getEnvInt("REFLECT_MAX_FAILED_ATTEMPTS", 5),
		AllowedOrigins:     splitCSV(getEnv("REFLECT_ALLOWED_ORIGINS", "*")),
	}

	if len(cfg.STUNUrls) == 0 {
		return cfg, errors.New("at least one STUN URL must be configured")
	}
	for _, u := range cfg.STUNUrls {
		lower := strings.ToLower(strings.TrimSpace(u))
		if !strings.HasPrefix(lower, "stun:") {
			return cfg, errors.New("only stun: ICE URLs are permitted; TURN/relay is forbidden: " + u)
		}
	}
	return cfg, nil
}

func getEnv(key, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return fallback
}

func getEnvInt(key string, fallback int) int {
	v := strings.TrimSpace(os.Getenv(key))
	if v == "" {
		return fallback
	}
	n, err := strconv.Atoi(v)
	if err != nil || n <= 0 {
		return fallback
	}
	return n
}

func splitCSV(s string) []string {
	parts := strings.Split(s, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		trimmed := strings.TrimSpace(p)
		if trimmed != "" {
			out = append(out, trimmed)
		}
	}
	return out
}
