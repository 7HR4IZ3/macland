# Design

| What | Where |
| --- | --- |
| UI design decisions (style, window controls, launcher, dock, Control Center, keyboard) | [docs/ui-design.md](../docs/ui-design.md) |
| Mockups (design canvas) | https://claude.ai/artifact/DFHpuoXyGtGMdg52xW94Q1 |
| 3D preview, hosted | https://claude.ai/artifact/8TRdqWmLp6MB7rc5wtCC74 |
| 3D preview, source | [preview/index.html](preview/index.html) |

## Running the preview locally

It's one self-contained HTML file (three.js from jsDelivr):

```sh
cd design/preview && python3 -m http.server 8000
# open http://localhost:8000 (on a phone: http://<your-mac-ip>:8000)
```

Drag or use the arrow keys to look around; rest the centre of the view on a control to select it. `S` toggles the Cardboard stereo view, `R` recenters, Space acts as a clicker. On a phone, the head-tracking button uses the motion sensors (iOS asks for permission; it needs HTTPS or localhost).

`window.__ml` exposes a small test hook (`look`, `stop`, `step`, `showLauncher`, `showKb`, `showCC`, `openApp`) so a headless browser can pose the camera and render exact frames.
