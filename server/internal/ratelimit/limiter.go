package ratelimit

import (
	"sync"
	"time"
)

// Limiter tracks per-IP sliding window counts and failed code attempts.
type Limiter struct {
	mu             sync.Mutex
	maxPerMin      int
	maxFailedTries int
	requests       map[string][]time.Time
	failedAttempts map[string]int
}

func New(maxPerMin, maxFailedTries int) *Limiter {
	return &Limiter{
		maxPerMin:      maxPerMin,
		maxFailedTries: maxFailedTries,
		requests:       make(map[string][]time.Time),
		failedAttempts: make(map[string]int),
	}
}

func (l *Limiter) AllowJoin(ip string, now time.Time) bool {
	l.mu.Lock()
	defer l.mu.Unlock()

	cutoff := now.Add(-time.Minute)
	history := l.requests[ip]
	kept := history[:0]
	for _, ts := range history {
		if ts.After(cutoff) {
			kept = append(kept, ts)
		}
	}
	if len(kept) >= l.maxPerMin {
		l.requests[ip] = kept
		return false
	}
	kept = append(kept, now)
	l.requests[ip] = kept
	return true
}

func (l *Limiter) IsBlocked(ip string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.failedAttempts[ip] >= l.maxFailedTries
}

func (l *Limiter) RecordFailure(ip string) int {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.failedAttempts[ip]++
	return l.failedAttempts[ip]
}

func (l *Limiter) ResetFailure(ip string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	delete(l.failedAttempts, ip)
}
