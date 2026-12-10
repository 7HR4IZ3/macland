# Kitchen sink

One self-contained page (three.js from jsDelivr) with every MACLand shell component working together in 3D, as the visual and behavioural reference for the real client ([ui-design.md](../../docs/ui-design.md), D105–D117). Hosted copy: https://claude.ai/artifact/8TRdqWmLp6MB7rc5wtCC74

![Home: windows on the cylinder, dock and notification](screenshots/1-home.jpg)

| Launcher | Gaze keyboard | Control Center |
| --- | --- | --- |
| ![Launcher](screenshots/2-launcher.jpg) | ![Keyboard](screenshots/3-keyboard.jpg) | ![Control Center](screenshots/4-control-center.jpg) |

## Run it

```sh
cd design/kitchensink && python3 -m http.server 8000
# open http://localhost:8000 (on a phone: http://<your-mac-ip>:8000)
```

Drag or use the arrow keys to look around; rest the centre of the view on a control to select it. `S` toggles the Cardboard stereo view, `R` recenters, Space acts as a clicker, Escape closes overlays. On a phone, the head-tracking button uses the motion sensors (iOS asks for permission, and it needs HTTPS or localhost).

## What's in it

| Component | Decisions |
| --- | --- |
| Night lake, dusk and day environments (pre-baked skyboxes) | D53, D116 |
| Liquid glass windows, minimal text, soft shadows | D105, D106 |
| Reticle with dark halo, dwell ring, glyph per mode (move, resize, I-beam, scroll, menu, pause) | D58, D60, D107, D117 |
| Dwell timing: grace period, longer dwell for destructive items, adjustable speed | D60 |
| World layer windows on a cylinder; never overlapping (free-slot rule) | D41, D109 |
| Window controls: close, minimize, move bar, resize | D108 |
| Moving keeps the grab point; held window in front; snaps aside on drop | D110 |
| User layer with lazy follow: dock, keyboard, Control Center, notification | D40 |
| Dock: tools (Select, Scroll, Move, Menu, Keys, Pause, More), one-shot vs sticky, running apps with open/minimized dots | D62, D112 |
| Launcher: opens where you look, fades windows, names on gaze | D111 |
| Control Center: Mac connection, headset input, recenter, input mode, dwell speed, environments | D113 |
| Gaze keyboard with predictions; windows rise while it's open | D66, D114 |
| Context menu from the Menu tool | D62, D117 |
| Edge scrolling (Scroll tool) in Mail and Files | D61 |
| Notification capsule; dwell opens Mail | D115 |
| Cinema window dims the environment | D86, D116 |
| Apps: Notes, Mail, Music, Photos, Files, Browser, Calendar, Messages, Terminal, Settings | (sample content) |
| Error states (flask button): app not responding, window hidden, Mac asleep/locked, Accessibility removed, connection lost with Retry / Go to Home, phone hot, battery low, view drifted, failed action | D121–D126 |
| Cardboard side-by-side stereo view (no lens distortion); motion-sensor head tracking | D48, D57 |

The app windows are drawn by hand to look like streamed Mac apps; the real client builds them from the AX tree.

## Test hook

`window.__ml` lets a headless browser pose the camera and render exact frames: `look(yawDeg, pitchDeg)`, `stop()`, `step(frames)`, `showLauncher(on)`, `showKb(on)`, `showCC(on)`, `openApp(id)`, `tool(name)`, `simulate(state)`.
