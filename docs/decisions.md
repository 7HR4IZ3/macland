# Decisions

## Decided

| # | Decision |
| --- | --- |
| D1 | **Host is macOS, clients are phones in Cardboard-style viewers.** |
| D2 | **Clients target both iOS and Android.** First test device: iPhone 11. Dev/host machine: MacBook Air M1. |
| D3 | **Kotlin Multiplatform + Compose Multiplatform for the clients, with native parts where needed.** Go fully native per platform only if Kotlin proves too limiting. |
| D4 | **Semantic streaming:** rebuild Mac windows from the accessibility tree rather than only streaming window video. Pixels are a fallback. |
| D5 | **Open source.** |
| D6 | **Project name: MACLand** (repo `macland`), public. |

### Data model ([data-model.md](data-model.md)), decided 2026-12-09

Goal: light, fast, low bandwidth.

| # | Decision |
| --- | --- |
| D7 | **Flat node table** per window; snapshots in tree pre-order with child counts (parents implied); patches use explicit parent + index; per-window revision numbers with resync on mismatch. |
| D8 | **Compact fields:** host-assigned uint32 IDs (session-scoped, never reused), 1-byte component kinds, bitfields for flags, bitmask for actions. |
| D9 | **Per-window level of detail** (`off` / `summary` / `full`) driven by what's in view. |
| D10 | **Host-side pruning** (collapse empty wrapper groups, drop hidden/offscreen) and **list virtualization** (visible rows + total count, ranges on demand). |
| D11 | **Field-level patches on a ~30 Hz tick**, last value wins; changes caused by the user's own action are sent immediately. |
| D12 | **Frames relative to the parent**, plus scroll offsets and content size on scroll containers. |
| D13 | **Text deltas**, lazy loading of long text (visible range), **content-addressed icons/images** on a low-priority stream. |
| D14 | **Protobuf** (Wire for the KMP client, swift-protobuf for the Mac host); **compress snapshots only**. |
| D15 | **Fonts and colours in v1.** Text styles from `AXAttributedStringForRange`, normalized on the host, sent once via session **font and style tables**; nodes reference a style ID. |
| D16 | **Non-text colours sampled from low-resolution window captures**, on layout change only; accent colour and appearance sent once. |
| D17 | **Font mapping on the client** (system → system, common families → open-licence lookalikes, else generic class); no font files sent. |
| D18 | **Faithful and Spatial colour modes** per window, both with automatic contrast correction and a minimum text size. |
| D19 | **Styles load after structure**, only for full-detail panels, cached until text changes. `ax-explorer --styles` measures the cost. |

### Capture ([capture.md](capture.md)), decided 2026-12-10

| # | Decision |
| --- | --- |
| D20 | **Window list from the window server** for every window (summary level); **AX reads only for full-detail windows.** |
| D21 | **One serial queue per app**, live AX timeout ≈ 250 ms (tune); apps that keep timing out go stale and fall back to pixels; read priority focused → gazed → visible. |
| D22 | **Updates from AX notifications** (subtree re-reads), plus **after-action checks** (≈ 50 / 150 / 500 ms) and a **slow background check** (≈ 1 Hz, tune). |
| D23 | **Two-step ID matching:** same `AXUIElementRef` first, then keyed match (parent, kind, identifier/label, sibling position). |
| D24 | **Field-level diffs**, child-list diffs with a minimal-move (LIS) pass, text edits for text areas. |
| D25 | **One low-res capture stream per full-detail window** (≈ 1–2 fps) for colour sampling and content-hashed pixel patches (JPEG/PNG). |
| D26 | **Electron enabled automatically** (`AXManualAccessibility`), **Chromium opt-in** (`AXEnhancedUserInterface`), pixels for the rest. |
| D27 | **Excluded-apps list** (password managers and banking by default), secure fields never read, **streaming indicator** with pause on the Mac. |

### Sync and action channels ([channels.md](channels.md)), decided 2026-12-10

