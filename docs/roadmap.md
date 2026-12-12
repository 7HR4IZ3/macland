# Roadmap

Rewritten after the design discussion (2026-12-10). Every item links back to [decisions.md](decisions.md).

## v1: what ships

**Mac-linked spatial desktop on iPhone, plus Home and Cinema.**

| Area | In v1 |
| --- | --- |
| Mac host | Capture (D20–D27), channels server (D28–D35), action router (D70–D77), window resize budget (D38, D76), QR pairing (D79), excluded apps + indicator (D27), **headset input mode** (D67) |
| Data | Flat node model, patches, styles, fonts and colours (D7–D19) |
| iOS client | 3DoF shell (D57), skybox environments (D53), world + user layers (D40), window manager (D42), faithful mode then basic spatial rules (D43), focus lens (D39) |
| Rendering | Thin Metal renderer, Cardboard SDK at ~1.3× (D47–D52), debug overlay (D55) |
| Input | Gaze + dwell (D58–D61), dock tools (D62), clickers / volume keys + recenter chord (D63, D69), Mac keyboard and gaze keyboard + dictation (D66), 6DoF opt-in (D57) |
| Standalone | **Home and Cinema** (D85–D86) |
| Quality bar | Performance targets (D81), thermal soak, testing strategy (D82) |

**Not in v1:** Android client (v1.1), Browser and Files (v1.x), passthrough (D54), hand pinch (D64), voice commands (D65), head gestures (D68), drag between apps (D78), WebRTC video path (D36), direct panel distortion (only if D48 needs it), community apps (D88), Dasher typing.

## Phase 0: spikes

Small and throwaway; each answers one question. Results update the docs and decisions.

