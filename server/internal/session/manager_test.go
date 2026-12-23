package session

import (
	"encoding/json"
	"sync"
	"testing"
	"time"

	"github.com/reflect-p2p/reflect/server/internal/config"
	"github.com/reflect-p2p/reflect/server/internal/protocol"
)

type mockPeer struct {
	id   string
	ip   string
	mu   sync.Mutex
	msgs []protocol.Envelope
}

func (m *mockPeer) ID() string       { return m.id }
func (m *mockPeer) RemoteIP() string { return m.ip }
func (m *mockPeer) Close() error     { return nil }
func (m *mockPeer) Send(env protocol.Envelope) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.msgs = append(m.msgs, env)
	return nil
}
func (m *mockPeer) Messages() []protocol.Envelope {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]protocol.Envelope, len(m.msgs))
	copy(out, m.msgs)
	return out
}

func testConfig() config.Config {
	return config.Config{
		STUNUrls:           []string{"stun:stun.l.google.com:19302"},
		SessionTTL:         5 * time.Minute,
		ConfirmTimeout:     60 * time.Second,
		ReconnectGrace:     15 * time.Second,
		MaxJoinPerMinPerIP: 10,
		MaxFailedAttempts:  5,
	}
}

func TestSessionLifecycleAndRelayRejection(t *testing.T) {
	mgr := NewManager(testConfig())
	host := &mockPeer{id: "host-1", ip: "10.0.0.1"}
	viewer := &mockPeer{id: "viewer-1", ip: "10.0.0.2"}
	intruder := &mockPeer{id: "viewer-2", ip: "10.0.0.3"}

	sess, err := mgr.CreateSession(host, "iPhone 15")
	if err != nil {
		t.Fatalf("CreateSession failed: %v", err)
	}
	if len(sess.Code) != 6 {
		t.Fatalf("expected 6-digit code, got %q", sess.Code)
	}
	if len(sess.Token) < 24 {
		t.Fatalf("expected high-entropy token, got len=%d", len(sess.Token))
	}

	// Viewer joins by code
	if _, _, err := mgr.JoinSession(viewer, sess.Code, "", "Chrome"); err != nil {
		t.Fatalf("JoinSession failed: %v", err)
	}

	// Second viewer rejected while confirming
	if _, _, err := mgr.JoinSession(intruder, sess.Code, "", "Safari"); err == nil || err.Error() != protocol.ErrSessionFull {
		t.Fatalf("expected SESSION_FULL, got %v", err)
	}

	// Host cannot relay signals before confirming viewer
	if err := mgr.RelaySignal(host, protocol.Envelope{Type: protocol.TypeSignalOffer, Payload: json.RawMessage(`{"sdp":"v=0"}`)}); err == nil {
		t.Fatal("expected signal relay before confirmation to fail")
	}

	// Host accepts viewer
	if err := mgr.ConfirmViewer(host, sess.ID, viewer.ID(), true); err != nil {
		t.Fatalf("ConfirmViewer failed: %v", err)
	}

	// Non-relay ICE candidate succeeds
	nonRelay, _ := json.Marshal(protocol.ICEPayload{Candidate: "candidate:1 1 UDP 2122252543 192.168.1.5 54321 typ host"})
	if err := mgr.RelaySignal(host, protocol.Envelope{Type: protocol.TypeSignalICE, Payload: nonRelay}); err != nil {
		t.Fatalf("expected host ICE candidate to succeed, got %v", err)
	}

	// Relay ICE candidate must be rejected
	relayCand, _ := json.Marshal(protocol.ICEPayload{Candidate: "candidate:2 1 UDP 16777215 1.2.3.4 3478 typ relay raddr 192.168.1.5 rport 54321"})
	if err := mgr.RelaySignal(host, protocol.Envelope{Type: protocol.TypeSignalICE, Payload: relayCand}); err == nil || err.Error() != protocol.ErrRelayCandidateForbidden {
		t.Fatalf("expected RELAY_CANDIDATE_FORBIDDEN, got %v", err)
	}

	// End session cleans up
	mgr.EndSession(host, "user_ended")
	if mgr.ActiveCount() != 0 {
		t.Fatalf("expected 0 active sessions, got %d", mgr.ActiveCount())
	}
}

func TestSessionExpirationAndRejection(t *testing.T) {
	cfg := testConfig()
	mgr := NewManager(cfg)
	now := time.Now()
	mgr.nowFn = func() time.Time { return now }

	host := &mockPeer{id: "host-1", ip: "10.0.0.1"}
	viewer := &mockPeer{id: "viewer-1", ip: "10.0.0.2"}

	sess, err := mgr.CreateSession(host, "Pixel")
	if err != nil {
		t.Fatalf("CreateSession failed: %v", err)
	}

	// Reject viewer returns session to waiting
	if _, _, err := mgr.JoinSession(viewer, sess.Code, "", "Web"); err != nil {
		t.Fatalf("JoinSession failed: %v", err)
	}
	if err := mgr.ConfirmViewer(host, sess.ID, viewer.ID(), false); err != nil {
		t.Fatalf("ConfirmViewer(false) failed: %v", err)
	}

	// Advance clock past TTL
	now = now.Add(6 * time.Minute)
	if swept := mgr.SweepExpired(); swept != 1 {
		t.Fatalf("expected 1 swept session, got %d", swept)
	}
	if mgr.ActiveCount() != 0 {
		t.Fatalf("expected 0 active sessions after expiry, got %d", mgr.ActiveCount())
	}
}

func TestReconnectGraceWindow(t *testing.T) {
	mgr := NewManager(testConfig())
	host := &mockPeer{id: "host-1", ip: "10.0.0.1"}
	viewer := &mockPeer{id: "viewer-1", ip: "10.0.0.2"}

	sess, err := mgr.CreateSession(host, "iPad")
	if err != nil {
		t.Fatalf("CreateSession failed: %v", err)
	}
	_, viewerSecret, err := mgr.JoinSession(viewer, "", sess.Token, "Web")
	if err != nil {
		t.Fatalf("JoinSession failed: %v", err)
	}
	if err := mgr.ConfirmViewer(host, sess.ID, viewer.ID(), true); err != nil {
		t.Fatalf("ConfirmViewer failed: %v", err)
	}

	// Simulate viewer disconnect
	mgr.HandleDisconnect(viewer)
	if mgr.ActiveCount() != 1 {
		t.Fatalf("expected session to remain active during grace window")
	}

	viewer2 := &mockPeer{id: "viewer-2", ip: "10.0.0.2"}
	if err := mgr.RejoinSession(viewer2, sess.ID, "viewer", viewerSecret); err != nil {
		t.Fatalf("RejoinSession failed: %v", err)
	}
}

func TestWaitingHostBackgroundReconnect(t *testing.T) {
	mgr := NewManager(testConfig())
	host := &mockPeer{id: "host-1", ip: "10.0.0.1"}

	sess, err := mgr.CreateSession(host, "iPhone")
	if err != nil {
		t.Fatalf("CreateSession failed: %v", err)
	}

	// Host switches to another app while waiting for viewer
	mgr.HandleDisconnect(host)
	if mgr.ActiveCount() != 1 {
		t.Fatalf("expected waiting session to survive brief host disconnect")
	}

	host2 := &mockPeer{id: "host-2", ip: "10.0.0.1"}
	if err := mgr.RejoinSession(host2, sess.ID, "host", sess.HostSecret); err != nil {
		t.Fatalf("RejoinSession in waiting state failed: %v", err)
	}
}
