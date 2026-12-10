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
| D29 | **Six priority lanes** (actions, acks, control, patches, snapshots, blobs); large messages split into ≤ 16 KB interleaved chunks. |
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
| D39 | **Focus lens** (2×) for dense content and pixel regions, via dwell-hold or pinch. |
| D40 | **Two kinds of space:** a **world layer** (app windows, native app panels, launcher) that stays put, and a **user layer** (dock, pop-up keyboard, notifications, control center) that follows the user with **lazy follow** (position follows, heading eases after ~25–30° / 0.5 s, height fixed to the horizon, frozen while gazed). Only the reticle and dwell ring are rigidly head-locked. |
| D41 | **World layer placement:** cylinder around the user in 3DoF; room anchors with saved layouts in 6DoF. |
| D42 | **Window manager** with separate gaze focus and Mac focus; layouts remembered per room and app. |
| D43 | **Spatial rules engine** with per-app adapters; **faithful mode first** (confirms P5). |
| D44 | **Gaze hover lift**; depth only for meaning. |
| D45 | **4–6 full-detail panels** on the iPhone 11; texture resolution follows apparent size. |
| D46 | **Focus lens opens** on ~1 s dwell-hold or pinch-spread; closes when you look away. |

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

## Proposed (not yet confirmed)

| # | Proposal | Why |
| --- | --- | --- |
| P1 | iOS client first, Android after the shared core proves out | Test device is an iPhone 11 |
| P2 | Mac host in Swift | ScreenCaptureKit, AX API, CGEvent, VideoToolbox have no Kotlin equivalent |
| P3 | ~~Protocol in protobuf~~ → decided, see D14 | |
| P4 | ~~WebSocket transport first~~ → replaced by D28 (TLS over TCP with own framing) | |
| P5 | ~~Faithful mode before spatial mode~~ → decided, see D43 | |
| P6 | Apache-2.0 license | Matches the Cardboard SDK; permissive for contributors |
| P7 | Host distributed outside the App Store (notarized GitHub releases + Homebrew cask) | Needs non-sandboxed access to other apps |

## Open questions

- License choice (P6)?
- Minimum iOS / Android versions?
- Should standalone (no Mac) mode ship in v1, or linked mode only?
- Which viewer(s) to treat as reference hardware?
- Name for the host app vs. the client app?
