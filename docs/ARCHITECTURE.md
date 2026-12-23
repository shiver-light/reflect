# Architecture — Reflect (映)

## 1. High-Level Topology

```
+-------------------+         WebSocket (Signaling)         +-------------------+
|   Host (iOS/And)  | <-----------------------------------> |  Go Signaling     |
|  - Capture Layer  |                                       |  Server (Memory)  |
|  - WebRTC Sender  | <---+                           +---> |  - /ws            |
+-------------------+     |                           |     |  - /healthz       |
         ^                | WebRTC P2P (DTLS-SRTP)    |     +-------------------+
         |                | STUN-only ICE             |
         |                v                           |     +-------------------+
         |          +-------------------+             |     |  STUN Server      |
         +----------|  Viewer (Web/Mob) |<------------+     |  (stun-only)      |
                    +-------------------+                   +-------------------+
```

## 2. Strict Separation of Concerns
Every client implements 5 decoupled modules:
1. **Capture Layer** (`ScreenCapturer`):
   - Android: `MediaProjection` + `ForegroundService` (`mediaProjection` type).
   - iOS: `ReplayKit` `RPBroadcastUploadExtension` + App Group IPC (designed behind a `ScreenCaptureSource` protocol for future `ScreenCaptureKit` migration).
2. **Signaling Layer** (`SignalingClient`):
   - Manages WebSocket connection, heartbeats, reconnects, and JSON message serialization.
3. **WebRTC Transport Layer** (`PeerTransport`):
   - Configures `RTCPeerConnection` with STUN-only `iceServers`.
   - Enforces send-only video track on Host and recv-only video transceiver on Viewer.
   - Filters out `relay` ICE candidates and inspects `RTCIceCandidatePair` stats to verify non-relay P2P path.
   - Collects real-time `RTCStatsReport` (resolution, FPS, bitrate, RTT).
4. **Session Controller** (`SessionManager`):
   - Drives the shared state machine (`Idle` -> `Waiting` -> `Confirming` -> `Connecting` -> `Connected` -> `Ended` / `Failed`).
5. **UI Layer**:
   - Thin declarative views (SwiftUI / Jetpack Compose / DOM+CSS) observing `SessionManager` state.

## 3. Codec & Media Profile
- **Target Resolution**: 1280x720 (720p), adapting to orientation changes (portrait/landscape).
- **Target Frame Rate**: 30 FPS.
- **Bitrate**: Adaptive (initial ~1.5–2.5 Mbps, scaled by WebRTC GCC/BWE).
- **Video Codecs**: Prefer hardware-accelerated H.264; allow VP8 negotiation fallback.
- **Audio**: Disabled (no audio track, no microphone permission).
