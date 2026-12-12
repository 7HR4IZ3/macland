# MACLand: agent context

Read this first. It's the hand-off from the planning session that created this repo.

## What this is

An open-source, visionOS-inspired spatial OS for phones in Cardboard-style VR viewers, with a Mac as the host.

- **Client (phone in a viewer):** head-gaze reticle and dwell-to-select as the primary input, dock tools, optional clickers/volume keys, and a Mac "headset input mode" (Mac trackpad and keyboard drive the headset). Panels in a world layer, dock/keyboard/notifications in a follow-you user layer. Skybox environments in v1; passthrough and hand pinch later. iOS first, Android after.
- **Host (Mac):** reads each app's **macOS accessibility (AX) tree** (the same structure VoiceOver and computer-use agents use) and streams it as structured UI. The client **rebuilds every window as native spatial UI** and sends interactions back as AX actions. Pixels (ScreenCaptureKit) are only a fallback for regions with no structure. This "semantic streaming" idea is the project's core differentiator: sharp text on low-res phones, tiny bandwidth, gaze that snaps to real controls, Mac apps re-laid-out for space.

Full design: `docs/vision.md`, `docs/architecture.md`, `docs/semantic-streaming.md`, `docs/roadmap.md`, `docs/decisions.md`.

## Decisions the owner has made

- Clients target **iOS and Android**. Test device: **iPhone 11**. Host/dev machine: **MacBook Air M1**.
- **Kotlin Multiplatform + Compose Multiplatform** for clients, native code where needed. Go fully native per platform only if Kotlin proves too limiting.
- **Semantic streaming** from the AX tree, not just window video.
- **Open source**, public repo `7HR4IZ3/macland`.

All earlier proposals (Swift host, Apache-2.0, protobuf, transport, iOS first, distribution) are now decided; see `docs/decisions.md`.

## Architecture in one paragraph

Shared Kotlin owns all logic (protocol, scene graph, window manager, dwell/input state machine, pairing). Each frame it emits a scene list that thin native renderers draw (Metal on iOS, OpenGL ES on Android), with the Cardboard SDK for lens distortion. Streamed UI is rendered by Compose into panel textures. On iOS, Compose draws straight into the renderer's Metal textures through Skia's Metal backend, with no copy (spike S2 passed: 60 fps with 12 panels redrawing every frame on the iPhone 11). Android renders Compose into GL textures. The Mac host is Swift (AX API, ScreenCaptureKit, CGEvent).

## Prior work by the owner to reuse

- **VRMac:** macOS → Android spatial desktop (Swift, ScreenCaptureKit, WebRTC, Kotlin, OpenGL ES, ARCore). Reuse its capture/WebRTC pipeline and GLES renderer.
- **MACLand (earlier prototype):** visionOS-style shell on iPhone + Cardboard.
- **Transferly:** QR pairing pattern.

## Current status

- **Phase 1 foundations: done (exit reached).** `client/shared-core`: framing, chunking, lane scheduler, snapshot deflate (JVM), window model, client session (handshake, subscriptions, heartbeat, prediction + rollback), view trees, dwell state machine; 25 JVM tests. `client/mock-host`: replays `fixtures/ax/*.json` (ax-explorer format) over real framing, applies actions, 30 Hz patches, Clock window; end-to-end socket test. `client/desktop-sim`: glass panels via `shared-ui` (`dev.macland.ui.panel`), mouse-as-head dwell, `--screenshot`/`--dwell-at` for headless checks. `host/Sources/MLProtocol/Framing.swift`: the same framing in Swift; `fixtures/frames/v1.txt` keeps both byte-identical. Run notes in `client/README.md`.
- `docs/`: design docs, done. `design/kitchensink/`: three.js kitchen sink of every shell component (reference for Phase 4); `design/README.md` links the mockups.
- `proto/`: v1 wire protocol schemas. `tools/proto-check/check.py` compiles them and checks `fixtures/golden/v1.0/`.
- **Skeleton (D97–D104):**
  - `client/` (Gradle 9.9.3, Kotlin 2.5.0, Compose MP 1.13.0, Wire 7.2.2): `shared-core` (Wire codegen from `proto/`, platform interfaces in `platform/Ports.kt`, `MacLandCore` entry point, scene list types), `shared-ui` (Compose; exports iOS framework `MACLandShared`), `desktop-sim`, `mock-host`. **All of it builds in CI**: JVM tests pass, and the iOS framework (`linkDebugFrameworkIosSimulatorArm64`) links on the macOS runner. `ios/` is the iOS app (xcodegen `project.yml`; for now it runs the S2 bench); `android/` is a README placeholder.
  - `host/` Swift package (MLProtocol with the swift-protobuf plugin via the `Sources/MLProtocol/Proto` symlink to `proto/`, MLCapture, MLRouter, MLServer, MLInput, MLHostCore, tests). **Builds and tests pass in CI on macOS** (swift-protobuf 1.43; needs `protoc`, e.g. `brew install protobuf`). `App/` is the menu bar app (xcodegen); `TestApp/` is a README placeholder.
  - `LICENSE` (Apache-2.0), `fixtures/`, `.github/workflows/ci.yml` (proto, shared, host, ios jobs).
