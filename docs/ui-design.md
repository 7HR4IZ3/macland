# UI design: visual style and shell

Status: **decided** (D105–D117, 2026-12-10). Applies the decisions in [scene-layout.md](scene-layout.md) and [interaction.md](interaction.md) to what the user actually sees.

Two working references:

- **Mockups** (design canvas): https://claude.ai/artifact/DFHpuoXyGtGMdg52xW94Q1 — main scene, dock states, gaze keyboard, Control Center, Cinema.
- **Kitchen sink** (three.js, runs in a phone browser, has a Cardboard stereo view): https://claude.ai/artifact/8TRdqWmLp6MB7rc5wtCC74 — source in [`design/kitchensink/`](../design/kitchensink/). It implements the window manager, dwell, dock, launcher, Control Center and keyboard described here, and is the reference for Phase 4 behaviour.

## Style (D105–D106)

- **Liquid glass over the environment.** Every surface is translucent navy glass with a thin light rim and a top highlight; content sits directly on it. No opaque cards, no title bars.
  - Panel fill `rgba(24,34,64,0.58)`, overlays (keyboard, Control Center) `0.80–0.84` so they separate from the windows behind them.
  - Rim `rgba(255,255,255,0.20)`, brighter (`0.36`) on the window you're looking at.
  - Soft sheen from the top-left; soft shadow behind windows for depth.
  - Corner radius ~36 px on windows, fully round capsules for the dock, chips and buttons.
  - Pre-blurred backdrop per environment (D53); the preview fakes it with a flat tint.
