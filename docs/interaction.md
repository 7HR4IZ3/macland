# Sensors and interaction

How you point, select, scroll, drag and type. **Gaze and dwell are the primary input**; everything else is optional and layered on top.

Status: **decided** (see [decisions.md](decisions.md), D56–D69). v1 scope: D56–D63, D66, D67, D69. Later: D64 (hand pinch), D65 (voice commands), D68 (head gestures).

## One input state machine (D56)

All interaction logic lives in **shared Kotlin**:

```
head pose · physical click · Mac mouse/keyboard · (later: pinch, voice)
                     ↓ normalized into
   hover · select · context · scroll · drag (start/move/end) · text · system (recenter, pause…)
                     ↓ routed to
   target under the reticle or cursor (world layer / user layer element)
                     ↓
   Mac action (channels lane 0, with instant prediction, D32) or local UI change
```

Both platforms behave identically, and the whole thing can be tested without a headset.

## Head tracking (D57)

| Mode | Source | Camera | Use |
| --- | --- | --- | --- |
| **3DoF (default)** | Cardboard SDK head tracker (gyro + accelerometer, predicted) | Off | Everyday use; cool, light on battery |
| 6DoF (opt-in) | ARKit / ARCore | On | Room anchors, walking around; costs heat |

## Gaze and reticle (D58)

- Gaze ray from between the eyes along the head's forward direction.
- **Readable everywhere (D107):** the ring and dot have a dark halo; hovered controls brighten but never turn solid white, so the dwell ring always shows.
- **One Euro filter** on the ray: low jitter when still, responsive when moving fast.
- **The reticle sits on the surface it hits**, not at a fixed depth (otherwise it doubles in stereo).

## Targeting (D59)

- **Snap** to the nearest interactive element within ~1.5°.
- **Hysteresis:** switch only when a neighbour is clearly closer, so highlights don't flicker.
- Small targets get enlarged hit areas (D37). **Plain text and empty space never snap**, so you can read freely.

## Dwell, the primary input (D60)

**Dwell = apply the current tool to whatever the reticle is on.** Default tool: Select.

Safeguards against accidental activation:

- **Only interactive elements dwell.**
- **Adaptive timing:** ~600 ms large targets, ~800 ms normal, ~1.2 s + confirm for destructive actions; **~500 ms in the dock** (safe targets).
- **Grace period:** a ~150 ms wobble off the target doesn't reset the ring.
- **Cooldown:** after firing, look away before the same target can fire again.
- **Modes** (setting): Dwell only · Click only · **Both** (default).

## Built-in actions, no dock trip (D61)

| You look at… | Dwell does |
| --- | --- |
| Button, toggle, menu item, link | Press |
| List row / file | **First dwell selects; a second dwell on the same selected row opens it** (double-click) |
| Text field | Focus it (Mac focus too, D42) and open the keyboard |
| Scrollable area | Top/bottom **edge zones** scroll while gazed, faster further in |
| Panel move bar | **Pick up the panel**: it follows your gaze, keeping the point you grabbed under the reticle (D110); hold still ~0.8 s to drop; dropped on another window, it slides to a free slot |
| Panel resize button (bottom-right) | Resize, same way |
| Close / minimize buttons (bottom-left) | Close the Mac window / minimize to the dock (D108) |
| Slider / stepper handle | **Adjust mode:** handle follows gaze along its track; holding still sets the value (set via AX, no simulated drag) |

## Dock tools (D62)

The dock (user layer, ~30° below the horizon) has a tool strip on the left and apps on the right:

```
[ Select  Scroll  Move  Menu  Keyboard  Pause  ⋯ ]  ·  [ Launcher  app  app  app ]
```

| Tool | Your next dwell… |
| --- | --- |
| **Select** | Default: presses things |
| **Scroll** | Drops an anchor in a scrollable area; then **joystick**: look above/below/beside the anchor to scroll that way, further = faster, small dead zone. Look back at the anchor to stop. |
| **Move** | Picks up anything draggable (panel, slider, list item, file, selected text); it follows your gaze; hold still to drop, or look at the ✕ chip beside the reticle to cancel |
| **Menu** | Opens the context menu on the target (right-click) |
| **Keyboard** | Opens/closes the gaze keyboard and dictation |
| **Pause** | **Turns dwell off everywhere except the dock**, for reading or watching; dwell Pause again to resume |
| **⋯ More** | **Lens** (2× magnifier where you dwell next, replaces dwell-hold in D46), **Back** (Escape: closes menus and sheets), **Recenter**, **Double-click** (for apps that need a real one) |

- **One-shot / sticky:** dwell a tool once → one action, then back to Select. Dwell it again (or the 🔒 chip) → sticky.
- **Feedback:** the reticle changes shape per tool and target (dot, move arrows, resize arrows, I-beam, scroll direction, menu, magnifier, amber pause bars; see D117 in [ui-design.md](ui-design.md)); the active tool is highlighted in the dock; a label shows briefly beside the reticle on change.
- **Escape hatches:** dwell Select any time; non-Select tools **time out after ~10 s** unused.

