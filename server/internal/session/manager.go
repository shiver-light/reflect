package session

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math/big"
	"strings"
	"sync"
	"time"

	"github.com/reflect-p2p/reflect/server/internal/config"
	"github.com/reflect-p2p/reflect/server/internal/protocol"
)

type State string

const (
	StateWaiting    State = "WAITING_FOR_VIEWER"
	StateConfirming State = "CONFIRMING_VIEWER"
	StateReady      State = "SESSION_READY"
)

type Peer interface {
	ID() string
	RemoteIP() string
	Send(env protocol.Envelope) error
	Close() error
}

type Session struct {
	ID             string
	Code           string
	Token          string
	HostLabel      string
	Host           Peer
	HostSecret     string
	Viewer         Peer
	ViewerSecret   string
	PendingViewer  Peer
	PendingLabel   string
	State          State
	ExpiresAt      time.Time
	ConfirmTimer   *time.Timer
	HostGraceTimer *time.Timer
	ViewGraceTimer *time.Timer
}

type Manager struct {
	mu          sync.Mutex
	cfg         config.Config
	sessions    map[string]*Session
	byCode      map[string]*Session
	byToken     map[string]*Session
	peerSession map[string]string
	nowFn       func() time.Time
}

func NewManager(cfg config.Config) *Manager {
	return &Manager{
		cfg:         cfg,
		sessions:    make(map[string]*Session),
		byCode:      make(map[string]*Session),
		byToken:     make(map[string]*Session),
		peerSession: make(map[string]string),
		nowFn:       time.Now,
	}
}

func (m *Manager) ActiveCount() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return len(m.sessions)
}

func (m *Manager) iceServers() []protocol.ICEServer {
	return []protocol.ICEServer{{URLs: m.cfg.STUNUrls}}
}

func (m *Manager) CreateSession(host Peer, deviceName string) (*Session, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	if _, exists := m.peerSession[host.ID()]; exists {
		return nil, fmt.Errorf(protocol.ErrInvalidState)
	}

	code, err := m.generateUniqueCodeLocked()
	if err != nil {
		return nil, err
	}
	token, err := randomToken(24)
	if err != nil {
		return nil, err
	}
	hostSecret, err := randomToken(16)
	if err != nil {
		return nil, err
	}
	id, err := randomHex(12)
	if err != nil {
		return nil, err
	}

	if strings.TrimSpace(deviceName) == "" {
		deviceName = "Host Device"
	}

	now := m.nowFn()
	sess := &Session{
		ID:         id,
		Code:       code,
		Token:      token,
		HostLabel:  truncate(deviceName, 48),
		Host:       host,
		HostSecret: hostSecret,
		State:      StateWaiting,
		ExpiresAt:  now.Add(m.cfg.SessionTTL),
	}

	m.sessions[id] = sess
	m.byCode[code] = sess
	m.byToken[token] = sess
	m.peerSession[host.ID()] = id

	return sess, nil
}

func (m *Manager) JoinSession(viewer Peer, code, token, viewerLabel string) (string, string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	if _, exists := m.peerSession[viewer.ID()]; exists {
		return "", "", fmt.Errorf(protocol.ErrInvalidState)
	}

	var sess *Session
	if token != "" {
		sess = m.byToken[strings.TrimSpace(token)]
	} else if code != "" {
		sess = m.byCode[strings.TrimSpace(code)]
	}
	if sess == nil {
		return "", "", fmt.Errorf(protocol.ErrSessionNotFound)
	}

	if m.nowFn().After(sess.ExpiresAt) && sess.State == StateWaiting {
		m.cleanupSessionLocked(sess, "session_expired")
		return "", "", fmt.Errorf(protocol.ErrSessionExpired)
	}

	if sess.State != StateWaiting || sess.Viewer != nil || sess.PendingViewer != nil {
		return "", "", fmt.Errorf(protocol.ErrSessionFull)
	}

	if sess.Host == nil {
		return "", "", fmt.Errorf(protocol.ErrSessionExpired)
	}

	if strings.TrimSpace(viewerLabel) == "" {
		viewerLabel = "Viewer"
	}
	viewerSecret, err := randomToken(16)
	if err != nil {
		return "", "", err
	}

	sess.State = StateConfirming
	sess.PendingViewer = viewer
	sess.PendingLabel = truncate(viewerLabel, 48)
	sess.ViewerSecret = viewerSecret
	m.peerSession[viewer.ID()] = sess.ID

	if sess.ConfirmTimer != nil {
		sess.ConfirmTimer.Stop()
	}
	sess.ConfirmTimer = time.AfterFunc(m.cfg.ConfirmTimeout, func() {
		m.handleConfirmTimeout(sess.ID, viewer.ID())
	})

	_ = sess.Host.Send(mustEnvelope(protocol.TypeJoinRequested, sess.ID, protocol.JoinRequestedPayload{
		ViewerID:    viewer.ID(),
		ViewerLabel: sess.PendingLabel,
	}))
	_ = viewer.Send(mustEnvelope(protocol.TypeJoinPending, sess.ID, protocol.JoinPendingPayload{
		SessionID:  sess.ID,
		HostLabel:  sess.HostLabel,
		PeerSecret: viewerSecret,
	}))

	return sess.ID, viewerSecret, nil
}