- **Palette:** white text and icons; one accent `#9CC2FF` (selection, caret, sticky-tool badge); amber `#F4C77A` for Pause; coral `#FF8A7A` for destructive; green `#5EE08A` for "connected" and on-toggles.
- **Type:** Inter (or the platform UI font), 400/500/600; body ≥ ~1.3° (D37).
- **Minimal text (D106).** Shell controls are icons only. Text appears only where it is the content (an app's own UI, a device name, a value such as `0.8 s`), and app names in the launcher appear **only while you look at the icon**. Explanations live in docs, not in the UI.

## Hover and dwell feedback (D107)

- **Hover never turns a control solid white.** The gazed control brightens to a translucent highlight (`rgba(255,255,255,0.14–0.32)`) and the reticle grows ~12%. Solid white is reserved for the *active* state (current dock tool, selected segment).
- **The reticle carries a dark halo** (navy, ~50%) behind its white ring and dot, so the dwell ring stays readable on any background, including white controls and bright skies. In Pause it turns amber.

## Reticle shows the mode (D117)

The dot in the centre of the reticle is replaced by a glyph whenever a dwell would do something other than a plain press, so you always know what will happen:

| Glyph | When |
| --- | --- |
| Dot | Select tool, normal targets |
| Four-way arrows | Move tool, or looking at a window's move bar; **blue while you're holding a window** |
| Diagonal arrows | Looking at a resize button; blue while resizing |
| I-beam | Looking at a text field |
| Up/down arrow (or both) | Scroll tool: up or down in a scroll area's edge zones, both elsewhere |
| Menu | Menu tool |
| Pause bars, amber | Pause is on (the dwell ring turns amber too) |

- The reticle grows ~45% while a glyph shows, so it stays readable at ~10 px/degree; every glyph has the same dark outline as the ring.
- Over the dock and Control Center the plain dot comes back, because those always work.
- **Context menu (Menu tool):** dwell on anything in a window and a glass menu opens beside it (Open, Copy, Share, Delete; on a Mac app, the element's real AX menu). Destructive items need a longer dwell (~1.2 s, D60). It closes after ~4 s if you don't look at it, or when you dwell anything else.

## Window controls (D108)

Every window gets one control row just below it (the Mac window's own title bar is not drawn):

```
 (✕)(–)            ━━━━━━            (⤡)
 close minimize      move bar          resize
```

- **Close** → the real close action on the Mac (D42); **minimize** → the window drops into the dock with a short animation.
- **Move bar** → pick the window up (D61). **Resize** (corner button) → the window follows gaze distance from its centre; hold still to set. On a real Mac window the host resizes the window so the app reflows (D38, spike S5); the preview only scales.
- Controls are dim until you look at the window, then brighten.

## Window placement and moving (D109–D110)

- **Windows never overlap by default (D109).** A window opens, restores or is summoned into the **nearest free slot on the cylinder** from where you're looking: its angular extent plus a 3° gap must not cross another open window's (vertical extent includes the control row).
- **Moving keeps the grab point (D110).** When you pick a window up, the offset between your gaze and the window is kept, so the part you grabbed (usually the move bar) stays under the reticle; the window does not jump to centre itself on your gaze. Same for the Move tool on any point of a window.
  - The held window draws in front of everything it passes over.
  - Hold still ~0.8 s to drop (the reticle ring shows the countdown). **If you drop it on top of another window, it slides to the nearest free slot.**

## Launcher (D111)

- Opened from the first button in the dock's app strip; it is part of the **world layer** but opens **where you're looking**.
- **Open windows fade to ~10%** and stop responding while it's open, so the launcher never sits in a pile of windows.
- A grid of round app icons (no glass slab behind them), 6 per row, plus a small connection chip (laptop icon + green dot). Names only on gaze (D106).
- Opening an app closes the launcher and places the app where the launcher was (free-slot rule). Opening an app that's already running brings its window there; a minimized one is restored there.
- Mac apps from the host and built-in apps (Cinema, Environments) share one grid in v1.

## Dock (D112)

```
[ Select Scroll Move Menu Keys Pause ⋯ ]   [ ⊞  app• app• app◦ | ⚙︎ ]
```

- Left: the tool strip (D62). Right: **launcher button, running apps, Control Center button**.
- **Running apps** show a dot: bright = window open, dim = minimized. Dwell an app: restore it if minimized, otherwise bring its window to a free slot in front of you.
- Closing a window removes its app from the dock.

## Control Center (D113)

User layer, ~12° below the horizon, slightly closer than windows (0.95 m). Windows dim to ~30% while it's open.

| Row | Content |
| --- | --- |
| 1 | Mac connection tile (laptop, green dot, device name) · headset input mode (D66) · recenter |
| 2 | Input mode segmented control: dwell · click · both (D60) |
| 3 | Dwell speed: − slider + and the value (0.5–1.2 s) |
| 4 | Environments (round swatches) · battery |

A **Settings** button (gear, row 4) opens the Settings panel, also reachable from the phone's in-hand screens. The display settings come from spike S3:

| Setting | Options | Default |
| --- | --- | --- |
| Text size (D134) | about 80%–150%; scales body, secondary and the 0.9° floor together, and the Mac windows reflow to match | 100% |
| Display quality (D135) | Battery 1.0× · Balanced 1.3× · Sharp 1.6× eye images; heat steps down from here | Balanced |
| Viewer (D136) | Scan QR · built-in profiles · fine-tune field of view, lens spacing, screen-to-lens distance (live preview) | scanned, else generic wide |

## Gaze keyboard (D114)

- Layout: a text preview capsule and **three word predictions** on the top row; QWERTY rows of 64×56 px keys (~4° × 3.5°); bottom row: hide-keyboard, space, return (accent).
- **When the keyboard opens, windows rise ~10°** and the dock drops ~4.5°, so the keyboard covers nothing and the field you're typing into stays visible above it.
- Key dwell ~450 ms, scaled by the dwell speed setting.

## Notifications (D115)

A small capsule at the top centre of the user layer (~21° up): app icon, title, one line. It fades after ~10 s unless you're looking at it; dwell opens the item.

## Environments (D116)

v1 ships three pre-baked skyboxes: **night lake** (default), **dusk** and **day**, switched from Control Center or the Environments app. Cinema dims the environment to ~30% while its window is open.

## Next

- Turn these values into the Compose theme (`shared-ui`) and renderer constants when Phase 4 starts.
- Validate sizes, colours and the reticle halo on the iPhone 11 in a viewer (spike S3).
- First-run setup and error states: [first-run-and-errors.md](first-run-and-errors.md) (D118–D126).
