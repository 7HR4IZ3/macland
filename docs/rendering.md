# Rendering

How a frame gets drawn on the client. Target: **60 fps (16.6 ms per frame) on an iPhone 11**, an A13 that heats up quickly.

Status: **decided** (see [decisions.md](decisions.md), D47–D55). Depends on spike S2 (Compose → texture on iOS); if S2 fails, only panel drawing changes (to Skia/Skiko).

## Frame pipeline (D47)

```
shared Kotlin: scene list (panels, transforms, texture handles, reticle, dwell ring)
      ↓
native renderer: Metal (iOS) / OpenGL ES 3 (Android, from VRMac)
      ↓ left and right eye images
Cardboard SDK: lens distortion
      ↓
display, 60 Hz
```

- The renderers only draw the scene list: thin, ~1–2k lines each.
- **Panel contents are drawn separately and only when they change** (dirty flag per panel).
- **Each panel has two textures:** one is shown while the other is redrawn, so the 60 fps scene draw never waits on Compose.

## Text sharpness (D48–D49)

With ~10 px/degree (see [scene-layout.md](scene-layout.md)), sharpness is the main quality concern. The default path resamples text **twice** (panel → eye image, eye image → lens warp).

| Approach | Sharpness | Cost |
| --- | --- | --- |
| Cardboard SDK distortion, eye images at 1.0× | Softest | Cheapest |
| **Cardboard SDK distortion, eye images at ~1.3×** (starting point) | Good | ~70% more pixels; affordable for a simple scene |
| **Direct panel distortion:** lens warp applied to panel meshes in the vertex shader | Sharpest: text sampled **once**, straight from the panel texture | Custom work; panels need finer meshes (curved panels already are) |

- **Start** with the SDK at ~1.3× and measure on the device; **upgrade** panels to direct distortion if text looks soft (D48).
- **Panel textures are drawn at the panel's apparent size, with mipmaps**: sharp up close, no shimmer far away (D49).

## Glass panels (D50)

- Real frosted glass (blurring what's behind each panel every frame) is too expensive on an A13.
- The skybox doesn't move, so it's **pre-blurred once**; glass panels sample the blurred version in the direction they face. Visually equivalent to real frosted glass.
- (When passthrough arrives later, the camera image gets the same treatment: blurred once per frame at quarter resolution.)

## Latency and frame pacing (D51)

- **Latest head pose** sampled just before drawing (the Cardboard SDK's predicted pose).
- **Render thread of its own**: networking, decoding and Compose never block a frame.
- **Zero-copy textures** for decoded video and images (VideoToolbox → `CVMetalTextureCache` on iOS); images decoded in the background.

## Heat and battery (D52)

Watch the iOS thermal state (`ProcessInfo.thermalState`; Android `PowerManager` thermal status) and step down in order:

1. Eye image resolution 1.3× → 1.0×
2. Panel redraw rate
3. Fewer full-detail panels (D45)
4. Camera features (hand tracking; passthrough when it exists)

**Never drop the frame rate.** Steady frames matter more for comfort than sharpness.

## Environments (D53)

- **v1: simple skybox environments only** (a few built-in options), with a subtle floor hint for grounding.
- Pre-blurred copies made at load time for glass (D50).

## Passthrough (D54): later

- **Not in v1.** Added in a later phase.
- When added: the ARKit/ARCore camera image as the background, **identical in both eyes and placed at infinity** (a single camera can't give correct stereo), optional, and the first thing paused when hot.

## Debug overlay (D55)

- Frame time, dropped frames, thermal state, panel redraws per second, network round trip.
- Toggled from control center.

## Frame budget (starting estimate, to measure)

| Work | Budget |
| --- | --- |
| Scene draw, both eyes | ~3–4 ms |
| Lens distortion | ~1–2 ms |
| Panel redraws (amortized) | ≤ ~4 ms |
| Headroom (thermal, spikes) | the rest of 16.6 ms |