func (m *Manager) ConfirmViewer(host Peer, sessionID, viewerID string, accepted bool) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	sess := m.sessions[sessionID]
	if sess == nil {
		return fmt.Errorf(protocol.ErrSessionNotFound)
	}
	if sess.Host == nil || sess.Host.ID() != host.ID() {
		return fmt.Errorf(protocol.ErrUnauthorized)
	}
	if sess.State != StateConfirming || sess.PendingViewer == nil || sess.PendingViewer.ID() != viewerID {
		return fmt.Errorf(protocol.ErrInvalidState)
	}

	if sess.ConfirmTimer != nil {
		sess.ConfirmTimer.Stop()
		sess.ConfirmTimer = nil
	}

	viewer := sess.PendingViewer
	sess.PendingViewer = nil

	if !accepted {
		delete(m.peerSession, viewer.ID())
		sess.ViewerSecret = ""
		sess.State = StateWaiting
		_ = viewer.Send(mustEnvelope(protocol.TypeJoinRejected, sess.ID, protocol.JoinRejectedPayload{
			Reason: "host_rejected",
		}))
		return nil
	}

	sess.Viewer = viewer
	sess.State = StateReady
	// Invalidate 6-digit code & token once viewer is accepted so no third party can join.
	delete(m.byCode, sess.Code)
	delete(m.byToken, sess.Token)

	ice := m.iceServers()
	_ = sess.Host.Send(mustEnvelope(protocol.TypeSessionReady, sess.ID, protocol.SessionReadyPayload{
		SessionID:  sess.ID,
		Role:       "host",
		ICEServers: ice,
	}))
	_ = sess.Viewer.Send(mustEnvelope(protocol.TypeSessionReady, sess.ID, protocol.SessionReadyPayload{
		SessionID:  sess.ID,
		Role:       "viewer",
		ICEServers: ice,
	}))
	return nil
}

func (m *Manager) RelaySignal(sender Peer, env protocol.Envelope) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	sessID, ok := m.peerSession[sender.ID()]
	if !ok {
		return fmt.Errorf(protocol.ErrUnauthorized)
	}
	sess := m.sessions[sessID]
	if sess == nil || sess.State != StateReady {
		return fmt.Errorf(protocol.ErrInvalidState)
	}

	if env.Type == protocol.TypeSignalICE {
		var ice protocol.ICEPayload
		if err := json.Unmarshal(env.Payload, &ice); err != nil {
			return fmt.Errorf(protocol.ErrInvalidMessage)
		}
		if IsRelayCandidate(ice.Candidate) {
			return fmt.Errorf(protocol.ErrRelayCandidateForbidden)
		}
	}

	var target Peer
	if sess.Host != nil && sess.Host.ID() == sender.ID() {
		target = sess.Viewer
	} else if sess.Viewer != nil && sess.Viewer.ID() == sender.ID() {
		target = sess.Host
	}
	if target == nil {
		return fmt.Errorf(protocol.ErrInvalidState)
	}

	env.SessionID = sess.ID
	return target.Send(env)
}

