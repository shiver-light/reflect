# AGENTS.md — Reflect (映)

This file defines engineering rules and boundaries for AI agents and contributors working on **Reflect (映)**.

## 1. Product Boundaries (Non-Negotiable)
- **1-to-1 P2P Screen Sharing Only**: iOS and Android can share and view; Web can only view.
- **No Remote Control**: Strictly view-only. No touch/mouse/keyboard injection.
- **Strict P2P Media**: Video MUST travel over WebRTC P2P (`DTLS-SRTP`).
- **No Media Relay**: No TURN, SFU, MCU, or any media upload/forwarding/storage server.
- **Fail Explicitly on Direct Connection Failure**: Never silently fall back to relay.
- **No Feature Creep**: No accounts, chat, audio, recording, file transfer, or multi-party sessions.

## 2. Security & ICE Constraints
- `iceServers` MUST contain **STUN-only** URLs (e.g., `stun:...`).
- Reject/ignore any `relay` type ICE candidate on both signaling and client layers.
- Verify the selected ICE candidate pair does not use `relay` type.
- 6-digit connection codes must have short TTL (default 5 minutes), failed-attempt limits, and rate limits.
- Share links must use high-entropy random tokens (>= 128 bits / 22+ base64url chars).
- Each session allows at most 1 sharer (host) and 1 viewer.
- Host MUST explicitly confirm the viewer before starting screen capture.
- Never log screen pixel data, full session tokens, or sensitive network details.

## 3. Architecture & Code Organization
- Monorepo layout:
  - `docs/` — PRD, Architecture, Signaling Protocol, State Machine, UI, Roadmap
  - `server/` — Go WebSocket signaling & in-memory session manager
  - `web/` — TypeScript + Vite WebRTC viewer (no camera/mic permissions)
  - `android/` — Kotlin + Jetpack Compose + MediaProjection + Foreground Service + Native WebRTC
  - `ios/` — Swift + SwiftUI + ReplayKit Broadcast Upload Extension + Native WebRTC (Xcode 15.3 compatible)
  - `deploy/` — Docker Compose, STUN-only Coturn config, environment examples
- Separate concerns cleanly: Screen Capture, Signaling, WebRTC Transport, Session Management, and UI.

## 4. Verification Rules
- Never use fake video frames or fake connection states to simulate working features.
- Always run `go test ./...` for `server/` and `npm run build` / `npm test` for `web/` after changes.
- Report exact build/test results and any platform-specific steps that require Xcode or Android Studio.