| # | Decision |
| --- | --- |
| D28 | **TLS 1.3 over TCP with our own length-prefixed framing.** Native sockets per platform (Network.framework on iOS and Mac, Java sockets on Android); framing, chunking and scheduling in shared Kotlin. Replaces proposal P4. |
| D29 | **Six priority lanes** (actions, acks and local input, control, patches, snapshots, blobs); large messages split into ≤ 16 KB interleaved chunks. Lane 1 also carries headset input mode events (D67). |
| D30 | **Host holds and merges a window's patches while its snapshot is in flight;** client acks the latest revision per window. |
| D31 | **Latest state wins under backpressure:** lower tick rate for lagging windows, off-screen blobs dropped. |
| D32 | **Instant actions:** local prediction, acks, reconciliation with rollback (~500 ms), typing rebased on incoming edits, `target_gone` instead of acting on a different element. |
| D33 | **Resume tokens** plus a ring buffer of recent patches per window; snapshot only when the gap isn't covered. |
| D34 | **Ping every 1 s** for RTT and clock offset; "reconnecting" state after 3 s without a reply. |
| D35 | **Bonjour discovery** (`_macland._tcp`), QR fallback; **TLS 1.3 with the host certificate pinned at QR pairing.** |
| D36 | **Video on a separate WebRTC path**, added after the semantic path works. |

### Scene and layout ([scene-layout.md](scene-layout.md)), decided 2026-12-10

| # | Decision |
| --- | --- |
| D37 | **Layout in degrees and metres:** body text ≥ ~1.3°, targets ≥ ~3°, panels at ~1.3 m, modals 0.2 m closer (validate on device). |
| D38 | **The host resizes Mac windows to a panel budget** (~600 pt wide at readable scale) so apps reflow natively; restored on disconnect; opt-out per app. |
| D39 | **Focus lens** (2×) for dense content and pixel regions (opened from the Lens tool or pinch-spread, see D62). |
| D40 | **Two kinds of space:** a **world layer** (app windows, native app panels, launcher) that stays put, and a **user layer** (dock, pop-up keyboard, notifications, control center) that follows the user with **lazy follow** (position follows, heading eases after ~25–30° / 0.5 s, height fixed to the horizon, frozen while gazed). Only the reticle and dwell ring are rigidly head-locked. |
| D41 | **World layer placement:** cylinder around the user in 3DoF; room anchors with saved layouts in 6DoF. |
| D42 | **Window manager** with separate gaze focus and Mac focus; layouts remembered per room and app. |
| D43 | **Spatial rules engine** with per-app adapters; **faithful mode first** (confirms P5). |
| D44 | **Gaze hover lift**; depth only for meaning. |
| D45 | **4–6 full-detail panels** on the iPhone 11; texture resolution follows apparent size. |
| D46 | **Focus lens opens** from the dock's Lens tool or pinch-spread *(amended by D62; originally a 1 s dwell-hold)*; closes when you look away. |

### Rendering ([rendering.md](rendering.md)), decided 2026-12-10

| # | Decision |
| --- | --- |
| D47 | **Thin native renderers** (Metal / GLES 3) draw the scene list from shared Kotlin; panel contents redraw only when changed, with **two textures per panel**. |
| D48 | **Cardboard SDK distortion with eye images at ~1.3×** to start; **direct panel distortion** (single resample) is the upgrade if text is soft. |
| D49 | **Panel textures at apparent size, with mipmaps.** |
| D50 | **Frosted glass from a pre-blurred skybox.** |
| D51 | **Latest head pose** just before drawing, **own render thread**, **zero-copy** video and image textures. |
| D52 | **Thermal step-down:** resolution → redraw rate → full-detail panels → camera features; never the frame rate. |
| D53 | **v1 environments: simple skyboxes** with a floor hint. |
| D54 | **Passthrough deferred to a later phase** (mono at infinity, optional, paused first when hot). |
| D55 | **Debug overlay** toggled from control center. |

### Sensors and interaction ([interaction.md](interaction.md)), decided 2026-12-10

v1: D56–D63, D66, D67, D69. Later: D64, D65, D68.