func (m *Manager) RejoinSession(peer Peer, sessionID, role, peerSecret string) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	sess := m.sessions[sessionID]
	if sess == nil {
		return fmt.Errorf(protocol.ErrSessionNotFound)
	}
	if sess.State != StateReady && sess.State != StateWaiting && sess.State != StateConfirming {
		return fmt.Errorf(protocol.ErrInvalidState)
	}

	switch role {
	case "host":
		if sess.HostSecret == "" || sess.HostSecret != peerSecret {
			return fmt.Errorf(protocol.ErrUnauthorized)
		}
		if sess.Host != nil && sess.Host.ID() != peer.ID() {
			delete(m.peerSession, sess.Host.ID())
		}
		if sess.HostGraceTimer != nil {
			sess.HostGraceTimer.Stop()
			sess.HostGraceTimer = nil
		}
		sess.Host = peer
		m.peerSession[peer.ID()] = sess.ID
		if sess.Viewer != nil {
			_ = sess.Viewer.Send(mustEnvelope(protocol.TypePeerReconnected, sess.ID, struct{}{}))
		}
	case "viewer":
		if sess.ViewerSecret == "" || sess.ViewerSecret != peerSecret {
			return fmt.Errorf(protocol.ErrUnauthorized)
		}
		if sess.ViewGraceTimer != nil {
			sess.ViewGraceTimer.Stop()
			sess.ViewGraceTimer = nil
		}
		if sess.Viewer != nil && sess.Viewer.ID() != peer.ID() {
			delete(m.peerSession, sess.Viewer.ID())
		}
		if sess.PendingViewer != nil && sess.PendingViewer.ID() != peer.ID() {
			delete(m.peerSession, sess.PendingViewer.ID())
		}
		if sess.State == StateConfirming {
			sess.PendingViewer = peer
		} else {
			sess.Viewer = peer
		}
		m.peerSession[peer.ID()] = sess.ID
		if sess.Host != nil && sess.State == StateReady {
			_ = sess.Host.Send(mustEnvelope(protocol.TypePeerReconnected, sess.ID, struct{}{}))
		}
	default:
		return fmt.Errorf(protocol.ErrInvalidMessage)
	}

	if sess.State == StateWaiting || sess.State == StateConfirming {
		if role == "host" {
			raw, _ := json.Marshal(protocol.SessionCreatedPayload{
				SessionID:  sess.ID,
				Code:       sess.Code,
				Token:      sess.Token,
				PeerSecret: sess.HostSecret,
				ExpiresAt:  sess.ExpiresAt.Unix(),
				ICEServers: m.iceServers(),
			})
			_ = peer.Send(protocol.Envelope{
				Type:      protocol.TypeSessionCreated,
				SessionID: sess.ID,
				Payload:   raw,
			})
			if sess.State == StateConfirming && sess.PendingViewer != nil {
				_ = peer.Send(mustEnvelope(protocol.TypeJoinRequested, sess.ID, protocol.JoinRequestedPayload{
					ViewerID:    sess.PendingViewer.ID(),
					ViewerLabel: sess.PendingLabel,
				}))
			}
		} else {
			_ = peer.Send(mustEnvelope(protocol.TypeJoinPending, sess.ID, protocol.JoinPendingPayload{
				SessionID:  sess.ID,
				HostLabel:  sess.HostLabel,
				PeerSecret: sess.ViewerSecret,
			}))
		}
		return nil
	}

	_ = peer.Send(mustEnvelope(protocol.TypeSessionReady, sess.ID, protocol.SessionReadyPayload{
		SessionID:  sess.ID,
		Role:       role,
		ICEServers: m.iceServers(),
	}))
	return nil
}

func (m *Manager) EndSession(sender Peer, reason string) {
	m.mu.Lock()
	defer m.mu.Unlock()

	sessID, ok := m.peerSession[sender.ID()]
	if !ok {
		return
	}
	sess := m.sessions[sessID]
	if sess == nil {
		delete(m.peerSession, sender.ID())
		return
	}
	if strings.TrimSpace(reason) == "" {
		reason = "user_ended"
	}
	m.cleanupSessionLocked(sess, reason)
}

func (m *Manager) HandleDisconnect(peer Peer) {
	m.mu.Lock()
	defer m.mu.Unlock()

	sessID, ok := m.peerSession[peer.ID()]
	if !ok {
		return
	}
	delete(m.peerSession, peer.ID())

	sess := m.sessions[sessID]
	if sess == nil {
		return
	}

	if sess.PendingViewer != nil && sess.PendingViewer.ID() == peer.ID() {
		if sess.ConfirmTimer != nil {
			sess.ConfirmTimer.Stop()
			sess.ConfirmTimer = nil
		}
		sess.PendingViewer = nil
		sess.ViewerSecret = ""
		sess.State = StateWaiting
		return
	}

	if sess.State != StateReady && sess.State != StateWaiting {
		m.cleanupSessionLocked(sess, "peer_disconnected")
		return
	}

	if sess.State == StateWaiting {
		if sess.Host != nil && sess.Host.ID() == peer.ID() {
			sess.Host = nil
			waitGrace := m.cfg.ConfirmTimeout
			if waitGrace < m.cfg.ReconnectGrace {
				waitGrace = m.cfg.ReconnectGrace
			}
			sess.HostGraceTimer = time.AfterFunc(waitGrace, func() {
				m.handleGraceTimeout(sess.ID, "host")
			})
		} else {
			m.cleanupSessionLocked(sess, "peer_disconnected")
		}
		return
	}

	graceSec := int(m.cfg.ReconnectGrace.Seconds())
	if sess.Host != nil && sess.Host.ID() == peer.ID() {
		sess.Host = nil
		if sess.Viewer != nil {
			_ = sess.Viewer.Send(mustEnvelope(protocol.TypePeerDisconnected, sess.ID, protocol.PeerDisconnectedPayload{
				Temporary:    true,
				GraceSeconds: graceSec,
			}))
		}
		sess.HostGraceTimer = time.AfterFunc(m.cfg.ReconnectGrace, func() {
			m.handleGraceTimeout(sess.ID, "host")
		})
	} else if sess.Viewer != nil && sess.Viewer.ID() == peer.ID() {
		sess.Viewer = nil
		if sess.Host != nil {
			_ = sess.Host.Send(mustEnvelope(protocol.TypePeerDisconnected, sess.ID, protocol.PeerDisconnectedPayload{
				Temporary:    true,
				GraceSeconds: graceSec,
			}))
		}
		sess.ViewGraceTimer = time.AfterFunc(m.cfg.ReconnectGrace, func() {
			m.handleGraceTimeout(sess.ID, "viewer")
		})
	}
}

