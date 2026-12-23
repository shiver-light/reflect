# Product Requirements Document (PRD) — Reflect (映)

## 1. Overview
**Reflect (映)** is a minimalist, cross-platform, 1-to-1 real-time P2P screen-sharing tool across **iOS**, **Android**, and **Web**.

- **iOS & Android**: Can act as both **Host (Sharer)** and **Viewer**.
- **Web**: Acts **only as Viewer** (never requests camera or microphone permissions).

## 2. Core Principles & Boundaries
1. **View-Only Screen Sharing**: No remote control, no input injection.
2. **Pure P2P Media**: Video streams directly from Host to Viewer via WebRTC (`DTLS-SRTP`).
3. **Zero Media Relay**: No TURN, SFU, or MCU. Server handles only session lifecycle, WebSocket signaling, and STUN discovery.
4. **Explicit Failure**: If P2P direct connection fails (e.g., symmetric NAT), surface a clear failure reason and never fall back to relay.
5. **Minimalist Scope**: No user accounts, chat, audio sharing, recording, file transfer, or multi-viewer rooms.

## 3. Core User Flows

### 3.1 Host (Share Screen)
1. Tap **Share Screen** on Home.
2. App creates a temporary session on the signaling server and receives:
   - 6-digit connection code
   - High-entropy share link + QR code
3. Wait on **Share & Waiting** screen.
4. When a Viewer requests to join, Host sees **Viewer Join Confirmation** and must explicitly **Accept** or **Reject**.
5. Upon Accept, Host triggers OS screen capture authorization (Android `MediaProjection` / iOS `ReplayKit`).
6. WebRTC P2P connection is established (720p, 30 FPS target, adaptive bitrate, H.264 hardware preferred, VP8 fallback).
7. Host sees **Sharing** screen with live stats (status, resolution, FPS, bitrate, RTT) and **Stop Sharing** button.

### 3.2 Viewer (Watch Screen)
1. Tap **Watch Screen** on Home (or open a share link directly on Web/Mobile).
2. Enter 6-digit connection code or scan QR code.
3. Wait on **Connecting** screen while Host confirms and WebRTC ICE/DTLS completes.
4. View full-screen-capable shared screen with minimal overlay controls, live stats toggle, and **Disconnect** button.

## 4. Non-Functional Requirements
- **Security**: DTLS-SRTP media encryption, STUN-only ICE, relay candidate rejection, rate-limited 6-digit codes, high-entropy share tokens.
- **Resource Cleanup**: Stopping a session releases screen capturer, video track, `PeerConnection`, and `WebSocket`.
- **UI**: Minimalist black/white/gray palette, native system components, no bottom nav bars or unnecessary animations.
