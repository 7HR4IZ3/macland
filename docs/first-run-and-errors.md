# First-run setup and error states

Status: **decided** (D118–D126, 2026-12-10). Builds on pairing (D79), the protocol's `HostState` (D91–D96) and the UI design (D105–D117). Error states are shown in the [kitchen sink](../design/kitchensink/) (state menu, flask button).

## First-run setup (D118–D120)

### On the phone, in your hand (D118)

Flat Compose screens, before the phone goes into the viewer.

| Step | Screen | Notes |
| --- | --- | --- |
| 1 | **Welcome** | One screen: you need the Mac app and a viewer. Secondary path: **"No Mac? Try Home and Cinema"** skips to step 5 (standalone, D85–D90). |
| 2 | **Get the Mac app** | Short link + QR code to the download. Waits on the next screen until a host appears. |
| 3 | **Pair** | The Mac shows a QR code (D79); the phone scans it. Fallback: the 6-digit code. Success shows the Mac's name. |
| 4 | **Viewer** | Scan the QR code printed on the Cardboard viewer for its lens profile, or **Skip** for the generic wide profile (60° per side; D136). Changeable later in Settings → Viewer (scan, built-in profiles, fine-tune). |

### In the headset (D118)

| Step | What happens |
| --- | --- |
| 5 | **Insert the phone:** stereo view with alignment marks; it continues by itself once the phone is still in the viewer for ~2 s. |
| 6 | **Recenter:** "Look straight ahead"; held for ~2 s sets the centre. |
| 7 | **Tutorial (~1 minute, skippable):** rest your gaze on a dot → pick a dock tool → move a window by its bar. **Skip** is always on screen. Replay it from Control Center. |
| 8 | **Home:** the Mac's windows (or Home and Cinema in standalone). |

### Permissions, just in time (D119–D120)

**On the Mac (D119):** the host's first window is a checklist that **ticks itself** as each permission is granted (it polls, no restart needed). Each row has an *Open Settings* button.

| Permission | When it's asked | Without it |
| --- | --- | --- |
| **Accessibility** | First run, required | Nothing can be streamed; the phone shows *Needs Accessibility* (`HOST_CONDITION_NEEDS_ACCESSIBILITY`). |
| **Screen Recording** | First run, optional | Images, video and canvases show placeholders; everything else works. |
| **Input Monitoring** | The first time you turn on headset input mode (D67) | Headset input mode is unavailable. |

**On the phone (D120):** before iOS shows the **Local Network** and **Camera** prompts, one short screen says why (find your Mac on Wi-Fi; scan the pairing code). If a permission was denied, the screen explains how to turn it on and opens Settings. Camera denied → the 6-digit code still works.

## Error states (D121–D126)

### Rules (D121–D122)

- **Timing (D121):** under **1 s**, show nothing (resume tokens make short drops invisible, D33). **1–3 s:** a subtle sign only (a spinner badge, a dimmed window). **Over 3 s:** an explicit message.
- **Never lose your place (D122):** affected windows **freeze on their last frame and dim**; nothing disappears or rearranges. When the problem clears, they undim in place.
- **One action per message**, dwellable, plus at most one secondary action. Short plain text is allowed here: errors are where text is needed (D106).
- Messages never blame the user and never show error codes (codes go to the debug overlay).

### Where each kind of problem shows (D123)

| Scope | Examples | What you see |
| --- | --- | --- |
| **One window** | App not responding (D21), window excluded for privacy, window closed on the Mac | That window **dims with an icon badge**. After 3 s a small capsule on it: *"Waiting for Mail"* / *"Hidden on your Mac"*. Excluded windows keep a lock icon and no content. |
| **The Mac** | Asleep, locked, permission removed, streaming paused (D27) | A **banner capsule at the top of the user layer**, all Mac windows dimmed. *Mac asleep → **Wake Mac***; *Mac locked → "Unlock your Mac to continue"* (no action: a locked Mac can't be unlocked from the headset); *Permission removed → "Allow Accessibility on your Mac"*; *Paused → **Resume*** (if paused from the phone). |
| **The connection** | Wi-Fi dropped, host quit, Mac rebooted | Windows freeze; a **"Reconnecting…" ring** in the banner. After **15 s**, a card in front of you: **Retry** · **Go to Home**. Home keeps working; the Mac windows come back when the host does. |
| **The phone** | Overheating, low battery, head tracking drift | **Heat:** quality steps down silently (D52); only *critical* shows *"Phone is hot: streaming paused"*. **Battery:** banner under **15%**; under **5%** it suggests taking the phone out. **Drift:** a recenter hint. |
| **An action** | Target gone (D71), rate limited, rejected | **The reticle shakes** briefly and the prediction rolls back (D34). No popup; repeated failures on one window turn into a window-level state. |

### Wake and lock (D124)

- **Wake Mac** sends a **Wake-on-LAN** packet to the host's network interfaces (learned at pairing, `Welcome.wake_macs`), then waits for Bonjour. The Mac must have *Wake for network access* on; the Mac's first-run checklist suggests it.
- A **locked** Mac shows the banner only. Unlocking from the headset is deliberately not supported.

### Reconnect (D125)

1. 0–1 s: nothing (resume token, replayed patches).
2. 1–3 s: windows dim slightly, ring in the banner.
3. 3–15 s: banner text *"Reconnecting to MacBook Air…"*.
4. After 15 s: the card with **Retry** (try now, then keep trying) and **Go to Home**.
5. On success: windows undim in place; nothing moves.

### Phone conditions (D126)

| Condition | Threshold | UI |
| --- | --- | --- |
| Thermal fair/serious | OS state | None (step-down, D52) |
| Thermal critical | OS state | Banner, streaming paused until it cools |
| Battery low | < 15% | Banner, once |
| Battery very low | < 5% | Banner: suggest taking the phone out |
| Tracking drift | Yaw drift detected or recenter not done for long | Recenter hint (one dwell) |

## Protocol changes

Added to `Welcome` before 1.0 ships (additive, D96):

- `string host_name = 11;` the Mac's name for pairing and messages.
- `repeated bytes wake_macs = 12;` hardware addresses for Wake-on-LAN (D124).