- `tools/ax-explorer/`: Swift CLI for spike S1 (`list`, `dump`, `bench`, `watch`; `--styles` measures the cost of reading fonts and colours). **Compiles in CI on macOS** and builds cleanly locally. First real run on 2026-12-10 (M1 Air, macOS 27): results are in `docs/semantic-streaming.md` (App coverage, Performance targets). A second run the same day covered Notes, Safari and Slack. Still unmeasured: Mail (no account set up), Chrome (not installed), and after-action timing for asynchronous apps. Windows on other Spaces are invisible to `AXWindows`.

## Design discussion (complete)

The owner is going through the system part by part, in this order, deciding each one: 1. data model, 2. capture, 3. sync and action channels, 4. scene and layout, 5. rendering, 6. sensors and interaction, 7. action router, 8. cross-cutting (pairing, security, performance targets, testing). Decisions go in `docs/decisions.md` and each part gets its own doc.

- **1. Data model: decided** → `docs/data-model.md` (D7–D19). Light and low-bandwidth: flat node table, field-level patches on a ~30 Hz tick, per-window level of detail, protobuf, fonts and colours in v1 via session style tables.
- **2. Capture: decided** → `docs/capture.md` (D20–D27). Window list from the window server, AX only for full-detail windows, per-app queues with short timeouts, notifications + after-action checks + slow background check, two-step stable IDs, low-res pixel stream for colours and patches.
- **3. Sync and action channels: decided** → `docs/channels.md` (D28–D36). TLS over TCP with own framing (native sockets, shared Kotlin framing), six priority lanes with 16 KB chunks, latest-state-wins backpressure, instant actions with prediction and rollback, resume tokens, pinned certificates, WebRTC for video later.
- **4. Scene and layout: decided** → `docs/scene-layout.md` (D37–D46). Legibility drives layout (~10 px/degree on iPhone 11): host resizes Mac windows so apps reflow, spatial split, focus lens. **Two kinds of space:** world layer (windows, launcher) stays put; user layer (dock, keyboard, notifications, control center) follows the user with lazy follow; only the reticle is head-locked.
- **5. Rendering: decided** → `docs/rendering.md` (D47–D55). Thin Metal/GLES renderers, panels redrawn only on change, Cardboard SDK at ~1.3× eye resolution (direct panel distortion as upgrade), pre-blurred skybox glass, thermal step-down that never drops frame rate. **v1 is skybox-only; passthrough comes later.**
- **6. Sensors and interaction: decided** → `docs/interaction.md` (D56–D69). **Gaze + dwell is the primary input**; no Cardboard viewer button. Built-in actions (double-dwell to open, edge scroll, grab bars) plus dock tools (Select, Scroll, Move, Menu, Keyboard, Pause, More). Optional clickers/volume keys; **volume up+down = recenter**. **Headset input mode:** the Mac host locks the mouse and the Mac trackpad/keyboard control the headset. Pinch, voice and head gestures later.
- **7. Action router: decided** → `docs/action-router.md` (D70–D78). Resolve via ID map (`target_gone` rather than guess), AX actions first with synthesized events as last resort on visible elements only, minimal Mac focus changes, per-app queues, immediate acks, window frames saved to disk and restored, rate limits and destructive-action checks.
- **8. Cross-cutting: decided** → `docs/cross-cutting.md` (D79–D84). QR pairing with pinned certs and hardware keys, local-network-only security, performance targets as acceptance criteria, testing strategy (mock host/client, desktop simulator), Apache-2.0, iOS 17 / Android 10 / macOS 14 minimums.
- **Standalone mode: decided** → `docs/standalone.md` (D85–D90). One OS with window sources (Mac, built-in apps, web); **v1 = Mac-linked + Home + Cinema**; semantic browser and Files in v1.x.
- **Design complete.** `docs/roadmap.md` is rewritten around all decisions: v1 scope, spikes S1–S5, phases 1–6, after-v1.

## Detail design (in progress)

Smaller design areas, decided just before the phase that needs them:

- **Protocol details and versioning: decided** → `docs/protocol.md` + real schemas in `proto/macland/v1/*.proto` (D91–D96). They compile with protoc; measured sizes match the estimates.
- **Code structure: decided** → `docs/code-structure.md` (D97–D104). Monorepo; two Kotlin modules (`shared-core`, `shared-ui`); native services behind Kotlin interfaces; native-owned frame loop; Swift package host with serial AX queues; build-time codegen; `dev.macland` namespace; CI jobs. **Skeleton created** (see Current status).
- **UI design: decided** → `docs/ui-design.md` (D105–D117). Liquid glass, minimal text, hover never solid white + reticle halo, reticle glyph per mode (move, resize, I-beam, scroll, menu, pause) and a context menu for the Menu tool, window controls (close/minimize/move/resize), windows never overlap (free-slot rule), moving keeps the grab point, launcher, dock with running apps, Control Center, keyboard layout (windows rise ~10°), notifications, three environments. **Reference implementation (kitchen sink):** `design/kitchensink/index.html` (three.js; hosted at https://claude.ai/artifact/8TRdqWmLp6MB7rc5wtCC74). Mockups: https://claude.ai/artifact/DFHpuoXyGtGMdg52xW94Q1.
- **First-run setup and error states: decided** → `docs/first-run-and-errors.md` (D118–D126). In-hand setup (welcome, Mac app, QR pairing, viewer QR) then in-headset (insert, recenter, skippable tutorial); just-in-time permissions; errors by scope with timing rules (<1 s nothing, 1–3 s subtle, >3 s explicit), freeze-and-dim, Wake-on-LAN, Retry / Go to Home after 15 s. `Welcome` gained `host_name` and `wake_macs`.
- Later: Mac multi-display/Spaces/full-screen, audio, accessibility and languages, contributor setup.

## Next steps, in order

1. S1 (`tools/ax-explorer`) and S5 (`tools/reflow-check`) are done on the dev Mac: results in `docs/semantic-streaming.md`, `docs/capture.md` and `docs/scene-layout.md`. Small S1 gaps: Mail (needs an account), Chrome, async after-action timing. Do **not** commit raw dumps or screenshots: they contain personal content (`ax-dumps/` is git-ignored).
2. Spike S4 ran on 2026-12-10 (`tools/transport-bench`, results in `docs/channels.md`): the lane scheduler alone doesn't bound action latency, so decisions D130–D131 (receiver credit, rate-scaled chunks) await the owner. The home Wi-Fi was too poor (2.4 GHz, −73 dBm) to validate D81's < 20 ms; rerun on 5 GHz. Building the host locally needs `protoc` (`brew install protobuf`).
3. Spike S2 passed on 2026-12-10 (`client/ios` + `shared-ui` iosMain `MetalPanels.kt`; results in `docs/rendering.md`): decisions D132–D133. S3 (Cardboard SDK + text sharpness) passed on 2026-12-11 (results in `docs/rendering.md`): 60 fps stereo, text comfortable down to 0.9°, unreadable at 0.7°; decisions D134–D136: 0.9° text floor, 1.3× eye images, wide viewer profile when the QR is skipped, each with a user setting (Text size, Display quality, Viewer). The panel budget field in `Hello` is planned for Phase 2 (`docs/protocol.md`). A long cool-phone soak moves to Phase 4. Build with `./Vendor/fetch-cardboard.sh` before `xcodegen generate`. Build the iOS app with `cd client/ios && xcodegen generate`, then Xcode or `xcodebuild`; the free developer profile allows 3 apps on the phone.
4. **Phase 2 (Mac host core) exit reached on 2026-12-11:** `host/` capture (MLCapture), server (MLServer, TLS 1.3 with QR pairing), router (MLRouter) and HostCore; `macland-host serve` + `desktop-sim` operate the real Calculator (run notes in `host/README.md`, findings in `docs/capture.md` "Phase 2 implementation"). D137: faithful mode aims at a 1-1 look (macOS-look components, real fonts/colours, icons as pixel patches). P18 (action timeout acks `ok`) awaits the owner. Text styles (D15, D19), sampled fills and icon/image pixel patches with blob requests (D16, D25) are done on the host; the client doesn't draw them yet (Phase 3, macOS-look component set). Subtree re-reads on notifications (D22) and actions jumping ahead of reads (D74) are done too, and so are TLS and QR pairing with signed device auth (P19 awaits the owner; `serve --pair`, `desktop-sim --pair LINK`, `desktop-sim --mock` for the mock host), and resume with replayed patches (P20 awaits the owner; `desktop-sim --drop-at 4000:4000` checks it). **Pixel mode (D138, owner's choice on 2026-12-11; P21 awaits the owner):** each window is its real pixels on lane 6 (lossless PNG tiles by default, H.264 or JPEG) with the AX tree underneath for gaze and actions; the native rebuild (D137) is the second mode (`desktop-sim --rebuild`). Checked with `desktop-sim --compare` against `screencapture`: Finder and Google Drive match exactly except macOS's "being shared" indicator over the traffic lights. Synthesized-event fallbacks and safety checks (D71–D72, D77) are done too. So are the panel budget and resizing to it, with frames saved to disk and restored (D76, P22 awaits the owner; `desktop-sim --budget 600x400`). So is the stale-app rule (D21), and the menu bar app (`host/App`, xcodegen; streaming indicator, pause, pairing QR, devices, permissions). **Phase 2 is complete** (2026-12-11). Next: Phase 3 (iOS flat client: pixel mode on iOS, pairing and first-run screens).
5. Without a Mac: more shared-core work (scene/window manager from the kitchen sink, D109–D110) and iOS snapshot inflate via the Compression framework.

## CI

`.github/workflows/ci.yml`: `proto` and `shared` on Linux, `host` and `ios` on macOS. All green as of the skeleton commit. The host job takes ~7–8 minutes (swift-protobuf builds from source).

## Conventions

- Keep the docs current: when a spike answers a question, update the relevant doc and `docs/decisions.md`.
- Small, focused commits with descriptive messages. Commit to `main` until there's a reason for branches.
- Prefer zero or few dependencies in spikes.
