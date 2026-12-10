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
- **iOS: risk.** There's no clean path to render Compose straight into a Metal texture; known approaches draw offscreen and copy pixels. That's likely fine if panels only redraw when they change, but it must be proven on an iPhone 11 (spike S2).
- **Fallback:** draw panels with Skia (Skiko) directly from shared Kotlin, without Compose.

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