| # | Spike | Question | Done when |
| --- | --- | --- | --- |
| S1 | **AX explorer** (`tools/ax-explorer`, run 2026-12-10: native, SwiftUI, Notes, Safari and Electron incl. Slack measured; Mail (needs an account), Chrome (not installed) and async after-action timing still to do) | What do apps expose, how fast, how reliable are notifications, what do styles cost? | `bench` (+ `--visible-only`, `--styles`, `--electron`) and `watch` results across Finder, Notes, Mail, Safari, System Settings, Chrome, Slack, VS Code; capture tuning checklist filled in |
| S2 | **Compose → Metal texture** (passed 2026-12-10 on the iPhone 11: zero-copy into `MTLTexture`, 60 fps with 12 panels redrawing every frame; results in [rendering.md](rendering.md#spike-s2-compose--metal-texture-on-the-iphone-11-2026-12-10), decisions D132–D133) | Fast enough on an iPhone 11 with redraw-on-change? | Several panels at 60 fps measured; else switch panel drawing to Skia/Skiko |
| S3 | **Cardboard SDK on iPhone 11** (passed 2026-12-11: SDK built from source without Protobuf, 60 fps at 1.0×/1.3×/1.6× with GPU to spare; text comfortable down to 0.9°; decisions D134–D136; [rendering.md](rendering.md#spike-s3-cardboard-sdk-stereo--text-on-the-iphone-11-2026-12-1011-passed)) | Stereo + distortion at 60 fps; is text sharp enough at ~1.3×? | Test scene with text panels; legibility numbers (D37) checked |
| S4 | **Transport** (run 2026-12-10, `tools/transport-bench`; results in [channels.md](channels.md#spike-s4-transport-latency-2026-12-10), decisions D130–D131; D81's < 20 ms still needs a rerun on a good 5 GHz link) | Framing + TLS over Network.framework: round trip on home Wi-Fi? | Action → ack and patch latency measured against D81 |
| S5 | **Window resize reflow** (done 2026-12-10, `tools/reflow-check`; results in [scene-layout.md](scene-layout.md#spike-s5-how-apps-reflow-when-resized-2026-12-10), decisions D127–D129; VS Code and Mail not installed/set up, Slack stood in for Electron) | Do apps reflow well when resized to the panel budget (D38)? | Finder, Notes, Mail, Safari, Slack, VS Code checked at ~600 pt wide |

## Phase 1: foundations

- `proto/` schemas (D14), generated with Wire (Kotlin) and swift-protobuf (Swift)
- Framing, chunking and the lane scheduler in Kotlin and Swift (D28–D29), with golden fixtures and decoder fuzzing (D82)
- **Mock host** replaying S1 dumps (D82)
- **Desktop simulator** skeleton: shared scene + input state machine in a JVM window (D82)
- ~~`LICENSE` (Apache-2.0, D83)~~ done, with the code skeleton (D97–D104) and golden fixtures v1.0

**Exit:** the desktop simulator shows panels from a recorded dump. **Reached 2026-12-10** with the synthetic `fixtures/ax/sample-notes.json` (in ax-explorer's format); real scrubbed S1 dumps drop into the same folder. Done: Kotlin and Swift framing with shared vectors, Kotlin model/session/dwell with tests, mock host with an end-to-end socket test, desktop simulator with scripted-dwell screenshots. Still open: TLS on the mock host (with the real host, Phase 2).

## Phase 2: Mac host core

- Capture: window list, per-app queues, notifications + after-action + background checks, stable IDs, diffing, pruning, virtualization (D20–D24, D10)
- Styles and colour sampling, pixel patches (D15–D16, D25)
- Channels server: TLS, lanes, tick, backpressure, resume, heartbeat (D28–D35)
- Action router with fallbacks, acks, resize budget, safety (D70–D77)
- Pairing, excluded apps, indicator, menu-bar UI (D79, D27)

**Exit:** the mock client opens a real window, gets snapshots and patches, and presses buttons in it. **Reached 2026-12-11** with Calculator: the desktop simulator rendered the live window and a scripted dwell on "7" pressed the real button (`macland-host serve` + `desktop-sim`; `macland-host probe` checks 7 × 6 = 42 headlessly). Done: capture (window list, per-app queues, notifications, after-action and background checks, stable IDs, diffs, pruning, visible-row virtualization), server (lanes, backpressure, snapshot/patch hold, heartbeat, Bonjour), action router (AX actions, value sets, window buttons, acks); text styles with session tables, sampled fills and pixel patches with blob requests (D15–D16, D19, D25), subtree re-reads on notifications and actions jumping ahead of reads (D22, D74); TLS with the pinned host certificate and QR pairing with signed device auth (D35, D79, P19); all added 2026-12-11; resume with replayed patches (D33, P20); **pixel mode** (D138, P21): window pixels on lane 6 as lossless PNG tiles, H.264 or JPEG, with the AX tree underneath, checked 1-1 against `screencapture` with `desktop-sim --compare`. Synthesized-event fallbacks and safety checks (D71–D72, D77); the panel budget and resizing to it, with frames saved to disk (D38, D76, D127–D128, D134, P22). The stale-app rule (D21). The menu bar app with the streaming indicator, one-click pause, pairing QR, paired devices and permissions (D27, D79; `host/App`). **Phase 2 complete on 2026-12-11.** Left for later: editing excluded apps and the keep-size list in the app, onboarding (Phase 3), signing and notarization.

## Phase 3: iOS flat client

- Connection, pairing, resume (D28–D35, D79); first-run screens and error states (D118–D126)
- Pixel mode on iOS (D138, P21): PNG tiles or VideoToolbox H.264 into Metal textures, keeping the display's P3 colours; the AX tree underneath for actions
- Second mode, the native rebuild: a macOS-look component set (light and dark), styles and font mapping, pixel patches for icons and custom views (D15–D19, D25, D137)
- Actions with prediction and rollback (D32)

**Exit / first demo:** use Finder and Notes from the phone as a 2D remote.

## Phase 4: iOS headset shell

- Metal renderer + Cardboard SDK, thermal step-down (D47–D52)
- Gaze, snapping, dwell, dock tools, built-in actions (D58–D62)
- World and user layers, window manager, focus lens (D39–D42); shell UI per [ui-design.md](ui-design.md) (D105–D117), matching the [kitchen sink](../design/kitchensink/)
- Gaze keyboard + dictation (D66); clickers, volume keys, recenter chord (D63, D69)
- **Headset input mode** on the host (D67)

**Exit:** operate Mac apps in the headset by gaze alone, and by Mac trackpad in headset input mode.

## Phase 5: spatial and standalone

- Basic spatial rules: toolbar ornaments, sidebar/inspector panels, modals, menus (D43)
- Electron / Chromium enablement for the rebuild mode (D26)
- **Home** and **Cinema** (D86)
- 6DoF opt-in with room layouts (D57, D41)
- Debug overlay (D55)

## Phase 6: v1 release

- Acceptance run against D81; 30-minute thermal soak
- Docs, demo video, case study
- Notarized host + Homebrew cask, TestFlight (D83)

## After v1

| Release | Items |
| --- | --- |
| **v1.1** | Android client (GLES from VRMac, ARCore, same shared core) |
| **v1.x** | Browser (semantic, D87), Files, hand pinch (D64), voice commands (D65), WebRTC video path (D36) |
| **Later** | Passthrough (D54), head gestures (D68), drag between apps (D78), community spatial apps (D88), Dasher typing, vision-based fallback for apps without a tree, agent hook, other hosts (Windows UI Automation, Linux AT-SPI) |

## Risks

| Risk | Mitigation |
| --- | --- |
| Compose can't render to textures fast enough on iOS | Retired by S2 (zero-copy, 60 fps). Remaining: the scene APIs are internal to Compose, so recheck on every Compose upgrade |
| ~~Text not sharp enough at ~10 px/degree~~ | Retired by S3: 1.3° body text is comfortable and 0.9° is the floor (D134); direct panel distortion not needed for v1 |
| AX reads too slow on big trees | Batching, notifications, visible-only reads, per-app queues (D20–D24) |
| Apps with poor or hidden trees | Enablement flags, pixel fallback (D25–D26) |
| Apps reflow badly when resized | S5 found Slack (and Xcode below ~600 pt) don't reflow; opt-out per app (D38, D128) |
| Dwell causing accidental actions | Safeguards, Pause tool, confirmations (D60, D62) |
| Motion sickness | 60 fps floor, no head-locked UI beyond the reticle, lazy-follow user layer (D40, D52) |
| iPhone 11 thermals | 3DoF camera-off default, thermal step-down, soak test (D52, D81) |
| iOS volume buttons need the camera | Clickers, ⌃⌥R, dock Recenter (D69) |
| Distribution costs | Build from source until the Apple Developer account (D83) |
