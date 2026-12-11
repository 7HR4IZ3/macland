# Architecture

> **Overview from the first planning pass.** Each part has since been decided in detail: [data model](data-model.md), [capture](capture.md), [channels](channels.md), [scene and layout](scene-layout.md), [rendering](rendering.md), [interaction](interaction.md), [action router](action-router.md), [cross-cutting](cross-cutting.md), [standalone](standalone.md). Where they differ, those docs win.

## Overview

```
┌──────────────────────── Mac host (Swift) ────────────────────────┐
│  AX reader ─► normalizer ─► ID + diff engine ─┐                  │
│  ScreenCaptureKit ─► pixel patches / video ───┼─► transport ◄──┐ │
│  action router ◄── AX actions / CGEvent ◄─────┘                │ │
│  pairing (Bonjour + QR), menu-bar UI                           │ │
└────────────────────────────────────────────────────────────────┼─┘
                                                                 │
                            Wi-Fi / USB                          │
                                                                 │
┌──────────────── Phone client (Kotlin Multiplatform) ───────────┼─┐
│  shared/: protocol, scene graph, window manager, input/dwell ◄─┘ │
│  shared-ui/: Compose component renderer → panel textures         │
│  native: renderer (Metal / GLES), Cardboard SDK, ARKit/ARCore,   │
│          hand tracking, video decode                             │
└──────────────────────────────────────────────────────────────────┘
```

## System flow (decided design)

How one interaction travels through the system. Numbers are the decisions that govern each step ([decisions.md](decisions.md)).

```mermaid
flowchart LR
  subgraph MAC["Mac host (Swift)"]
    direction TB
    WS["Window server list<br/>D20"] --> AX["AX capture<br/>per-app queues, short timeouts<br/>D21–D23"]
    AX --> ID["Stable IDs + diff<br/>D24–D25"]
    SCK["ScreenCaptureKit<br/>low-res pixels, video<br/>D26–D27"]
    ID --> ENC["Node table + field patches<br/>~30 Hz tick, LOD, styles<br/>D7–D19"]
    RT["Action router<br/>AX action first, CGEvent last<br/>D70–D78"]
    HIM["Headset input mode<br/>Mac trackpad + keyboard<br/>D67"]
  end

  subgraph NET["Channels"]
    direction TB
    LANES["TLS over TCP, own framing<br/>6 priority lanes, 16 KB chunks<br/>latest-state-wins<br/>D28–D36"]
  end

  subgraph PHONE["Phone client (Kotlin + native)"]
    direction TB
    DEC["Decode + node table<br/>D91–D96"] --> SCENE["Scene + layout<br/>world layer / user layer<br/>D37–D46"]
    SCENE --> UI["Compose panels<br/>shell UI D105–D117"]
    UI --> RND["Metal / GLES renderer<br/>Cardboard SDK, thermals<br/>D47–D55"]
    HEAD["Head tracker<br/>D57"] --> GAZE["Gaze + dwell, dock tools<br/>D56–D69"]
    GAZE --> SCENE
    GAZE --> ACT["Action + instant prediction<br/>D33–D34"]
  end

  ENC --> LANES --> DEC
  SCK --> LANES
  ACT --> LANES --> RT
  HIM --> LANES
  RT -->|after-action check| AX
```

Read it as two loops. **State flows right:** the host captures each app's accessibility tree, turns it into a flat node table and sends only changed fields; the phone rebuilds the window as native UI and draws it. **Actions flow back:** a dwell produces an action that the phone shows at once (prediction), the host performs it on the real element and checks the result, and the next patch confirms or rolls back the prediction.

## Platform split

**Rule: share all logic in Kotlin; keep pixels, sensors and video native.**

| Layer | iOS | Android | Shared |
| --- | --- | --- | --- |
| Protocol, pairing, state | | | KMP `shared/` |
| Window manager, scene layout, hit testing, dwell, input state machine | | | KMP `shared/` |
| Flat screens (onboarding, pairing, settings, phone mode) | | | Compose Multiplatform |
| Streamed-UI component renderer | | | Compose Multiplatform (see risk below) |
| Stereo renderer | Metal | OpenGL ES (reuse VRMac) | scene list from `shared/` |
| Lens distortion | Cardboard SDK | Cardboard SDK | |
| Head tracking / passthrough | ARKit | ARCore | `HeadTracker` interface |
| Hand tracking | Vision hand pose | MediaPipe Hands | `HandTracker` interface |
| Video decode (pixel mode) | VideoToolbox | MediaCodec | |
| Mac host | Swift (ScreenCaptureKit, AX API, CGEvent, VideoToolbox) | n/a | protobuf schemas |

