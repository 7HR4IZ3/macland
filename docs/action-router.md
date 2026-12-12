# Action router

The Mac side of every interaction: take an action from the phone, find the real element, and make it happen in the app.

Status: **decided** (see [decisions.md](decisions.md), D70–D78).

```
lane 0 action {seq, window, node, rev, type, args}
      ↓
resolve target (ID map → keyed re-match → target_gone)
      ↓
per-app queue (ahead of background reads)
      ↓
AX action  ──(unsupported)──►  next fallback  ──►  synthesized event (last resort)
      ↓
ack {seq, ok | busy | target_gone | error} on lane 1  →  real result arrives as a patch (after-action checks, D22)
```

## 1. Resolving the target (D70)

- Each action carries `{seq, window, node ID, revision seen}`.
- **Node ID → live `AXUIElementRef`** via Capture's ID map (D23).
- If the reference is stale (`invalidUIElement`), re-read the parent and try the keyed match.
- Still not found → **`target_gone`**. Never act on whatever now occupies that spot (D32).

## 2. Action mapping (D71)

Accessibility first; synthesized mouse/keyboard events only as the last resort.

| Action | First choice | Fallbacks, in order |
| --- | --- | --- |
| Press | `AXPress` | `AXConfirm` / `AXPick` / set `AXSelected` → synthesized click at element centre |
| Open (double-dwell) | `AXOpen` | synthesized double-click |
| Set value (slider, field) | set `AXValue` | `AXIncrement` / `AXDecrement` steps → synthesized keystrokes |
| Focus (text field) | set `AXFocused`, `AXRaise` the window, activate the app | synthesized click |
| Menu | `AXShowMenu` | synthesized right-click |
| Scroll | set the scroll bar's `AXValue` | synthesized scroll wheel at the element |
| Type text | insert via `AXSelectedText` / `AXValue` (with range) | **synthesized Unicode keystrokes** (always for secure fields) |
| Close / minimize | window close button `AXPress` / set `AXMinimized` | ⌘W / ⌘M keystrokes |
| Resize to budget (D38) | set `AXSize` / `AXPosition` | none |
| Drag within a window | synthesized mouse down → move → up | none |
| Drag between apps | **Later** (D78) | |

## 3. Synthesized events (D72)

- Only on **visible, unobstructed, on-screen** elements: the router **raises the window first** and checks the element isn't covered (window list z-order + element frame).
- In headset input mode (D67): **restore the real cursor position** afterwards, and **tag our own events** (event source user data) so the input tap ignores them.
- **Every fallback use is logged** (app, action, fallback step). The log shows which apps need per-app adapters.

## 4. Focus and activation (D73)

- Keep Mac focus changes minimal (D42). **Presses don't activate the app**; `AXPress` works on background windows in most apps.
- **Activate the app only** when focusing a text field (needed for typing) or when a synthesized-event fallback needs it.

## 5. Ordering and concurrency (D74)

- Actions run on the **same per-app serial queue as reads** (D21), in `seq` order, and **jump ahead** of background re-reads.
- Keystrokes stay strictly ordered. Actions on different apps run in parallel.

## 6. Acks and errors (D75)

The ack goes out as soon as the AX call returns (D32); the visible outcome follows as a patch.

