# Scene and layout

Where things live in space, how big they are, and how a Mac window becomes spatial UI.

Status: **decided** (see [decisions.md](decisions.md), D37–D46). Comfort numbers are starting points to validate on the iPhone 11.

## The constraint that shapes everything: legibility

- In a Cardboard viewer each eye gets ~896 px across ~85–90°: about **10 pixels per degree** (Vision Pro: ~34).
- Readable text needs a capital letter ~9–10 px tall, so **body text must be ~1.3° tall**.
- At that size, 13 pt Mac text needs ~10 pt of window width per degree: **a 1000 pt wide window would span ~100°**, more than the whole field of view (comfortable reading zone ≈ 60°).

So Mac windows can't be shown 1:1. Three tools combine (D38–D39, D42):

1. **Resize the real Mac window** (the AX API can set `AXSize`) to a panel budget of ~600 pt wide at readable scale, so **the app reflows itself natively**. Original sizes are restored on disconnect; opt-out per app.
2. **Split into panels** in spatial mode: sidebars and inspectors become their own panels.
3. **Focus lens:** the dock's Lens tool (or pinch) magnifies dense or pixel areas 2×.

### Spike S5: how apps reflow when resized (2026-12-10)

Measured with `tools/reflow-check` on the dev Mac (M1 Air, macOS 27): each app's focused window resized through `AXSize` to 800, 600 and 480 pt wide (height kept), screenshotted, then restored. Every window was restored exactly.

| App | Narrowest it allows | Reflow | Notes |
| --- | --- | --- | --- |
| Safari (Wikipedia article) | 574 pt | **Excellent** | The page switches to its mobile layout. Re-layout takes 2–3 s before the tree is stable. |
| Finder (icon view) | 516 pt | **Good** | The icon grid drops to two columns; the sidebar stays. |
| Notes | 701 pt | **Good**, but above the budget | The three columns narrow. |
| Xcode (project, no editor open) | ≤ 480 pt | Good at 600; **clips the navigator** at 480 | |
| System Settings | 736 pt, fixed | n/a | Can't be resized; 736 pt is already close to the budget. |
| Slack | 668 pt | **Poor** | Doesn't reflow: the message pane is cut off at the right even at 800 pt. Chromium reports clipped frames, so AX shows no overflow; only a screenshot reveals it. |

- **Apps set their own minimum width**, often above 600 pt. The host should ask for the budget and accept whatever frame the window reports (D127).
- **Toolbar controls leave the AX tree** as a window narrows: they move into a "more toolbar items" `AXPopUpButton` (Finder 15 → 6 controls, Xcode 41 → 31, Notes 16 → 12, Safari 15 → 12). Pressing it opens an `AXMenu` with the hidden items and their submenus, so the host can stream them as a menu (D129).
- **Resizing is fast; settling isn't always.** The `AXSize` call returns in 1–185 ms; the tree settles in 0.25–0.9 s for native apps and Slack, and 2–3 s for Safari while the page re-lays-out. Xcode once returned a timeout (`-25204` at a 1 s limit) and resized anyway. Treat the post-resize tree as a fresh snapshot after settling.
- **Some apps don't reflow** (Slack, and Xcode below ~600 pt): they need the per-app opt-out (D128), a wider budget, or a hidden sidebar.

## Units and comfort numbers (D37)

Layout uses **degrees and metres**, never pixels.

| Quantity | Starting value |
| --- | --- |
| Body text height | ≥ ~1.3° (secondary ≥ 1.0°; nothing below the 0.9° floor, D134; all scaled by Settings → Text size) |
| Selectable target | ≥ ~3° (smaller controls get an enlarged hit area so they still snap) |
| Default panel distance | ~1.3 m (comfortable range 0.8–2.5 m) |
| Modal offset | ~0.2 m closer than its parent |

## Two kinds of space (D40)

| Layer | What's in it | How it moves |
| --- | --- | --- |
| **World layer** (normal views) | App windows, native app panels, launcher | Stays put: fixed on the cylinder around you (3DoF) or anchored in the room (6DoF). You turn your head to look at it. |
| **User layer** (follows you) | Dock, pop-up keyboard, notifications, control center | **Comes with you.** Follows your position and, with a slight lag, the direction you face. |
| **Head-locked** | Reticle and dwell ring only | Rigidly fixed to your head. |

### How the user layer follows (lazy follow)