| # | Decision |
| --- | --- |
| D56 | **One input state machine in shared Kotlin**: every input normalized into hover, select, context, scroll, drag, text and system events. |
| D57 | **3DoF by default** (Cardboard head tracker); **6DoF opt-in** (ARKit/ARCore). |
| D58 | **One Euro smoothing**; the reticle sits on the surface it hits. |
| D59 | **Snapping within ~1.5°** with hysteresis; nothing snaps on plain text. |
| D60 | **Dwell is the primary input:** interactive elements only, adaptive timing (~500 ms dock, ~600–800 ms content, ~1.2 s + confirm destructive), grace period, cooldown; modes Dwell / Click / Both. |
| D61 | **Built-in actions:** double-dwell to open, edge-zone scrolling, grab bars, corner resize, slider adjust mode. |
| D62 | **Dock tools:** Select, Scroll (joystick), Move, Menu, Keyboard, Pause, and More (Lens, Back, Recenter, Double-click); one-shot or sticky; per-tool reticle; 10 s timeout. |
| D63 | **No Cardboard viewer button.** Optional physical click: Bluetooth clicker/gamepad (both), volume keys (Android; iOS only while the camera runs). |
| D64 | *Later:* hand pinch (opt-in). |
| D65 | *Later:* push-to-talk voice commands using AX labels. |
| D66 | **Text input:** Mac keyboard (native via Mac focus) → dictation → gaze keyboard with predictions; Dasher later. |
| D67 | **Headset input mode on the Mac:** the host locks and hides the cursor and captures mouse/trackpad with an event tap; a cursor moves across panels in the headset (click = select, right-click = menu, two-finger scroll, click-drag = move, pinch = lens); dwell suspended while it's in use; typing passes through to the focused Mac app; ⌃⌥ shortcuts for VR actions; exit by hotkey or holding Esc 1 s. |
| D68 | *Later:* nod/shake in confirmation dialogs only. |
| D69 | **Volume up + down together = recenter** (detected on release, ~150 ms window); single press = click. On iOS only while the camera runs; otherwise ⌃⌥R, the dock, or a gamepad. |

**Amended by this part:** D46 (the focus lens opens from the Lens tool or pinch-spread, not a 1 s dwell-hold); D40 (control center opens by looking up; no viewer-button long-press).

### Action router ([action-router.md](action-router.md)), decided 2026-12-10

| # | Decision |
| --- | --- |
| D70 | **Resolve targets through the ID map**, re-match stale references, reply `target_gone` rather than guess. |
| D71 | **AX actions first**, with the fallback order in action-router.md; synthesized events last. |
| D72 | **Synthesized events only on visible, unobstructed elements** (raise first); restore the cursor; tag our own events; log every fallback. |
| D73 | **Minimal Mac focus changes:** presses don't activate the app; only text focus and fallbacks do. |
| D74 | **Actions share each app's queue**, in order, ahead of background reads. |
| D75 | **Immediate acks** with the error mapping (`ok`, `busy`, `target_gone`, `error(reason)`). |
| D76 | **Original window frames saved to disk** and restored (leaving full detail, disconnect, quit, next launch after a crash). |
| D77 | **Safety:** ~20 actions/s per app, excluded apps, keystrokes only for secure fields, second check on destructive labels. |
| D78 | *Later:* drag between apps. |

### Cross-cutting ([cross-cutting.md](cross-cutting.md)), decided 2026-12-10

| # | Decision |
| --- | --- |
| D79 | **QR pairing** with pinned host certificate, one-time secret (~2 min) and hardware-backed device keys; mutual key checks afterwards; revoke from the Mac; 6-digit code fallback. |
| D80 | **Security and privacy:** local network only, streamed content displayed only, no telemetry, on-device speech. |
| D81 | **Performance targets** table in cross-cutting.md is the v1 acceptance criteria. |
| D82 | **Testing:** mock host and client, JVM unit tests, golden protocol fixtures + decoder fuzzing, SwiftUI test app run locally, screenshot tests, device thermal soak, desktop simulator. |
| D83 | **Confirms P1, P2, P6, P7:** iOS first, Swift host, **Apache-2.0**, notarized releases + Homebrew / TestFlight / APKs. |
| D84 | **Minimums iOS 17, Android 10 (API 29), macOS 14**; names MACLand / MACLand Host. *(v1 scope amended by D86: Mac-linked plus Home and Cinema.)* |