Platform-specific pieces sit behind `expect`/`actual` interfaces so the shared core never sees ARKit or MediaPipe types.

## Client rendering

Each frame, `shared/` emits a **scene list**: panels with transform, size, texture handle, opacity and corner radius, plus the reticle, dwell ring and environment. The native renderers only draw that list, which keeps them small (~1–2k lines each).

Panel textures come from the Compose component renderer:

- **Android:** Compose can render directly into an OpenGL texture.
- **iOS:** an offscreen Compose scene draws through Skia's Metal backend straight into the renderer's `MTLTexture`, sharing the renderer's device and command queue, with no copy. Spike S2 (2026-12-10) measured 60 fps on an iPhone 11 with up to 12 panels redrawing every frame ([rendering.md](rendering.md#spike-s2-compose--metal-texture-on-the-iphone-11-2026-12-10)).
- **Fallback** (no longer expected to be needed): draw panels with Skia (Skiko) directly from shared Kotlin, without Compose.

## Mac host

Swift menu-bar app, distributed outside the App Store (it needs Accessibility and Screen Recording permissions and reads other apps, so it can't be sandboxed).

- **AX reader:** per-app worker threads (AX calls block; one hung app must not freeze the host).
- **Normalizer:** AX roles → ~20 shared components.
- **ID + diff engine:** stable element IDs, minimal patch operations.
- **Action router:** AX actions first, CGEvent fallback.
- **Pixel service:** ScreenCaptureKit for region patches, icons, and whole-window fallback.
- **Pairing:** Bonjour discovery + QR code with pinned keys.

Details in [semantic-streaming.md](semantic-streaming.md).

## Transport

> Decided in [channels.md](channels.md): TLS over TCP with our own framing (D28). The notes below are the original draft.


- **Phase 1:** WebSocket over TLS (Ktor client on the phone, Network.framework on the Mac). Carries tree snapshots, diffs, actions, and pixel patches as compressed images. Tree diffs are small, so this is plenty.
- **Later:** a video channel (WebRTC via `webrtc-kmp`, or HEVC over UDP/QUIC) for whole-window pixel mode, video regions and remote rendering. Head pose and timestamps go alongside each frame for reprojection.
- **USB mode** for lowest latency.

## Protocol (draft)

Defined once in `proto/`, generated for Kotlin (Wire) and Swift (swift-protobuf). The window model (nodes, snapshots, patches, styles) is specified in [data-model.md](data-model.md), which supersedes the `Element` sketch below; the message envelopes here are still a draft until the channels part is decided.

```proto
message HostToClient {
  oneof msg {
    WindowList windows = 1;
    TreeSnapshot snapshot = 2;   // full tree for one window
    TreePatch patch = 3;         // incremental ops, versioned
    PixelPatch pixels = 4;       // image for an opaque element
    FocusChange focus = 5;
    Notification notification = 6;
  }
}

message ClientToHost {
  oneof msg {
    Subscribe subscribe = 1;     // which windows to stream
    ElementAction action = 2;    // press, setValue, focus, scroll, showMenu...
    TextInput text = 3;
    PointerEvent pointer = 4;    // fallback for pixel regions
    Ack ack = 5;                 // last applied patch version
  }
}

message Element {
  string id = 1;
  Component kind = 2;            // Button, TextField, List, Image, Opaque...
  Rect frame = 3;                // in window coordinates
  string label = 4;
  string value = 5;              // never set for secure fields
  repeated string actions = 6;
  repeated string children = 7;
  map<string, string> attrs = 8; // enabled, selected, checked, placeholder...
}
```

## Security

- Pairing by QR with pinned keys; all traffic encrypted.
- Secure text fields never send values (the AX API doesn't expose them anyway); typing into them uses keystrokes.
- The host shows a visible indicator while streaming and can exclude apps (password managers, banking).

## Device constraints (iPhone 11)

- **Resolution:** ~896×828 per eye. Large panels, large type, focus mode for reading. Semantic rendering helps most here.
- **Performance:** A13, 4 GB RAM. Hand tracking at 15–30 Hz on downscaled frames; passthrough optional; a 3DoF camera-off mode.
- **Thermals:** camera + tracking + decode + stereo rendering heats up fast. Budget and measure.
- **Camera placement:** rear camera in a corner; needs a viewer with a cutout.
