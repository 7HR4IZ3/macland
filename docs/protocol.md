# Protocol details and versioning

The exact vocabulary of the wire protocol and how versions stay compatible. The schemas live in [`proto/`](../proto/README.md).

Status: **decided** (see [decisions.md](decisions.md), D91–D96). Builds on [data-model.md](data-model.md) and [channels.md](channels.md).

## Component kinds (D91)

`Kind` is one byte on the wire.

| Group | Kinds |
| --- | --- |
| Structure | `WINDOW`, `GROUP`, `SCROLL`, `SPLIT`, `TOOLBAR`, `MODAL`, `WEB_AREA` |
| Text | `TEXT`, `LINK`, `IMAGE` |
| Controls | `BUTTON`, `TOGGLE`, `RADIO`, `POPUP`, `COMBO_BOX`, `SLIDER`, `STEPPER`, `PROGRESS`, `DISCLOSURE` |
| Input | `TEXT_FIELD`, `TEXT_AREA`, `SECURE_FIELD` |
| Collections | `LIST`, `TABLE`, `OUTLINE`, `ROW`, `CELL`, `COLUMN_HEADER` |
| Navigation | `TABS`, `TAB`, `MENU_BAR`, `MENU`, `MENU_ITEM` |
| Fallback | `OPAQUE` |

- **`variant`** distinguishes kinds of the same thing: `MODAL` (sheet, dialog, popover, alert), `BUTTON` (push, toolbar, close, minimize, zoom, help), `TEXT` (title, heading, body, caption).
- **`level`**: heading level or outline depth.
- **Unknown kinds** fall back to `GROUP` (with children) or `OPAQUE` (without).

The AX role → kind mapping table in [semantic-streaming.md](semantic-streaming.md) maps onto these.

## Flags (D92)

`uint32` bitfield, **most common flags in the lowest bits** (bits 0–6 = 1 byte, 0–13 = 2 bytes):

| Bits | Flags |
| --- | --- |
| 0–6 | `DISABLED`, `FOCUSED`, `SELECTED`, `CHECKED`, `EXPANDED`, `EDITABLE`, `NEEDS_PIXELS` |
| 7–13 | `MIXED`, `EXPANDABLE`, `BUSY`, `SCROLL_X`, `SCROLL_Y`, `MODAL`, `HAS_POPUP` |
| 14–21 | `REQUIRED`, `INVALID`, `VISITED`, `DEFAULT_BUTTON`, `CANCEL_BUTTON`, `DESTRUCTIVE`, `MULTILINE`, `SECURE` |

- `DISABLED` rather than "enabled", so the usual state is 0.
- `DESTRUCTIVE` is set by the host from the risky-label list (D77); the client requires confirmation (D60).

## Actions (D93)

`uint32` bitmask: `PRESS`, `OPEN`, `SET_VALUE`, `FOCUS`, `SELECT`, `INCREMENT`, `DECREMENT`, `SHOW_MENU`, `CONFIRM`, `CANCEL`, `RAISE`, `PICK`, `SCROLL_TO_VISIBLE`. Rare app-specific actions in `custom_actions`.

## IDs (D94)

- **Window ID = `CGWindowID`**: already unique and stable for the window's lifetime.
- **Node IDs:** one session-wide counter (D8).

## Messages (D95)

