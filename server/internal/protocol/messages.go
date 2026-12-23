package protocol

import "encoding/json"

// Client -> Server message types
const (
	TypeCreateSession = "create_session"
	TypeJoinSession   = "join_session"
	TypeRejoinSession = "rejoin_session"
	TypeConfirmViewer = "confirm_viewer"
	TypeSignalOffer   = "signal_offer"
	TypeSignalAnswer  = "signal_answer"
	TypeSignalICE     = "signal_ice"
	TypeEndSession    = "end_session"
	TypePing          = "ping"
)

// Server -> Client message types
const (
	TypeSessionCreated   = "session_created"
	TypeJoinRequested    = "join_requested"
	TypeJoinPending      = "join_pending"
	TypeSessionReady     = "session_ready"
	TypeJoinRejected     = "join_rejected"
	TypePeerDisconnected = "peer_disconnected"
	TypePeerReconnected  = "peer_reconnected"
	TypeSessionEnded     = "session_ended"
	TypeError            = "error"
	TypePong             = "pong"
)

// Standard error codes
const (
	ErrInvalidMessage          = "INVALID_MESSAGE"
	ErrSessionNotFound         = "SESSION_NOT_FOUND"
	ErrSessionExpired          = "SESSION_EXPIRED"
	ErrSessionFull             = "SESSION_FULL"
	ErrRateLimited             = "RATE_LIMITED"
	ErrTooManyAttempts         = "TOO_MANY_ATTEMPTS"
	ErrUnauthorized            = "UNAUTHORIZED"
	ErrInvalidState            = "INVALID_STATE"
	ErrRelayCandidateForbidden = "RELAY_CANDIDATE_FORBIDDEN"
)

type Envelope struct {
	Type      string          `json:"type"`
	SessionID string          `json:"sessionId,omitempty"`
	RequestID string          `json:"requestId,omitempty"`
	Payload   json.RawMessage `json:"payload,omitempty"`
}

type ICEServer struct {
	URLs []string `json:"urls"`
}

type CreateSessionPayload struct {
	DeviceName string `json:"deviceName"`
}

type SessionCreatedPayload struct {
	SessionID      string      `json:"sessionId"`
	Code           string      `json:"code"`
	Token          string      `json:"token"`
	PeerSecret     string      `json:"peerSecret"`
	ExpiresAt      int64       `json:"expiresAt"`
	ICEServers     []ICEServer `json:"iceServers"`
}

type JoinSessionPayload struct {
	Code        string `json:"code,omitempty"`
	Token       string `json:"token,omitempty"`
	ViewerLabel string `json:"viewerLabel,omitempty"`
}

type RejoinSessionPayload struct {
	SessionID  string `json:"sessionId"`
	Role       string `json:"role"`
	PeerSecret string `json:"peerSecret"`
}

type JoinRequestedPayload struct {
	ViewerID    string `json:"viewerId"`
	ViewerLabel string `json:"viewerLabel"`
}

type JoinPendingPayload struct {
	SessionID  string `json:"sessionId"`
	HostLabel  string `json:"hostLabel"`
	PeerSecret string `json:"peerSecret"`
}

type ConfirmViewerPayload struct {
	ViewerID string `json:"viewerId"`
	Accepted bool   `json:"accepted"`
}

type SessionReadyPayload struct {
	SessionID  string      `json:"sessionId"`
	Role       string      `json:"role"`
	ICEServers []ICEServer `json:"iceServers"`
}

type JoinRejectedPayload struct {
	Reason string `json:"reason"`
}

type SDPPayload struct {
	SDP string `json:"sdp"`
}

type ICEPayload struct {
	Candidate     string  `json:"candidate"`
	SDPMid        *string `json:"sdpMid,omitempty"`
	SDPMLineIndex *int    `json:"sdpMLineIndex,omitempty"`
}

type EndSessionPayload struct {
	Reason string `json:"reason,omitempty"`
}

type PeerDisconnectedPayload struct {
	Temporary    bool `json:"temporary"`
	GraceSeconds int  `json:"graceSeconds"`
}

type SessionEndedPayload struct {
	Reason string `json:"reason"`
}

type ErrorPayload struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

type PongPayload struct {
	ServerTime int64 `json:"serverTime"`
}
