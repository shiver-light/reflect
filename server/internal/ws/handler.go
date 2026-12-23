package ws

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"log"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
	"github.com/reflect-p2p/reflect/server/internal/config"
	"github.com/reflect-p2p/reflect/server/internal/protocol"
	"github.com/reflect-p2p/reflect/server/internal/ratelimit"
	"github.com/reflect-p2p/reflect/server/internal/session"
)

const (
	writeWait  = 10 * time.Second
	pongWait   = 45 * time.Second
	maxMsgSize = 256 * 1024
)

type Server struct {
	cfg      config.Config
	mgr      *session.Manager
	limiter  *ratelimit.Limiter
	upgrader websocket.Upgrader
}

func NewServer(cfg config.Config, mgr *session.Manager, limiter *ratelimit.Limiter) *Server {
	return &Server{
		cfg:     cfg,
		mgr:     mgr,
		limiter: limiter,
		upgrader: websocket.Upgrader{
			ReadBufferSize:  4096,
			WriteBufferSize: 4096,
			CheckOrigin: func(r *http.Request) bool {
				for _, o := range cfg.AllowedOrigins {
					if o == "*" || strings.EqualFold(o, r.Header.Get("Origin")) {
						return true
					}
				}
				return len(cfg.AllowedOrigins) == 0
			},
		},
	}
}

func (s *Server) Routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", s.handleHealth)
	mux.HandleFunc("/ws", s.handleWS)
	return mux
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"status":         "ok",
		"activeSessions": s.mgr.ActiveCount(),
		"stunConfigured": len(s.cfg.STUNUrls) > 0,
	})
}

func (s *Server) handleWS(w http.ResponseWriter, r *http.Request) {
	conn, err := s.upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}

	peer := newWSPeer(conn, clientIP(r))
	defer func() {
		s.mgr.HandleDisconnect(peer)
		_ = peer.Close()
	}()

	conn.SetReadLimit(maxMsgSize)
	_ = conn.SetReadDeadline(time.Now().Add(pongWait))
	conn.SetPongHandler(func(string) error {
		return conn.SetReadDeadline(time.Now().Add(pongWait))
	})

	for {
		_, data, err := conn.ReadMessage()
		if err != nil {
			return
		}
		_ = conn.SetReadDeadline(time.Now().Add(pongWait))

		var env protocol.Envelope
		if err := json.Unmarshal(data, &env); err != nil {
			s.sendError(peer, env.RequestID, protocol.ErrInvalidMessage, "Malformed JSON envelope")
			continue
		}
		s.dispatch(peer, env)
	}
}