### Standalone mode ([standalone.md](standalone.md)), decided 2026-12-10

| # | Decision |
| --- | --- |
| D85 | **One OS with window sources** (Mac host, built-in apps, web); built-in apps use the same node model, so standalone isn't a separate mode and Mac windows join the same space. |
| D86 | **Built-in apps:** Home and **Cinema in v1**; Browser and Files in v1.x; small utilities later. *(Amends D84: v1 is Mac-linked plus Home and Cinema.)* |
| D87 | **Semantic browser** (v1.x): hidden WebView, extracted page tree, native rendering, pixel fallback. |
| D88 | *Later:* community spatial apps (HTML/JS with a manifest). |
| D89 | **Interruptions** (calls, alerts) handled with a "take off the viewer" state; phone notifications mirrored on Android only. |
| D90 | **Stated plainly:** MACLand can't run other installed phone apps in the headset on either platform. |

## Detail design

### Protocol details and versioning ([protocol.md](protocol.md), [`proto/`](../proto/README.md)), decided 2026-12-10

| # | Decision |
| --- | --- |
| D91 | **Kind list** (structure, text, controls, input, collections, navigation, `OPAQUE`) plus `variant` and `level`; unknown kinds fall back to `GROUP` / `OPAQUE`. |
| D92 | **Flag layout:** common flags in the low bits; `DISABLED` instead of "enabled". |
| D93 | **Action bitmask** as listed, plus `custom_actions` strings. |
| D94 | **Window ID = `CGWindowID`.** |
| D95 | **Message set** per lane, including `HostState` for error screens and `Patch.acked_seqs` for exact reconciliation. |
| D96 | **Versioning:** `major.minor`, minor only adds, host supports current + previous major, features by capability, explicit "update needed" screens, golden fixtures in CI. |

### Code structure ([code-structure.md](code-structure.md)), decided 2026-12-10

| # | Decision |
| --- | --- |
| D97 | **Monorepo layout:** `proto/`, `fixtures/`, `client/` (Gradle KMP), `host/` (Swift package + app), `tools/`, `docs/`. |
| D98 | **Two Kotlin modules:** `shared-core` (no Compose; packages protocol, session, model, scene, input, platform) and `shared-ui` (Compose; exports the single iOS framework). |
| D99 | **Native services behind Kotlin interfaces** implemented in Swift / Android Kotlin and passed in at startup; `expect`/`actual` only for tiny utilities. |
| D100 | **Native code owns the frame loop;** shared logic on one thread; a read-only scene list handed to the renderer. |
| D101 | **Host = Swift package + Xcode app project;** serial queues for AX calls, actors only at non-blocking edges. |
| D102 | **Code generated at build time** (Wire; swift-protobuf SwiftPM plugin), never committed. |
| D103 | **Namespace `dev.macland`** for packages and bundle IDs; Swift protocol types prefixed `ML`. |
| D104 | **CI jobs:** proto, shared (Linux); host, ios (macOS). AX integration tests local. |

### UI design ([ui-design.md](ui-design.md)), decided 2026-12-10

| # | Decision |
| --- | --- |
| D105 | **Liquid glass style:** translucent navy glass with light rim and top highlight over the environment; white content, one accent `#9CC2FF`, amber Pause, coral destructive; Inter. |
| D106 | **Minimal text:** shell controls are icons only; text only where it is content or a value; launcher names appear on gaze. |
| D107 | **Hover never solid white;** the reticle has a dark halo so the dwell ring is readable on any background. |
| D108 | **Window controls row** under each window: close, minimize, move bar, resize (corner). No title bars. |
| D109 | **No overlap by default:** windows open, restore and are summoned into the nearest free slot on the cylinder (angular extent + 3° gap). |
| D110 | **Moving keeps the grab point:** the grabbed part stays under the reticle; the held window draws in front; dropped on another window, it slides to a free slot. |
| D111 | **Launcher** opens where you look (world layer), fades windows to ~10%, round icons with names on gaze; apps open where the launcher was. |
| D112 | **Dock:** tool strip + launcher button, running apps with open/minimized dots, Control Center button. |
| D113 | **Control Center** (user layer, 0.95 m): Mac connection, headset input, recenter, input mode, dwell speed, environments, battery; windows dim to ~30%. |
| D114 | **Gaze keyboard layout:** preview + three predictions, 64×56 px keys; windows rise ~10° and the dock drops while it's open. |
| D115 | **Notifications:** top-centre capsule, fades after ~10 s unless gazed; dwell opens. |
| D116 | **Environments in v1:** night lake (default), dusk, day; Cinema dims the environment to ~30%. |
| D117 | **Reticle shows the mode:** glyph in place of the dot (move, resize, I-beam, scroll direction, menu, amber pause); blue while holding; plain dot over the dock. Menu tool opens a glass context menu beside the target. |

