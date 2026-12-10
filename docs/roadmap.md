# Roadmap

## Phase 0: de-risking spikes

Each spike is small, throwaway, and answers one question.

| # | Spike | Question | Done when |
| --- | --- | --- | --- |
| S1 | **AX explorer** (Swift CLI, `tools/ax-explorer`) | What do real apps expose, and how fast can we read it? | JSON dumps + timings for Finder, Notes, Mail, Safari, System Settings, Chrome, Slack, VS Code |
| S2 | **Compose → texture on iOS** | Can Compose panels render into Metal textures fast enough on an iPhone 11? | Several panels at 60 fps with redraw-on-change, measured |
| S3 | **Cardboard SDK on iPhone 11** | Stereo + distortion with Metal (or GL fallback) at 60 fps? | HelloCardboard-style scene running in our own app shell |
| S4 | **Transport** | Tree diffs over WebSocket: end-to-end latency on home Wi-Fi? | Measured round trip for action → patch |

## Phase 1: Mac host core

- AX reader, normalizer, ID + diff engine, action router
- WebSocket server, Bonjour, QR pairing
- Menu-bar UI: permissions, paired devices, excluded apps

**Exit:** a test client can subscribe to a window and press buttons in it.

## Phase 2: flat phone client (no VR)

- Compose renderer for faithful mode
- Actions back to the host, text input

**Exit / first demo:** use Finder and Notes from the phone as a 2D remote.

## Phase 3: headset shell on iOS

- Stereo renderer + Cardboard SDK, 3DoF head tracking
- Gaze reticle with element snapping, dwell, viewer button
- Launcher, panel placement, focus mode

**Exit:** operate Mac apps in the headset by gaze alone.

## Phase 4: coverage

- Pixel patches and icon cache
- Electron / Chromium enablement
- Whole-window pixel fallback

## Phase 5: spatial

- ARKit 6DoF, room anchors
- Passthrough blend (deferred from v1, D54)
- Hand pinch
- Spatial mode: toolbars as ornaments, menu bar as gaze menu, split panels
- First per-app adapters

## Phase 6: Android client

- GLES renderer (reuse VRMac), ARCore, MediaPipe, on the same shared core

## Phase 7: beyond

- Voice commands, Mac keyboard / trackpad forwarding, notifications
- Vision-based fallback for apps without a tree; OCR
- Video channel, USB mode, reprojection
- Agent hook, spatial app SDK

## Risks

| Risk | Mitigation |
| --- | --- |
| Compose can't render to textures fast enough on iOS | Spike S2 first; Skia/Skiko fallback |
| AX reads too slow on big trees | Batching, notifications, visible-only reads, per-app workers |
| Apps with poor or hidden trees | Enablement flags, pixel mode, vision-based fallback |
| Motion sickness | 60 fps floor, no head-locked content, comfort settings, reprojection for video |
| iPhone 11 thermals | Camera-off 3DoF mode, lower tracking rates, measure early |
| Distribution | Host via notarized GitHub releases + Homebrew cask; iOS via TestFlight (needs paid Apple developer account) |