func (s *Server) dispatch(peer *wsPeer, env protocol.Envelope) {
	if env.Type != protocol.TypePing {
		log.Printf("[ws] peer=%s type=%s session=%s bytes=%d", peer.ID()[:6], env.Type, env.SessionID, len(env.Payload))
	}
	switch env.Type {
	case protocol.TypePing:
		raw, _ := json.Marshal(protocol.PongPayload{ServerTime: time.Now().Unix()})
		_ = peer.Send(protocol.Envelope{
			Type:      protocol.TypePong,
			RequestID: env.RequestID,
			Payload:   raw,
		})

	case protocol.TypeCreateSession:
		var req protocol.CreateSessionPayload
		if len(env.Payload) > 0 {
			if err := json.Unmarshal(env.Payload, &req); err != nil {
				s.sendError(peer, env.RequestID, protocol.ErrInvalidMessage, "Invalid create_session payload")
				return
			}
		}
		sess, err := s.mgr.CreateSession(peer, req.DeviceName)
		if err != nil {
			s.sendError(peer, env.RequestID, err.Error(), "Unable to create session")
			return
		}
		raw, _ := json.Marshal(protocol.SessionCreatedPayload{
			SessionID:  sess.ID,
			Code:       sess.Code,
			Token:      sess.Token,
			PeerSecret: sess.HostSecret,
			ExpiresAt:  sess.ExpiresAt.Unix(),
			ICEServers: session.ICEServersForConfig(s.cfg),
		})
		_ = peer.Send(protocol.Envelope{
			Type:      protocol.TypeSessionCreated,
			SessionID: sess.ID,
			RequestID: env.RequestID,
			Payload:   raw,
		})

	case protocol.TypeJoinSession:
		ip := peer.RemoteIP()
		if s.limiter.IsBlocked(ip) {
			s.sendError(peer, env.RequestID, protocol.ErrTooManyAttempts, "Too many failed attempts")
			return
		}
		if !s.limiter.AllowJoin(ip, time.Now()) {
			s.sendError(peer, env.RequestID, protocol.ErrRateLimited, "Rate limit exceeded")
			return
		}
		var req protocol.JoinSessionPayload
		if err := json.Unmarshal(env.Payload, &req); err != nil {
			s.sendError(peer, env.RequestID, protocol.ErrInvalidMessage, "Invalid join_session payload")
			return
		}
		if strings.TrimSpace(req.Code) == "" && strings.TrimSpace(req.Token) == "" {
			s.sendError(peer, env.RequestID, protocol.ErrInvalidMessage, "Code or token is required")
			return
		}
		_, _, err := s.mgr.JoinSession(peer, req.Code, req.Token, req.ViewerLabel)
		if err != nil {
			code := err.Error()
			if code == protocol.ErrSessionNotFound && strings.TrimSpace(req.Code) != "" {
				s.limiter.RecordFailure(ip)
			}
			s.sendError(peer, env.RequestID, code, "Unable to join session")
			return
		}
		s.limiter.ResetFailure(ip)

	case protocol.TypeRejoinSession:
		var req protocol.RejoinSessionPayload
		if err := json.Unmarshal(env.Payload, &req); err != nil {
			s.sendError(peer, env.RequestID, protocol.ErrInvalidMessage, "Invalid rejoin_session payload")
			return
		}
		if err := s.mgr.RejoinSession(peer, req.SessionID, req.Role, req.PeerSecret); err != nil {
			s.sendError(peer, env.RequestID, err.Error(), "Unable to rejoin session")
		}

	case protocol.TypeConfirmViewer:
		var req protocol.ConfirmViewerPayload
		if err := json.Unmarshal(env.Payload, &req); err != nil {
			s.sendError(peer, env.RequestID, protocol.ErrInvalidMessage, "Invalid confirm_viewer payload")
			return
		}
		if err := s.mgr.ConfirmViewer(peer, env.SessionID, req.ViewerID, req.Accepted); err != nil {
			s.sendError(peer, env.RequestID, err.Error(), "Unable to confirm viewer")
		}

	case protocol.TypeSignalOffer, protocol.TypeSignalAnswer, protocol.TypeSignalICE:
		if err := s.mgr.RelaySignal(peer, env); err != nil {
			s.sendError(peer, env.RequestID, err.Error(), "Signal rejected")
		}

	case protocol.TypeEndSession:
		var req protocol.EndSessionPayload
		if len(env.Payload) > 0 {
			_ = json.Unmarshal(env.Payload, &req)
		}
		s.mgr.EndSession(peer, req.Reason)

	default:
		s.sendError(peer, env.RequestID, protocol.ErrInvalidMessage, "Unknown message type")
	}
}

func (s *Server) sendError(peer *wsPeer, requestID, code, msg string) {
	log.Printf("[ws] error peer=%s code=%s msg=%s", peer.ID()[:6], code, msg)
	raw, _ := json.Marshal(protocol.ErrorPayload{Code: code, Message: msg})
	_ = peer.Send(protocol.Envelope{
		Type:      protocol.TypeError,
		RequestID: requestID,
		Payload:   raw,
	})
}

type wsPeer struct {
	id   string
	ip   string
	conn *websocket.Conn
	mu   sync.Mutex
}

func newWSPeer(conn *websocket.Conn, ip string) *wsPeer {
	b := make([]byte, 8)
	_, _ = rand.Read(b)
	return &wsPeer{
		id:   hex.EncodeToString(b),
		ip:   ip,
		conn: conn,
	}
}

func (p *wsPeer) ID() string       { return p.id }
func (p *wsPeer) RemoteIP() string { return p.ip }

func (p *wsPeer) Send(env protocol.Envelope) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	_ = p.conn.SetWriteDeadline(time.Now().Add(writeWait))
	return p.conn.WriteJSON(env)
}

func (p *wsPeer) Close() error {
	return p.conn.Close()
}

func clientIP(r *http.Request) string {
	if xff := r.Header.Get("X-Forwarded-For"); xff != "" {
		parts := strings.Split(xff, ",")
		if len(parts) > 0 {
			return strings.TrimSpace(parts[0])
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}