- **Position:** follows your head's position (6DoF), so it stays with you as you move around.
- **Direction:** follows your **body heading**, not every head turn. When you turn more than ~25–30° for more than ~0.5 s, the layer eases round to your new heading over ~300 ms.
- **Height:** fixed relative to the horizon, not to where your head points. That's why looking down reveals the dock and looking up reveals control center.
- **Freezes while you use it:** while your gaze is on a user-layer element, it stops following.

Why not lock these rigidly to the head: the reticle is head-locked, so a head-locked dock or keyboard would move with the reticle and **you could never aim at a key**. Rigid head-locked UI is also a leading cause of discomfort. Lazy follow keeps them always nearby but still targetable.

| Element | Placement in the user layer |
| --- | --- |
| Dock | Strip ~30° below the horizon, centred on your heading |
| Pop-up keyboard | Appears ~20–25° below eye level in front of you when a text field gets focus; dismissed when focus leaves |
| Notifications | Top-left of your heading (~20° up, ~20° left), shown briefly, then moved to the notification list |
| Control center | ~35° above the horizon (look up) |

## Scene structure

```
world
 ├─ environment (skybox / passthrough)
 ├─ world layer: room anchors (6DoF) or cylinder around you (3DoF)
 │   ├─ panels (Mac windows, native apps, launcher)
 │   │   ├─ ornaments (toolbars, tabs, status)
 │   │   └─ modals (sheets, popovers, menus)
 ├─ user layer (lazy follow): dock, keyboard, notifications, control center
 └─ head-locked: reticle, dwell ring
```

## World-layer placement (D41)

- **3DoF (default on the iPhone 11):** panels sit on an invisible **cylinder around you** (radius ~1.3 m), fixed in yaw. Recenter brings the focused panel in front of you.
- **6DoF (ARKit):** panels anchored in the room, layouts saved per room (ARKit world maps).

## Window manager (D42)

- **New windows** open beside the focused panel, in the nearest free space on the cylinder. **Windows never overlap by default** (D109): opening, restoring or summoning a window uses the nearest free slot (angular extent + 3° gap).
- **Move** by grabbing the panel's move bar (along the cylinder); the grab point stays under the reticle (D110), the held window draws in front, and a window dropped on another slides to the nearest free slot. **Push/pull** to change distance, **resize** from the corner button.
- **Window controls** below each window: close, minimize, move bar, resize (D108, [ui-design.md](ui-design.md)).
- **Two kinds of focus:**
  - **Gaze focus** (which panel you're looking at) drives the detail level (D9) and the target of voice commands.
  - **Mac focus** changes only when you interact, so looking around doesn't keep raising windows on the Mac.
- **Minimize** → dock (running apps show an open/minimized dot, D112). **Close** → the real close action on the Mac.
- **Overlays clear the way:** the launcher fades windows to ~10%, Control Center dims them to ~30%, and the gaze keyboard raises them ~10° (D111, D113, D114).
- **Layouts remembered** per room and per app.

## Spatial rules (D43)

Declarative rules over the component tree:

| Mac pattern | Spatial result |
| --- | --- |
| Toolbar | Ornament above or below the panel, gaze-sized targets |
| Tab group | Ornament tab strip |
| Sidebar (narrow first pane of a split with a list/outline) | Own panel to the left, angled toward you |
| Inspector (narrow last pane of a split) | Own panel to the right |
| Sheet / dialog | Modal panel 0.2 m closer; parent dims |
| Popover / menu | Floats beside its anchor element, large items |
| Menu bar | App menu ornament, on demand |
| Progress / status | Chip ornaments |

- **Per-app adapters** override the defaults: small rule files that contributors can own.
- **Faithful mode ships first** (confirms proposal P5): same scene, rules off, and each window looks like the Mac window (D137).

## Depth and hover (D44)

- **Gaze hover:** the element under the reticle lifts slightly and brightens.
- **Depth only for meaning:** modals in front, ornaments slightly forward. No decorative depth.

## Performance budget (D45)

- **4–6 panels at full detail** on the iPhone 11; the rest drop to `summary` (D9).
- **Panel texture resolution follows apparent size**, so far or small panels cost fewer pixels.

## Focus lens (D46)

- The **Lens tool** in the dock (or pinch-spread, when pinch is on) opens a 2× lens over dense content or pixel regions; looking away closes it. (Amended by D62: a 1 s dwell-hold would clash with dwell-to-press.)
