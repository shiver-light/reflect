# Implementation Roadmap — Reflect (映)

## Phase 1: Foundation, Docs, Go Signaling Server & Web Viewer
- [x] Monorepo directory structure (`docs`, `server`, `web`, `android`, `ios`, `deploy`)
- [x] Architecture, PRD, Signaling Protocol, State Machine, UI specs
- [ ] Go WebSocket signaling server with in-memory sessions, 6-digit code TTL, rate limiting, relay ICE rejection, `/healthz`
- [ ] Go unit & integration protocol tests
- [ ] Web TypeScript + Vite viewer with STUN-only WebRTC, relay rejection, stats, fullscreen, error handling
- [ ] Docker Compose with signaling server + STUN-only Coturn

## Phase 2: Android Host (MediaProjection + WebRTC)
- [ ] Android Kotlin + Jetpack Compose project
- [ ] `MediaProjection` + `ForegroundService` screen capture
- [ ] Native WebRTC sender (720p@30fps, H.264/VP8, STUN-only, relay rejection)
- [ ] Android → Web end-to-end sharing flow

## Phase 3: iOS Host (ReplayKit + WebRTC)
- [ ] Xcode 15.3 compatible Swift/SwiftUI project + `BroadcastUploadExtension`
- [ ] App Group IPC + `ScreenCaptureSource` abstraction (ScreenCaptureKit-ready)
- [ ] Native WebRTC sender
- [ ] iOS → Web end-to-end sharing flow

## Phase 4: Native Mobile Viewers (iOS & Android)
- [ ] Android Viewer screen + QR scanner + code entry
- [ ] iOS Viewer screen + QR scanner + code entry
- [ ] Cross-platform iOS <-> Android <-> Web interoperability

## Phase 5: Hardening & Polish
- [ ] Orientation changes (portrait/landscape)
- [ ] Bounded reconnection (max 3 attempts / 15s grace)
- [ ] Real-time diagnostics (resolution, FPS, bitrate, RTT, candidate pair check)
- [ ] Deterministic resource cleanup & minimalist UI polish
