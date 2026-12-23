# Signaling Protocol — Reflect (映)

Transport: **WebSocket** (`/ws`) using UTF-8 JSON envelopes.

## 1. Envelope Format

```json
{
  "type": "string",
  "sessionId": "string (optional)",
  "requestId": "string (optional)",
  "payload": {}
}
```

## 2. Client → Server Messages

| Type | Role | Payload | Description |
|---|---|---|---|
| `create_session` | Host | `{ "deviceName": "iPhone" }` | Creates a new 1-to-1 session |
| `join_session` | Viewer | `{ "code": "123456" }` OR `{ "token": "..." }` | Requests to join a session |
| `confirm_viewer` | Host | `{ "viewerId": "...", "accepted": true }` | Explicitly accepts or rejects viewer |
| `signal_offer` | Host/Viewer | `{ "sdp": "..." }` | Relays WebRTC SDP Offer |
| `signal_answer` | Host/Viewer | `{ "sdp": "..." }` | Relays WebRTC SDP Answer |
| `signal_ice` | Host/Viewer | `{ "candidate": "...", "sdpMid": "...", "sdpMLineIndex": 0 }` | Relays non-relay ICE candidate |
| `end_session` | Host/Viewer | `{ "reason": "user_ended" }` | Terminates the session |
| `ping` | Any | `{}` | Application-level heartbeat |

> **Relay Rejection Rule**: If `signal_ice` contains `typ relay` in `candidate`, the server and clients MUST reject it with error `RELAY_CANDIDATE_FORBIDDEN`.

## 3. Server → Client Messages

| Type | Target | Payload | Description |
|---|---|---|---|
| `session_created` | Host | `{ "sessionId": "...", "code": "123456", "token": "...", "expiresAt": 1700000000, "iceServers": [...] }` | Returns 6-digit code, token, TTL, STUN servers |
| `join_requested` | Host | `{ "viewerId": "...", "viewerLabel": "Chrome on macOS" }` | Prompts Host to accept/reject |
| `join_pending` | Viewer | `{ "sessionId": "...", "hostLabel": "Pixel 8" }` | Viewer waits for Host confirmation |
| `session_ready` | Both | `{ "sessionId": "...", "role": "host\|viewer", "iceServers": [...] }` | Host accepted; start WebRTC negotiation |
| `join_rejected` | Viewer | `{ "reason": "host_rejected" }` | Host declined the viewer |
| `signal_offer` | Peer | `{ "sdp": "..." }` | Forwarded SDP Offer |
| `signal_answer` | Peer | `{ "sdp": "..." }` | Forwarded SDP Answer |
| `signal_ice` | Peer | `{ "candidate": "...", "sdpMid": "...", "sdpMLineIndex": 0 }` | Forwarded non-relay ICE candidate |
| `peer_disconnected` | Peer | `{ "temporary": true, "graceSeconds": 15 }` | Peer socket dropped; reconnect window open |
| `peer_reconnected` | Peer | `{}` | Peer re-attached to session |
| `session_ended` | Both | `{ "reason": "..." }` | Session closed; release all resources |
| `error` | Sender | `{ "code": "ERR_...", "message": "..." }` | Structured protocol/rate-limit error |
| `pong` | Sender | `{ "serverTime": 1700000000 }` | Heartbeat response |

## 4. Standard Error Codes

| Code | Meaning |
|---|---|
| `INVALID_MESSAGE` | Malformed JSON or unknown message type |
| `SESSION_NOT_FOUND` | Code or token does not exist |
| `SESSION_EXPIRED` | Session TTL elapsed |
| `SESSION_FULL` | Session already has an active viewer |
| `RATE_LIMITED` | Too many join/create requests from IP |
| `TOO_MANY_ATTEMPTS` | Too many failed code guesses; code invalidated |
| `UNAUTHORIZED` | Action not allowed for current role or state |
| `INVALID_STATE` | Message invalid in current session state |
| `RELAY_CANDIDATE_FORBIDDEN` | Relay ICE candidate rejected per P2P-only policy |
| `P2P_FAILED` | Direct ICE/DTLS connection failed |

## 5. Timeouts & Limits
- **Code TTL**: 300 seconds (5 minutes) while waiting for viewer.
- **Confirmation Timeout**: 60 seconds for Host to accept/reject.
- **Reconnect Grace Window**: 15 seconds for temporary WebSocket drop.
- **Max Failed Code Attempts**: 5 per IP / 10 per session before invalidation.
- **Rate Limit**: Max 10 `join_session` requests per minute per IP.
- **Heartbeat**: Client pings every 15s; server expires idle sockets after 45s.