## Physical buttons (D63, D69)

**No Cardboard viewer button.** Physical buttons are optional extras:

| Input | Android | iOS |
| --- | --- | --- |
| Bluetooth clicker / gamepad | ✓ | ✓ |
| Volume buttons | ✓ key events | **Only while the camera is already running** (6DoF or hand tracking): `AVCaptureEventInteraction` delivers no events without an active capture session. The volume-change (KVO) workaround is not used: it actually changes the volume. |

- **One volume button (or clicker press) = click:** applies the current tool immediately, skipping the dwell.
- **Volume up + down together = recenter** (D69): sets "forward" to where you're looking now and brings the focused panel and the user layer in front of you.
  - Both presses are handled on **release**: if the two were down together (within ~150 ms of each other), it's a recenter; otherwise a click. No added delay for single presses.
  - On iOS this needs the camera running (see above). Other ways to recenter: Mac shortcut (D67), the dock's ⋯ → Recenter, a gamepad button.
- Many cheap Bluetooth VR remotes send volume key presses, so the same handling covers them.

## Mac keyboard and trackpad: headset input mode (D66, D67)

A mode of the Mac host app (menu bar toggle or hotkey) that **locks the Mac's mouse and uses the Mac's keyboard and trackpad to control the headset.**

### Locking

- The host hides the cursor and detaches it from mouse movement (`CGAssociateMouseAndMouseCursorPosition(false)`), and an **event tap** captures mouse, trackpad and VR shortcut events so they don't reach the Mac desktop.
- Captured input is sent to the phone as **local input messages** (pointer deltas, buttons, scroll, gestures) on the high-priority Mac → phone lane (see [channels.md](channels.md)). The phone hit-tests and routes them like any other input (D56).
- The host's own synthesized events (action router fallbacks, part 7) are tagged so the tap ignores them.
- **Exit:** the toggle hotkey, or **hold Esc for 1 s** (always works).

### The pointer in the headset

- A **cursor that lives on panel surfaces** and moves across them as if they were monitors arranged around you. It stays where you leave it; turning your head doesn't move it.
- If it's out of view, a small arrow at the edge of your view points to it. **Shake the mouse** to bring it to where you're looking.
- While the cursor is in use, **dwell is suspended** (no accidental activations); it resumes a few seconds after the mouse goes idle.

| Mac input | Headset action |
| --- | --- |
| Move | Move the cursor across panels |
| Click | Select (current tool) |
| Right-click / two-finger click | Menu |
| Two-finger scroll | Scroll the area under the cursor (native scroll deltas) |
| Click-drag | Move (panels, sliders, list items) |
| Pinch (trackpad) | Lens / zoom |

### Keyboard

- **Typing passes straight through to the real Mac app** that has focus (Mac focus follows your selection, D42), so text input stays native.
- **VR shortcuts use ⌃⌥** and are swallowed by the tap:

| Shortcut | Action |
| --- | --- |
| ⌃⌥ Space | Launcher |
| ⌃⌥ ← / → | Focus previous / next panel |
| ⌃⌥ R | Recenter |
| ⌃⌥ P | Pause / resume dwell |
| ⌃⌥ W | Close the focused panel's window |
| ⌃⌥ M | Toggle headset input mode |

(Shortcut set to be finalized; configurable later.)

### Permissions

The event tap needs Accessibility permission (already required) and Input Monitoring for keyboard events.

## Text input, best first (D66 + earlier I10)

1. **Mac keyboard:** native, via Mac focus (works with or without headset input mode).
2. **Dictation:** on-device speech recognition; text inserted as an action.
3. **Gaze keyboard** (user layer, D40): QWERTY, big keys, ~450 ms dwell per key, **three word predictions**. Opens when a text field is focused and no physical typing happened recently. Windows rise ~10° while it's open so it covers nothing (D114, [ui-design.md](ui-design.md)).
4. Dasher-style gaze typing: later.

## Later

- **Hand pinch (D64):** rear camera (Vision on iOS, MediaPipe on Android, 15–30 Hz downscaled); look-and-pinch to select, pinch-drag to scroll and move, pinch-spread for the lens. Opt-in: needs a viewer with a camera cutout, adds heat, and raised hands tire.
- **Voice commands (D65):** push-to-talk (dock mic button or controller); "press Send", "scroll down", "open Safari", "close window", "move this left", "type …"; labels from the AX tree.
- **Head gestures (D68):** nod/shake, only in confirmation dialogs.

## Comfort settings

Dwell timing, reticle size and colour, snap strength, seated/standing, reduced motion, which inputs are enabled.
