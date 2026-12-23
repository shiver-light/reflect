# UI Design Specification — Reflect (映)

## 1. Visual Language
- **Palette**: Minimalist monochrome (Black `#0A0A0A`, Charcoal `#171717`, Neutral Gray `#737373`, Border `#E5E5E5`/`#262626`, Off-White `#FAFAFA`, Pure White `#FFFFFF`).
- **Typography**: System native sans-serif (`SF Pro`, `Roboto`, system-ui), monospace (`SF Mono`, `JetBrains Mono`, `ui-monospace`) for 6-digit codes and diagnostics.
- **Controls**: Native platform components (`SwiftUI`, `Material 3` monochrome, standard HTML/CSS). No bottom navigation bars, no decorative cards, no gratuitous animations.

## 2. Screen Inventory (Strictly 8 Screens)
1. **Home (`首页`)**:
   - App title: `Reflect` / `映`
   - Two primary actions: **Share Screen** (iOS/Android) and **Watch Screen** (All platforms; Web shows Watch entry directly or code/link entry).
   - Minimal settings icon button in top corner.
2. **Share & Waiting (`共享屏幕及等待连接页`)**:
   - Large 6-digit monospace connection code.
   - High-contrast QR code.
   - Copy Share Link button + expiry countdown.
   - Cancel button.
3. **Viewer Join Confirmation (`观看请求确认`)**:
   - Modal/sheet showing viewer label (e.g., `Chrome on macOS`).
   - Clear warning: "Your screen will be shared directly over P2P."
   - **Accept & Share** / **Decline** buttons.
4. **Enter Code & Scan QR (`输入连接码及扫码页`)**:
   - 6-digit code input + Connect button.
   - Scan QR Code button (mobile) / paste link support.
5. **Connecting (`正在连接页`)**:
   - Current phase text (`Waiting for host confirmation...`, `Establishing P2P connection...`).
   - Cancel button.
   - Explicit P2P failure view if direct connection fails (no relay fallback).
6. **Sharing (`正在共享页`)**:
   - Live status indicator (`Sharing P2P`).
   - Compact metrics row: Resolution, FPS, Bitrate, RTT.
   - **Stop Sharing** button.
7. **Viewer (`屏幕观看页`)**:
   - Shared video surface occupies maximum viewport area.
   - Minimal auto-hiding or unobtrusive top bar: connection badge, stats toggle, fullscreen toggle, **Disconnect** button.
8. **Minimal Settings (`最简设置页`)**:
   - Signaling server URL (with default).
   - STUN server URL (STUN-only enforced).
   - Preferred resolution/FPS info (720p / 30fps) & P2P-only policy note.