func (m *Manager) SweepExpired() int {
	m.mu.Lock()
	defer m.mu.Unlock()

	now := m.nowFn()
	count := 0
	for _, sess := range m.sessions {
		if sess.State == StateWaiting && now.After(sess.ExpiresAt) {
			m.cleanupSessionLocked(sess, "session_expired")
			count++
		}
	}
	return count
}

func (m *Manager) handleConfirmTimeout(sessionID, viewerID string) {
	m.mu.Lock()
	defer m.mu.Unlock()

	sess := m.sessions[sessionID]
	if sess == nil || sess.State != StateConfirming || sess.PendingViewer == nil || sess.PendingViewer.ID() != viewerID {
		return
	}
	viewer := sess.PendingViewer
	sess.PendingViewer = nil
	sess.ViewerSecret = ""
	sess.ConfirmTimer = nil
	sess.State = StateWaiting
	delete(m.peerSession, viewer.ID())
	_ = viewer.Send(mustEnvelope(protocol.TypeJoinRejected, sess.ID, protocol.JoinRejectedPayload{
		Reason: "confirm_timeout",
	}))
}

func (m *Manager) handleGraceTimeout(sessionID, role string) {
	m.mu.Lock()
	defer m.mu.Unlock()

	sess := m.sessions[sessionID]
	if sess == nil {
		return
	}
	if role == "host" && sess.Host == nil {
		m.cleanupSessionLocked(sess, "host_reconnect_timeout")
	} else if role == "viewer" && sess.Viewer == nil {
		m.cleanupSessionLocked(sess, "viewer_reconnect_timeout")
	}
}

func (m *Manager) cleanupSessionLocked(sess *Session, reason string) {
	if sess.ConfirmTimer != nil {
		sess.ConfirmTimer.Stop()
	}
	if sess.HostGraceTimer != nil {
		sess.HostGraceTimer.Stop()
	}
	if sess.ViewGraceTimer != nil {
		sess.ViewGraceTimer.Stop()
	}

	ended := mustEnvelope(protocol.TypeSessionEnded, sess.ID, protocol.SessionEndedPayload{Reason: reason})
	if sess.Host != nil {
		_ = sess.Host.Send(ended)
		delete(m.peerSession, sess.Host.ID())
	}
	if sess.Viewer != nil {
		_ = sess.Viewer.Send(ended)
		delete(m.peerSession, sess.Viewer.ID())
	}
	if sess.PendingViewer != nil {
		_ = sess.PendingViewer.Send(ended)
		delete(m.peerSession, sess.PendingViewer.ID())
	}

	delete(m.byCode, sess.Code)
	delete(m.byToken, sess.Token)
	delete(m.sessions, sess.ID)
}

func (m *Manager) generateUniqueCodeLocked() (string, error) {
	for i := 0; i < 32; i++ {
		n, err := rand.Int(rand.Reader, big.NewInt(1000000))
		if err != nil {
			return "", err
		}
		code := fmt.Sprintf("%06d", n.Int64())
		if _, exists := m.byCode[code]; !exists {
			return code, nil
		}
	}
	return "", fmt.Errorf("failed to allocate unique 6-digit code")
}

func IsRelayCandidate(candidate string) bool {
	lower := strings.ToLower(candidate)
	return strings.Contains(lower, " typ relay") || strings.HasPrefix(lower, "typ relay")
}

func ICEServersForConfig(cfg config.Config) []protocol.ICEServer {
	return []protocol.ICEServer{{URLs: cfg.STUNUrls}}
}

func mustEnvelope(msgType, sessionID string, payload any) protocol.Envelope {
	raw, _ := json.Marshal(payload)
	return protocol.Envelope{
		Type:      msgType,
		SessionID: sessionID,
		Payload:   raw,
	}
}

func randomToken(numBytes int) (string, error) {
	b := make([]byte, numBytes)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}

func randomHex(numBytes int) (string, error) {
	b := make([]byte, numBytes)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}

func truncate(s string, max int) string {
	r := []rune(s)
	if len(r) <= max {
		return s
	}
	return string(r[:max])
}