| AX result | Router response |
| --- | --- |
| `success` | `ok` |
| `actionUnsupported` / `attributeUnsupported` | try the next fallback; `error(unsupported)` when none left |
| `cannotComplete` (timeout, ≈ 1 s for actions) | `busy`; the phone rolls back its prediction. **P18 proposes `ok` instead**, and the Phase 2 host already does that: the press usually still happens (Calculator's All Clear blocked > 1 s and took effect), and the next patch shows the real state either way |
| `invalidUIElement` (after re-match fails) | `target_gone` |
| anything else | `error(reason)` |

## 7. Window resize budget (D76)

- When a window goes to full detail: **save its original frame to disk**, then resize to the panel budget (D38).
- **Restore** when the window leaves full detail, on disconnect, on host quit, and **on next launch after a crash** (that's why it's on disk).
- Opt-out per app.
- From spike S5 ([scene-layout.md](scene-layout.md#spike-s5-how-apps-reflow-when-resized-2026-12-10)): apps enforce their own minimum width, so read the frame back after resizing (D127); give resizes a timeout of about 1 s or more, since Xcode once timed out at 1 s and resized anyway; and re-snapshot the window after its tree settles (0.25–0.9 s native, 2–3 s for web pages).

## 8. Safety (D77)

- **Rate limit:** ≤ ~20 actions/s per app, so a glitch can't run away.
- **Excluded apps** (D27) accept no actions.
- **Secure fields** accept keystrokes only.
- **Destructive actions** are confirmed on the phone (D60); the router double-checks against a list of risky labels ("Delete", "Erase", "Quit", "Don't Save", "Move to Bin", …) and rejects unconfirmed ones with `error(needs_confirm)`.

## Phase 2 implementation (2026-12-11)

- **Fallback chains** (`host/Sources/MLRouter/Router.swift`): press → select (rows, cells, tabs) → `AXPick` → `AXPress` → `AXConfirm` → click; open → `AXOpen` → `AXPress` → double click; focus → `AXFocused` → click; menu → `AXShowMenu` → right click; scroll by points → scroll wheel; close and minimize → ⌘W / ⌘M. A step that answers `unsupported` or an AX error passes to the next; `target_gone` stops the chain.
- **Pointer actions in pixel mode** (D138): `ACTION_TYPE_POINTER` clicks at a window point for regions with no control in the tree (web content, custom views, cells without actions). Phases click, double click and right click; down/move/up (dragging) answer `unsupported` for now. The window's frame comes from the window server at that moment, and the same rules as the other synthesized events apply (window raised, point visible). Clicks at the same spot (±4 pt) within 0.5 s count up (click state 2 = double click), as with a real mouse, because synthesized events aren't counted by the system. `TYPE_TEXT` on the window node sends keystrokes to whatever has focus, one event per character (key-handling apps such as Calculator take only the first character of a longer event); `\n`, `\t`, backspace (U+0008), forward delete (U+007F), escape and AppKit's arrow characters (U+F700–F703) go as their keys. Not logged as fallbacks: in pixel mode they're the normal path. `macland-host probe` takes `@x,y` (pointer click) and `keys:TEXT` steps to check them.
- **Synthesized events** (`Synth.swift`): the window gets `AXMain` and `AXRaise`, the app `AXFrontmost` (only if it isn't already in front). `NSRunningApplication.activate()` isn't used because it blocks for about a second in a process without an AppKit run loop. The element's centre must be on a display and show our window: the first on-screen window, front to back, that contains the point must be ours. Events carry the tag `0x4D4C4E44` ("MLND") in the event source user data, and the cursor goes back where it was. Every use is logged as `fallback: <app> <action> → <step>`, without labels.
- **Secure fields** take keystrokes only: focus, ⌘A when replacing, then Unicode keystrokes in chunks of up to 20 UTF-16 units.
- **Safety:** 20 actions/s per app with a burst of 20 (token bucket; `rate_limited`); actions on excluded apps get `excluded`; a press, open or confirm on a control whose label starts with a destructive word ("Delete…", "Move to Trash", "Don't Save", …) gets `needs_confirm` unless the action has `confirmed`.
- **Checked** on Calculator with `ML_FORCE_SYNTH=1`, which skips the AX steps of presses: 7 × 6 = 42 by synthesized clicks alone, about 70 ms per click, with Calculator starting in the background.

### Resize budget (2026-12-11)

- `host/Sources/MLRouter/Resize.swift` and HostCore's "Resize budget" section. A window is resized when it has a full-detail viewer with a budget; with several viewers the widest budget wins, so nobody gets less than they asked for.
- Before the first resize the original frame goes to `~/Library/Application Support/MACLand/frames.json` (0600; window ID, pid, bundle ID and frame, no titles). The host asks for the budget (with a 2 s timeout) and records what the window reports (D127).
- Restoring: when the last viewer leaves (a parked session keeps the size until it expires, so a resume doesn't reflow twice), on SIGINT/SIGTERM, and at the next start for frames left by a crash, if the window is still open in the same process. A window whose size changed on the Mac since our resize is left as it is.
- Opt-out (D128): `HostOptions.keepSize` (Slack built in), `serve --keep-size APP,…`; `serve --no-resize` turns it off.
- Checked on a Finder window: `desktop-sim --budget 600x400` → 600×400, SIGTERM → back to 920×436; `--budget 640x0` then `kill -9` → the next start restored it.

## 9. Later (D78)

- **Drag between apps:** needs both windows visible and unobstructed on the real screen, so it waits for a strategy (temporary window arrangement or a virtual display).
