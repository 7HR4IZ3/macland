# Vision

## One-liner

A spatial operating system for a phone in a Cardboard viewer that works on its own, and becomes a spatial front end for your Mac when paired.

## Two modes

- **Standalone:** the phone runs native spatial apps by itself: media viewer, 360° / spatial video, a browser panel, notes, settings.
- **Linked:** paired with the Mac host, every Mac window becomes a spatial panel. Panels are **rebuilt natively from the app's accessibility tree** (see [semantic streaming](semantic-streaming.md)), not mirrored as video, with pixels as a fallback. In faithful mode a panel looks like the Mac window, fonts, colours and icons included (D137); only its size and text floor change for legibility.

## What makes it different

1. **Semantic, not pixel, remoting.** Text is rendered on the phone at headset resolution, so it stays sharp on a 1792×828 screen. Every button, field and list row is known, so gaze can snap to real targets.
2. **Mac apps re-laid-out for space.** Toolbars become ornaments, the menu bar becomes a gaze menu, sidebars split into their own panels, sheets and popovers float in front of their window.
3. **Input built for a cheap headset.** Gaze + dwell works everywhere; pinch, controllers and the Mac's own keyboard and trackpad upgrade it when available.

## Input, layered

| Layer | How | Notes |
| --- | --- | --- |
| Head-gaze reticle | Head pose from the Cardboard SDK (3DoF) or ARKit/ARCore (6DoF) | Always available |
| Dwell | Ring fills while the reticle rests on a target | Adaptive dwell time: shorter on large targets, longer on destructive actions. Reticle snaps to the nearest element. |
| Physical click (optional) | Bluetooth clicker/gamepad, volume keys | No Cardboard viewer button (D63); volume up+down = recenter (D69) |
| Pinch | Rear-camera hand pose (Vision on iOS, MediaPipe on Android) | Pinch = select, pinch-drag = scroll or move panels. Needs a viewer with a camera cutout. |
| Mac keyboard and trackpad | **Headset input mode** (D67): the host locks the Mac cursor; the trackpad drives a cursor across panels, typing goes natively to the focused Mac app | Solves text entry: you're sitting at the Mac anyway |
| Voice | Speech framework / Android SpeechRecognizer | "Press Send", "open Safari", "move this left". Labels come straight from the accessibility tree. |
| Head gestures | Nod / shake detection | Confirm / cancel |
| Bluetooth | GameController framework, BT keyboards | Optional |

## Spatial features

- **3DoF everywhere, 6DoF where possible.** ARKit / ARCore world tracking for room-anchored panels and walking around.
- **Passthrough blend (later phase; v1 is skybox-only, D54).** A dial between the real room (rear camera) and a virtual environment, like Vision Pro's Digital Crown.
- **Saved layouts per place:** "desk", "couch", "bed".
- **Comfort:** recenter, seated / standing, reduced motion, viewer profiles via Cardboard QR codes.

## Shell features (client OS)

- Orbital app launcher (native apps + linked Mac apps)
- Window manager: place, resize, pin, focus, minimize to dock, layouts
- Focus mode: the gazed panel comes closer and larger for reading
- Control Center: passthrough, brightness, recenter, input toggles, connection status
- Notifications (native + mirrored from the Mac)
- Environments (virtual backgrounds)

## Later ideas

- **Agent hook.** The same accessibility tree an AI agent can read and act on, so "ask the Mac to do X" works from the headset.
- **Spatial app SDK.** Web-based spatial apps that run on the phone or are served by the host.
- **Remote rendering.** The Mac renders heavy 3D scenes in stereo and streams them, with on-phone reprojection.