### First-run setup and error states ([first-run-and-errors.md](first-run-and-errors.md)), decided 2026-12-10

| # | Decision |
| --- | --- |
| D118 | **First run:** in hand: Welcome (with a "No Mac? Try Home and Cinema" path) → get the Mac app → pair by QR (6-digit fallback) → viewer QR or skip. In the headset: insert phone → recenter → ~1-minute skippable tutorial (dwell, dock tool, move a window; replayable) → Home. |
| D119 | **Mac permissions just in time:** Accessibility required at first run; Screen Recording optional (placeholders without it); Input Monitoring on first use of headset input mode. Self-ticking checklist. |
| D120 | **Phone permissions explained first:** a short screen before the Local Network and Camera prompts; denied → how to enable, with a Settings link. |
| D121 | **Error timing:** under 1 s nothing; 1–3 s a subtle sign; over 3 s an explicit message. |
| D122 | **Never lose your place:** affected windows freeze on their last frame and dim; one dwellable action per message; short plain text; no error codes. |
| D123 | **Errors shown by scope:** window → dimmed window with badge; Mac → top banner, windows dimmed; connection → reconnect ring, then a Retry / Go to Home card; phone → banners only when it matters; failed action → reticle shake and rollback. |
| D124 | **Wake Mac** via Wake-on-LAN (addresses in `Welcome.wake_macs`); a locked Mac can't be unlocked from the headset. |
| D125 | **Reconnect:** invisible under 1 s, ring at 1–3 s, text at 3–15 s, Retry / Go to Home card after 15 s; windows undim in place. |
| D126 | **Phone conditions:** heat steps down silently and warns only at critical; battery banners at 15% and 5%; recenter hint on drift. |
| D127 | **Resize to `max(budget, the app's minimum)`, then accept what the window reports** (refines D38). From spike S5. |
| D128 | **Default the resize opt-out (D38) to on for apps that don't reflow**, starting with Slack; ship a small built-in list, and let the user change it per app. From spike S5. |
| D129 | **Treat a toolbar's "more toolbar items" button as a menu source.** When a window is narrowed, read the overflow menu's items and stream them as the overflowed controls. From spike S5. |
| D130 | **Receiver-confirmed credit for the bulk lanes (4–5):** the client confirms received chunk bytes on the control lane; the host keeps unconfirmed bulk bytes ≤ a window of measured delivery rate × (min RTT + ~20 ms), floor one chunk. Lanes 0–3 are never held back. (Refines D29/D31.) From spike S4. |
| D131 | **Chunk size follows the link:** ≤ ~5 ms of airtime at the measured rate, between 1 KB and 16 KB (refines D29's fixed ≤ 16 KB). From spike S4. |
| D132 | **Panels on iOS draw straight into the renderer's `MTLTexture`:** one Skia `DirectContext` on the renderer's device and queue; each panel is an offscreen Compose scene whose two textures (D47) are wrapped as Skia render targets. No offscreen copy; the Skia-without-Compose fallback is dropped. (Settles D47 on iOS.) From spike S2. |
| D133 | **Cap panel redraw time per frame** (start at ~6 ms): once the cap is spent, remaining dirty panels wait for the next frame, most-visible first (the focused window, then by gaze distance). This is the knob for D52's "panel redraw rate" step. From spike S2. |
| D134 | **Text floor of 0.9°, with a user text-size setting** (refines D37). Defaults: body ≥ 1.3°, secondary ≥ 1.0°, and no streamed or shell text below 0.9° em; text that would land below the floor is handled by the host resize (D38/D127) and the focus lens (D39), never by drawing it smaller. **Settings → Text size** scales all of these together (about 80%–150%, default 100%) by changing the degrees per point. The panel budget follows: larger text means fewer points across, so the host narrows Mac windows and apps reflow. Below 100% shows a "may be hard to read" note. From spike S3. |
| D135 | **Eye images at 1.3× by default, with a quality setting** (confirms D48). **Settings → Display quality:** Battery (1.0×), Balanced (1.3×, default), Sharp (1.6×). Thermal step-down (D52) goes down from the chosen level, never up. No direct panel distortion in v1; revisit only if a device test shows soft text at the default. From spike S3. |
| D136 | **Viewer profile: generic wide when the QR is skipped, and changeable** (refines D118). Skipping the viewer QR picks a generic wide profile (60° per side, 64 mm lenses, Cardboard 2015-style distortion), not the SDK's Cardboard v1. **Settings → Viewer:** scan a QR code, pick a built-in profile (generic wide, Cardboard v1, more as people report them), or fine-tune the current one (field of view, lens spacing, screen-to-lens distance), with a live stereo preview. From spike S3. |
| D137 | **Faithful mode aims at a 1-1 look** (sharpens D43, D18). A faithful window looks like the Mac window: controls at their AX frames, the real text, fonts (the system font is the Mac's own SF on iOS; lookalikes elsewhere, D17), text and background colours (D15, D16), and icons, images and custom-drawn views cut from the window capture as pixel patches (D25). Controls are drawn by a **macOS-look component set** (bezels, pop-ups, checkboxes, tables, toolbars in light and dark) rather than the shell's glass style. The only intended differences are for legibility in the headset: the host resize (D38), the 0.9° text floor (D134) and contrast correction (D18). Whole-window video stays a fallback, not the base layer. Decided by the owner on 2026-12-11. *Superseded the same day by D138: the rebuild becomes the second mode.* |
| D138 | **Pixel mode: real window pixels plus an invisible AX tree** (replaces D137's base layer; changes D25 from a fallback into the main look). The goal is a window that is 1-1 with the Mac, with no difference. Each window is the Mac's own pixels, streamed as video on a new lowest-priority lane. The AX tree still streams underneath, unseen, for gaze snapping to real controls, actions and typing. The host still resizes Mac windows to the panel budget (D38/D127), so apps reflow instead of shrinking. The native rebuild (D137, macOS-look components) stays as a **second mode** for low bandwidth and for spatial re-layout. Decided by the owner on 2026-12-11. |

## Proposed (not yet confirmed)

| # | Proposal | Why |
| --- | --- | --- |
| P1 | ~~iOS client first~~ → decided, see D83 | |
| P2 | ~~Mac host in Swift~~ → decided, see D83 | |
| P3 | ~~Protocol in protobuf~~ → decided, see D14 | |
| P4 | ~~WebSocket transport first~~ → replaced by D28 (TLS over TCP with own framing) | |
| P5 | ~~Faithful mode before spatial mode~~ → decided, see D43 | |
| P6 | ~~Apache-2.0 license~~ → decided, see D83 | |
| P7 | ~~Host outside the App Store~~ → decided, see D83 | |
| P8 | ~~Resize to `max(budget, the app's minimum)`, then accept what the window reports~~ → decided, see D127 | |
| P9 | ~~Default the resize opt-out (D38) to on for apps that don't reflow~~ → decided, see D128 | |
| P10 | ~~Treat a toolbar's "more toolbar items" button as a menu source~~ → decided, see D129 | |
| P11 | ~~Receiver-confirmed credit for the bulk lanes (4–5)~~ → decided, see D130 | |
| P12 | ~~Chunk size follows the link~~ → decided, see D131 | |
| P13 | ~~Panels on iOS draw straight into the renderer's `MTLTexture`~~ → decided, see D132 | |
| P14 | ~~Cap panel redraw time per frame~~ → decided, see D133 | |
| P15 | ~~Text floor of 0.9°~~ → decided with a text-size setting, see D134 | |
| P16 | ~~Keep eye images at 1.3×~~ → decided with a quality setting, see D135 | |
| P17 | ~~Generic wide profile when the viewer QR is skipped~~ → decided with a viewer setting, see D136 | |
| P18 | **An action that times out acks `ok`, not `busy`** (refines D75). The AX call returned `cannotComplete` after ≈ 1 s, but the action usually still happens; the after-action checks and the 350 ms ack patch then show the real state, so the client ends up correct either way, without flashing an error or rolling back a press that worked. | Phase 2: Calculator's All Clear blocked > 1 s and took effect; `busy` made the client roll back a press that had worked. |
| P19 | **Pairing details** (refines D79). The QR holds a `macland://pair` link (addresses, port, certificate fingerprint, 16-byte one-time secret, 2 min). The phone's first Hello carries the secret and its P-256 public key; later Hellos are **signed** over a message that binds the host fingerprint, device ID and time (±5 min, replay cache) instead of using TLS client certificates. **The 6-digit fallback waits for a PAKE**, since a code without the pin can be brute-forced offline by someone in the middle. | Phase 2: implemented and checked end to end with `serve --pair`, the probe and `desktop-sim --pair` (paired, signed reconnect, wrong pin refused in TLS, reused secret refused). |
| P21 | **Pixel mode details** (refines D138). Video goes on **lane 6** (`VideoLane`, chunked, below every other lane). `VideoFrame` carries the codec, keyframe flag, pixel size, the window's size in points, the capture time and the corner radius. Codecs are **lossless PNG tiles** (only what changed, from ScreenCaptureKit's dirty rects, with the real alpha and the display's colour profile; the default), H.264 (Annex B, no reordering, parameter sets on each keyframe) and JPEG. Frames come only when pixels change (30 fps with viewers, 2 fps without). Each session keeps only the latest frame: an unsent frame is replaced, and after a drop the host skips to a keyframe. A client that sees a gap sends `KeyframeRequest`. The capture uses the display's own scale (ScreenCaptureKit never upsamples) and sizes itself from each frame, because some apps report stale bounds to the window server and AX. Tiles keep the display's colours, tagged with its ICC profile, so they're converted once, on the client. | Phase 2 checks against `screencapture -o -l`: Finder and Google Drive match the real window exactly except the traffic lights, where macOS draws its "window is being shared" indicator into every capture. The client's drawing matches the host's frame within 1–3 levels (colour conversion rounding). The translucent CleanMyMac window differs only where it animates. |
| P22 | **Resize budget details** (refines D38, D76, D127, D134). The budget is a `PanelBudget` in points: session-wide in `Hello` and updated on the control lane, overridable per window in `Subscribe`. Width 0 means don't resize, height 0 means keep the window's height. With several viewers the widest budget wins. A parked session (D33) keeps the size until it expires. A window resized on the Mac since our resize isn't restored, because the user's own size wins. Slack keeps its size by default (D128). | Phase 2: a Finder window went to 600×400 and back on quit; after `kill -9`, the next start restored it from `frames.json`. |
| P20 | **Resume details** (refines D33). Tokens last **2 minutes** and work once, bound to the device; the ring keeps **10 s** (≤ 512 patches) per window; windows of a parked session stay captured; a reconnect supersedes a session the host still thinks is open; the host re-sends table entries after a resume instead of tracking what the client got. | Phase 2: `desktop-sim --drop-at` against Activity Monitor: a 4 s gap replayed 9 patches, a 15 s gap fell back to a snapshot. |

## Open questions

- ~~License choice~~ → Apache-2.0 (D83)
- ~~Minimum iOS / Android versions~~ → iOS 17, Android 10, macOS 14 (D84)
- ~~Standalone (no Mac) mode~~ → Home and Cinema in v1 (D85–D90)
- Which viewer(s) to treat as reference hardware? (prefer a head strap and a camera cutout)
- ~~Names~~ → MACLand / MACLand Host (D84)
