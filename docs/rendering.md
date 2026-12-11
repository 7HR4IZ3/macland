# Rendering

How a frame gets drawn on the client. Target: **60 fps (16.6 ms per frame) on an iPhone 11**, an A13 that heats up quickly.

Status: **decided** (see [decisions.md](decisions.md), D47–D55). Spike S2 (Compose → Metal texture on iOS) passed on 2026-12-10: Compose draws straight into the panel texture with no copy (see [Spike S2](#spike-s2-compose--metal-texture-on-the-iphone-11-2026-12-10)).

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

## Spike S2: Compose → Metal texture on the iPhone 11 (2026-12-10)

**Result: the risk is gone.** Compose draws straight into the renderer's `MTLTexture`, with no offscreen copy, and the iPhone 11 holds 60 fps with up to 12 panels redrawing every frame.

**How it works** (`client/shared-ui/src/iosMain/.../surface/MetalPanels.kt`, app in `client/ios`):

- One Skia `DirectContext` is made on the renderer's own `MTLDevice` and command queue (`DirectContext.makeMetal`).
- Each panel is an offscreen Compose scene (`CanvasLayersComposeScene` + `FrameRecomposer`). Its two textures (D47) are wrapped as Skia render targets (`BackendRenderTarget.makeMetal` → `Surface.makeFromBackendRenderTarget`), so Compose's canvas *is* the texture.
- `render(texture)` draws only when the scene is dirty (recomposition, layout or draw invalidated), then `flushAndSubmit()`. The renderer shows that texture from the next frame.
- Offscreen scenes must call `registerSkikoComposeImplementation()` once. Compose's own `UIViewController` normally does this, so without it the app crashes with "Registered implementation is null".

**Setup:** 1024×768 px panels at density 2, each the real `WindowPanel` with a ~90-node Notes-like tree. "Changing" panels get a new state every frame (selection, hover, text, progress). The scene is a flat grid in a 60 fps `MTKView`, not stereo yet (that's S3). Each scenario had 2 s of warm-up and 8 s of measurement. Release build, iOS 27.0.

| Scenario | Frame interval p50 / p95 / p99 | Frames > 20 ms | Panel draw p50 / p95 | All draws per frame p95 | Thermal |
| --- | --- | ---: | --- | --- | --- |
| 6 panels, none changing | 16.7 / 16.8 / 17.2 ms | 1 of 481 (0.2%) | no redraws | 0.0 ms | nominal |
| 6 panels, 1 changing every frame | 16.7 / 16.8 / 16.9 ms | 0 of 481 | 0.31 / 3.77 ms | 6.9 ms | nominal |
| 6 panels, 3 changing every frame | 16.7 / 16.7 / 16.8 ms | 0 of 481 | 0.41 / 1.98 ms | 6.2 ms | nominal |
| 6 panels, 6 changing every frame | 16.7 / 16.7 / 16.8 ms | 0 of 481 | 0.80 / 1.11 ms | 6.0 ms | nominal |
| 12 panels, 2 changing every frame | 16.7 / 16.8 / 16.8 ms | 0 of 481 | 0.22 / 1.53 ms | 5.5 ms | nominal |
| 12 panels, 12 changing every frame | 16.7 / 16.8 / 16.8 ms | 0 of 481 | 0.57 / 0.77 ms | 8.0 ms | nominal |

**What this means:**

- **No copy is needed**, so the "offscreen draw + copy" path and the Skia/Skiko-without-Compose fallback aren't needed either.
- A typical panel redraw costs **~0.2–0.8 ms of CPU** (recompose, layout, record, flush). The GPU work is submitted asynchronously and isn't timed separately, but frame pacing never slipped, so the GPU kept up even with 12 full panels redrawn each frame.
- The worst case (12 panels all changing every frame) took **8 ms per frame at p95**: about double the ≤ ~4 ms amortized budget in the frame-budget table above. Real patches arrive on a ~30 Hz tick (D11), so a panel changes at most every other frame, which halves that. A per-frame time cap on panel redraws keeps the worst case bounded (D133).
- With only one panel changing, per-frame p95 (6.9 ms) is higher than per-draw p95 (3.77 ms). That points to occasional extra redraws or pauses (possibly Kotlin/Native GC) inside some frames. It didn't cost frames here, but it's worth looking at when the debug overlay (D55) exists.
- **Risk:** the scene and rendering classes are `@InternalComposeUiApi`, so a Compose upgrade can break `MetalPanel`. Keep it in one small file and recheck it on every Compose bump.
- Not covered yet: stereo and lens distortion at ~1.3× (S3), mipmaps for panel textures (D49), and a separate render thread (D51). Here everything ran on the main thread, which is the harder case.

## Spike S3: Cardboard SDK stereo + text on the iPhone 11 (2026-12-10, in progress)

**Measured so far: the full stereo pipeline holds 60 fps at every eye-image scale, with GPU to spare.** Text sharpness through real lenses still needs a person in a viewer.

**How it works** (`client/ios/MACLand/S3Renderer.swift`, scene in `shared-ui` `spike/S3Scene.kt`):

- The **Cardboard SDK v1.36.0** is compiled from source (`client/ios/Vendor/fetch-cardboard.sh`) as a static library with only its iOS + Metal parts. Its only dependency, Protobuf-C++, is replaced by a ~100-line decoder for the one message it parses (viewer parameters); it decodes the built-in Cardboard v1 parameters exactly as `protoc` does.
- Each frame: the changed panels redraw (D132) and get mipmaps (D49); both eyes are drawn into one side-by-side eye texture at the chosen scale; then the SDK's Metal distortion renderer warps it onto the screen. The head pose is the SDK's head tracker with 50 ms prediction.
- Scene at 1.3 m: an eye chart (rows from 0.7° to 1.8° em height), a 600 pt reading window at the D37/D38 sizes (body 1.3°, secondary 1.0°, targets 3°), and the real faithful-mode panel at 16 dp/degree (body ≈ 0.65°). Panel textures are drawn at 20 px/degree. The faithful panel changes at 30 Hz.

**Automatic pass** (looking straight ahead so the panels are in view; 3 s warm-up, 12 s measured per scale; Cardboard v1 lens parameters; the phone was already at *serious* thermal state after back-to-back runs):

| Eye images | Eye texture | Frame interval p50 / p95 / p99 | Frames > 20 ms | CPU per frame p50 / p95 | of which Compose p50 / p95 | GPU (scene + distortion) p50 / p95 |
| --- | --- | --- | ---: | --- | --- | --- |
| 1.0× | 1792×828 | 16.7 / 16.8 / 16.9 ms | 1 of 721 | 2.9 / 9.8 ms | 2.6 / 9.1 ms | 3.8 / 4.6 ms |
| 1.3× | 2330×1076 | 16.7 / 17.2 / 18.4 ms | 1 of 719 | 3.3 / 9.9 ms | 2.9 / 9.2 ms | 5.3 / 5.7 ms |
| 1.6× | 2868×1325 | 16.7 / 16.8 / 16.9 ms | 0 of 721 | 3.0 / 10.0 ms | 2.7 / 9.4 ms | 6.7 / 7.3 ms |

- **The GPU is not the limit:** scene + both eyes + lens distortion takes 5.3 ms at 1.3× and 6.7 ms at 1.6×. That's within the ~3–4 ms scene + ~1–2 ms distortion estimate in the frame budget above, and 1.6× would still fit.
- **The CPU cost is Compose:** redrawing the 1200×900 px faithful panel takes ~9 ms at p95 under thermal throttling (it was ~4 ms in S2 on a cool phone). That's what D133's per-frame cap is for. Every other frame has no redraw, so the median is ~3 ms.
- **Heat is the real constraint:** the phone was already *serious* after several minutes of benchmarking. A soak from a cool phone is still to do (D52).

**First look in a viewer (2026-12-11, owner, Cardboard v1 parameters):**

- **The reading window at the D37 sizes reads clearly** in the middle of the view.
- **The faithful panel (body ≈ 0.65°, 16 dp/degree) can't be read.** This backs the ~10 dp/degree budget (D38): faithful mode needs the focus lens or a closer, larger panel to be usable, not just sharper rendering.
- **The view looked small, with black edges visible.** The SDK's default is the 2014 Cardboard v1 (40° per side), narrower than most current viewers. The bench now has a viewer menu: scan the viewer's QR code, Cardboard v1, or a built-in generic wide profile (60° per side, Cardboard 2015-style lenses) for viewers without a code. The shipping app scans the viewer's code during first-run setup anyway (D118).
- **Head tracking didn't work: a bug in the bench**, not the SDK. The head tracker was created but never resumed, so it never read the motion sensors. Fixed: it resumes at start and pauses when the app goes to the background. The automatic pass still looks straight ahead on purpose; tracking starts after it ("Measured"). Confirmed working in the viewer after the fix.
- **A crash after ~30 s: also a bench bug.** `CardboardQrCode_getCardboardV1DeviceParams` returns a pointer into a static buffer the SDK keeps; the bench freed it with `CardboardQrCode_destroy` (only right for saved parameters), which corrupted the heap, and the next lens rebuild threw `std::out_of_range` in `LensDistortion::CalculateFov`. Fixed. Worth remembering for the real renderer: free only what `getSavedDeviceParams` returns.
- Still to do: the smallest comfortable eye-chart row at each scale (the chart is ~50° to the left, so it needs tracking), 1.0° secondary text, how tracking feels, and a soak from a cool phone.