| Lane | Envelope | Messages |
| --- | --- | --- |
| 0 (phone → Mac) | `ActionLane` | `Action {seq, window, node, rev, type, arg, confirmed}` |
| 1 (Mac → phone) | `FastLane` | `Ack {seq, status, reason}`; headset input mode: `InputMode`, `PointerDelta`, `ButtonEvent`, `ScrollDelta`, `Gesture`, `ShortcutEvent` |
| 2 (both) | `ControlLane` | `Hello`, `Welcome`, `Goodbye`, `Ping`, `Pong`, **`HostState`**, `WindowList`, `WindowDelta`, `Subscribe`, `RowRange`, `TextRange`, `Resync`, `BlobRequest`, `BlobCancel`, `KeyframeRequest` |
| 3 (Mac → phone) | `PatchLane` | `Patch {window, base_rev, rev, ops, fonts, styles, acked_seqs}` |
| 4 (Mac → phone) | `SnapshotLane` | `Snapshot {window, rev, nodes, fonts, styles}` |
| 5 (Mac → phone) | `BlobLane` | `Blob {hash, format, size, data}` |
| 6 (Mac → phone) | `VideoLane` | `VideoFrame {window_id, seq, codec, keyframe, width, height, points_w, points_h, capture_us, data, corner_radius, tiles}` (pixel mode, D138/P21) |

Notes:

- **`HostState`** reports conditions the client turns into states and error screens: missing permissions, Mac locked or asleep, streaming paused, app not responding, window excluded.
- **`Patch.acked_seqs`** tells the client which actions a patch confirms, so predictions (D32) are replaced exactly.
- **Ack statuses:** `OK`, `BUSY`, `TARGET_GONE`, `NEEDS_CONFIRM`, `UNSUPPORTED`, `RATE_LIMITED`, `EXCLUDED`, `ERROR`.
- **Pings** carry the client's latest revision per window (D30).
- **Pairing and device auth (D79, P19):** `Hello.pair` (secret, device public key, device name) on the first connection; afterwards `Hello.auth_time_ms` + `Hello.auth_signature`. `Welcome.auth` (`AuthResult`) answers `OK`, `PAIRED`, `UNPAIRED`, `BAD_SECRET` or `BAD_SIGNATURE`. Details in [cross-cutting.md](cross-cutting.md#pairing-d79).
- **Pixel mode (D138, P21):** a client lists the codecs it decodes in `Hello.video_codecs` (with `CAPABILITY_VIDEO`); the host picks the first it supports (PNG tiles, H.264, JPEG). `Subscribe.video` asks for a window's pixels, and `Subscribe.max_fps` caps the frame rate. Frames have a per-window `seq`; a client that misses one sends `KeyframeRequest`. PNG tiles keep the window's alpha (so its rounded corners) and the display's colour profile; for H.264 and JPEG the client clips to `corner_radius`.
- **Panel budget (D38, D134, P22):** `PanelBudget {width_pt, height_pt}` in `Hello.panel_budget` is the default for every full-detail window; `ControlLane.panel_budget` updates it during a session (Settings → Text size), so windows reflow without reconnecting; `Subscribe.budget` overrides it for one window (a panel resized in the headset). Width 0 = don't resize; height 0 = keep the window's height. Added as new fields, a minor change (D96).

## Versioning (D96)

- **Protocol version `major.minor`**, currently **1.0**, exchanged in `Hello` / `Welcome`.
- Before 1.0 ships, fields may still be added to 1.0 itself (e.g. `Welcome.host_name` and `Welcome.wake_macs`, D118/D124).
- **Minor versions only add.** Protobuf ignores unknown fields; unknown kinds fall back; **field numbers are never reused**.
- **Major = breaking**, as a new package (`macland.v2`). **The host supports the current and previous major**, so a client that hasn't updated keeps working for one release.
- **Features by capability, not version:** optional features (styles, pixel patches, image formats, text edits, input mode, video) are used only when both sides list them.
- **Mismatch:** `Welcome.update_needed` names the side to update; the client shows "Update MACLand Host" or "Update MACLand", never a generic connection error.
- **Golden fixtures in CI:** encoded example messages from every release must still decode.

## Measured sizes

From encoding with the actual schemas:

| Message | Bytes |
| --- | --- |
| Button node in a snapshot | 27 |
| Text node, 30-character string | 50 |
| Patch: one toggle flipped | 18 |
| Press action | 14 |

These match the data-model estimates (~20–30 bytes per node, tens of bytes per interaction).
