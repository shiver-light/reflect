package ws

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"github.com/reflect-p2p/reflect/server/internal/config"
	"github.com/reflect-p2p/reflect/server/internal/protocol"
	"github.com/reflect-p2p/reflect/server/internal/ratelimit"
	"github.com/reflect-p2p/reflect/server/internal/session"
)

func setupTestWS(t *testing.T) (*httptest.Server, string) {
	t.Helper()
	cfg := config.Config{
		STUNUrls:           []string{"stun:stun.l.google.com:19302"},
		SessionTTL:         5 * time.Minute,
		ConfirmTimeout:     60 * time.Second,
		ReconnectGrace:     15 * time.Second,
		MaxJoinPerMinPerIP: 20,
		MaxFailedAttempts:  3,
		AllowedOrigins:     []string{"*"},
	}
	mgr := session.NewManager(cfg)
	limiter := ratelimit.New(cfg.MaxJoinPerMinPerIP, cfg.MaxFailedAttempts)
	srv := NewServer(cfg, mgr, limiter)
	ts := httptest.NewServer(srv.Routes())
	t.Cleanup(ts.Close)
	wsURL := "ws" + strings.TrimPrefix(ts.URL, "http") + "/ws"
	return ts, wsURL
}

func dialWS(t *testing.T, url string) *websocket.Conn {
	t.Helper()
	conn, _, err := websocket.DefaultDialer.Dial(url, nil)
	if err != nil {
		t.Fatalf("dial failed: %v", err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	return conn
}

func sendEnv(t *testing.T, conn *websocket.Conn, msgType, sessionID string, payload any) {
	t.Helper()
	raw, _ := json.Marshal(payload)
	err := conn.WriteJSON(protocol.Envelope{
		Type:      msgType,
		SessionID: sessionID,
		Payload:   raw,
	})
	if err != nil {
		t.Fatalf("write failed: %v", err)
	}
}

func readEnv(t *testing.T, conn *websocket.Conn) protocol.Envelope {
	t.Helper()
	_ = conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	var env protocol.Envelope
	if err := conn.ReadJSON(&env); err != nil {
		t.Fatalf("read failed: %v", err)
	}
	return env
}

func TestHealthzAndFullSignalingFlow(t *testing.T) {
	ts, wsURL := setupTestWS(t)

	resp, err := http.Get(ts.URL + "/healthz")
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("healthz failed: err=%v status=%v", err, resp)
	}
	_ = resp.Body.Close()

	host := dialWS(t, wsURL)
	viewer := dialWS(t, wsURL)

	// 1. Host creates session
	sendEnv(t, host, protocol.TypeCreateSession, "", protocol.CreateSessionPayload{DeviceName: "Pixel 8"})
	createdEnv := readEnv(t, host)
	if createdEnv.Type != protocol.TypeSessionCreated {
		t.Fatalf("expected session_created, got %s", createdEnv.Type)
	}
	var created protocol.SessionCreatedPayload
	_ = json.Unmarshal(createdEnv.Payload, &created)

	// 2. Viewer joins
	sendEnv(t, viewer, protocol.TypeJoinSession, "", protocol.JoinSessionPayload{Code: created.Code, ViewerLabel: "Web"})
	joinReqEnv := readEnv(t, host)
	if joinReqEnv.Type != protocol.TypeJoinRequested {
		t.Fatalf("expected join_requested, got %s", joinReqEnv.Type)
	}
	var joinReq protocol.JoinRequestedPayload
	_ = json.Unmarshal(joinReqEnv.Payload, &joinReq)

	joinPendEnv := readEnv(t, viewer)
	if joinPendEnv.Type != protocol.TypeJoinPending {
		t.Fatalf("expected join_pending, got %s", joinPendEnv.Type)
	}

	// 3. Host confirms viewer
	sendEnv(t, host, protocol.TypeConfirmViewer, created.SessionID, protocol.ConfirmViewerPayload{
		ViewerID: joinReq.ViewerID,
		Accepted: true,
	})
	if env := readEnv(t, host); env.Type != protocol.TypeSessionReady {
		t.Fatalf("expected host session_ready, got %s", env.Type)
	}
	if env := readEnv(t, viewer); env.Type != protocol.TypeSessionReady {
		t.Fatalf("expected viewer session_ready, got %s", env.Type)
	}

	// 4. Offer & Answer exchange
	sendEnv(t, host, protocol.TypeSignalOffer, created.SessionID, protocol.SDPPayload{SDP: "offer-sdp"})
	offerEnv := readEnv(t, viewer)
	if offerEnv.Type != protocol.TypeSignalOffer {
		t.Fatalf("expected signal_offer, got %s", offerEnv.Type)
	}

	sendEnv(t, viewer, protocol.TypeSignalAnswer, created.SessionID, protocol.SDPPayload{SDP: "answer-sdp"})
	answerEnv := readEnv(t, host)
	if answerEnv.Type != protocol.TypeSignalAnswer {
		t.Fatalf("expected signal_answer, got %s", answerEnv.Type)
	}

	// 5. Relay ICE rejected
	sendEnv(t, host, protocol.TypeSignalICE, created.SessionID, protocol.ICEPayload{
		Candidate: "candidate:1 1 UDP 1234 1.2.3.4 3478 typ relay",
	})
	errEnv := readEnv(t, host)
	if errEnv.Type != protocol.TypeError {
		t.Fatalf("expected error for relay candidate, got %s", errEnv.Type)
	}

	// 6. End session
	sendEnv(t, host, protocol.TypeEndSession, created.SessionID, protocol.EndSessionPayload{Reason: "done"})
	if env := readEnv(t, host); env.Type != protocol.TypeSessionEnded {
		t.Fatalf("expected host session_ended, got %s", env.Type)
	}
	if env := readEnv(t, viewer); env.Type != protocol.TypeSessionEnded {
		t.Fatalf("expected viewer session_ended, got %s", env.Type)
	}
}

func TestFailedCodeAttemptsLockout(t *testing.T) {
	_, wsURL := setupTestWS(t)
	viewer := dialWS(t, wsURL)

	for i := 0; i < 3; i++ {
		sendEnv(t, viewer, protocol.TypeJoinSession, "", protocol.JoinSessionPayload{Code: "999999"})
		env := readEnv(t, viewer)
		if env.Type != protocol.TypeError {
			t.Fatalf("expected error on bad code, got %s", env.Type)
		}
	}

	// 4th attempt should return TOO_MANY_ATTEMPTS
	sendEnv(t, viewer, protocol.TypeJoinSession, "", protocol.JoinSessionPayload{Code: "999999"})
	env := readEnv(t, viewer)
	var errPayload protocol.ErrorPayload
	_ = json.Unmarshal(env.Payload, &errPayload)
	if errPayload.Code != protocol.ErrTooManyAttempts {
		t.Fatalf("expected TOO_MANY_ATTEMPTS, got %s", errPayload.Code)
	}
}
