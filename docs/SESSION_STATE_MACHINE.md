# Session State Machine — Reflect (映)

## 1. States

| State | Description |
|---|---|
| `IDLE` | Initial state; no active session |
| `CREATING` | Host requested session creation |
| `WAITING_FOR_VIEWER` | Host has 6-digit code & QR; waiting for viewer |
| `JOINING` | Viewer submitted code/token; waiting for server/host |
| `CONFIRMING_VIEWER` | Host received `join_requested`; awaiting explicit user decision |
| `AUTHORIZING_CAPTURE` | Host accepted viewer; requesting OS screen capture permission |
| `CONNECTING_P2P` | Exchanging SDP & STUN ICE candidates |
| `CONNECTED` | WebRTC DTLS-SRTP P2P video track active |
| `RECONNECTING` | Temporary network drop; within 15s / max 3 attempts |
| `ENDED` | Cleanly terminated by user or timeout |
| `FAILED` | Unrecoverable error (e.g., `P2P_FAILED`, `PERMISSION_DENIED`) |

## 2. State Transitions

```
IDLE
  ├─(Host: create)──> CREATING ──(session_created)──> WAITING_FOR_VIEWER
  └─(Viewer: join)──> JOINING  ──(join_pending)─────> CONNECTING_P2P (after session_ready)

WAITING_FOR_VIEWER
  ├─(join_requested)──> CONFIRMING_VIEWER
  ├─(TTL 300s)────────> ENDED
  └─(user cancel)─────> ENDED

CONFIRMING_VIEWER
  ├─(Host rejects)────> WAITING_FOR_VIEWER (or ENDED if cancelled)
  ├─(Host accepts)────> AUTHORIZING_CAPTURE
  └─(60s timeout)─────> WAITING_FOR_VIEWER

AUTHORIZING_CAPTURE
  ├─(OS granted)──────> CONNECTING_P2P
  └─(OS denied)───────> FAILED (send end_session)

CONNECTING_P2P
  ├─(ICE connected & non-relay)──> CONNECTED
  ├─(ICE failed / 20s timeout)───> FAILED (P2P direct connection failed)
  └─(user cancel)────────────────> ENDED

CONNECTED
  ├─(ICE disconnected)───────────> RECONNECTING (up to 3 attempts / 15s)
  ├─(user stop / peer ended)─────> ENDED
  └─(unrecoverable error)────────> FAILED

RECONNECTING
  ├─(ICE restored)───────────────> CONNECTED
  └─(attempts exhausted/timeout)─> FAILED
```

## 3. Resource Cleanup Invariant
Transitioning to `ENDED` or `FAILED` MUST synchronously/deterministically:
1. Stop screen capturer (`MediaProjection` / `ReplayKit` extension finish).
2. Stop and dispose local/remote `VideoTrack`.
3. Close `RTCPeerConnection`.
4. Close `WebSocket` signaling connection.
