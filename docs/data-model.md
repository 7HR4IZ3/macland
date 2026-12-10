# Data model

How a Mac window is described between host and client. Design goals: **light, fast, low bandwidth.**

The big idea: describe each window as a **flat table of small numbered nodes**, send **only what changed**, and only **for the panels you're looking at**. Most of the savings come from what we don't send, not from the encoding.

Status: **decided** (see [decisions.md](decisions.md), D7–D19). Sizes below are estimates until measured with `tools/ax-explorer`.

## Shape: flat node table

- Each window is a map `id → Node`.
- **Snapshots** send nodes in tree (pre-)order, each with a `child_count`, so parent links are implied and cost nothing.
- **Patches** use explicit `parent` + `index`.
- Each window has a revision number `rev`. A patch carries `base_rev`; if it doesn't match what the client holds, the client asks for a fresh snapshot.

## Node

| Field | Encoding | Notes |
| --- | --- | --- |
| `id` | uint32 varint | Host-assigned, session-scoped, never reused. Usually 1–2 bytes. |
| `kind` | enum (1 byte) | ~24 components (Button, Toggle, TextField, TextArea, Text, List, Row, Cell, Tabs, Menu, Slider, Image, WebArea, Group, Scroll, Split, Toolbar, Modal, …). Unknown → `Opaque`. |
| `flags` | uint32 bitfield | enabled, focused, selected, checked, mixed, expanded, editable, secure, busy, scrollable, modal, … |
| `actions` | uint32 bitmask | press, increment, decrement, show menu, confirm, cancel, raise, scroll to visible. Rare custom actions go in a separate string list. |
| `label` | string | Only when present. |
| `value` | oneof text / number range / bool | Number range = value + min + max (sliders, steppers, progress). **Never sent for secure fields.** |
| `x, y, w, h` | sint32/uint32, whole points | **Relative to the parent.** Scroll containers also carry `scroll_x/y` and content size. |
| `child_count` | uint32 | Snapshots only. |
| `icon_hash` | bytes | Content hash; image bytes fetched separately. |
| `style` | uint32 | Index into the session style table. |
| `fill` | fixed32 RGBA | Sampled background colour, when it differs from the parent. |
| `runs` | repeated (len, style) | Rich text runs, visible range only. |

## Bandwidth savers (most impact first)

1. **Level of detail per window.** The client subscribes each window as `off`, `summary` (title, icon, bounds: minimized or out-of-view panels) or `full` (in your field of view). Gaze/head pose tells us what's visible.
2. **Host-side pruning.**
   - Collapse wrapper groups with no label, no actions and a single child.
   - Drop hidden and offscreen elements.
   - **Virtualize long lists:** send visible rows + total count; the client requests ranges with a prefetch margin as you scroll.
3. **Field-level patches on a tick.** The host batches changes at **~30 Hz**, last value wins per field (a progress bar updating 200×/s costs 30 small updates). **Changes caused by the user's own action skip the tick** and go out immediately, so the UI feels instant.
4. **Relative geometry.** Scrolling a 500-row list is one `scroll_y` update, not 500 frame changes.
5. **Text deltas, lazy text, hashed images.**
   - Text areas send edits (offset, delete count, insert).
   - Long text is fetched for the visible range only.
   - Icons and images are content-addressed: the client caches by hash and requests only what it's missing, on a low-priority stream.

## Fonts and colours (in v1)

### Sources (host)

- **Text styling** from the AX API: `AXAttributedStringForRange` on text elements gives font name, family and size, foreground and background colour, underline and strikethrough. The host normalizes each to a `Style`: font family + generic class, size (pt), weight (100–900, derived from the font's traits), italic, colours, decoration.
- **Non-text colours** (button fills, sidebar tints, window backgrounds, selection highlights) aren't exposed by AX. The host samples them from a **low-resolution window capture**, taken only when layout changes (≤ ~2 Hz), using the dominant colour inside each element's frame.
- **System accent colour and light/dark appearance** are sent once and on change.

### Keeping it light

- **Session style table:** each unique style is sent once (~10–20 bytes); nodes reference it by a 1-byte ID. Most windows use a handful.
- **Font table:** family names are sent once; styles point into it.
- **Progressive:** structure first (default styling by kind), styles stream in after. Styles are fetched only for `full`-detail panels and cached until the text changes.

### Client

- **Font mapping, no font files sent** (licensing and size):
  - Mac system font → phone system font (SF on iOS, Roboto on Android)
  - common families → bundled open-licence lookalikes
  - anything else → generic class (sans, serif, mono, rounded)
- **Two colour modes per window:**
  - **Faithful:** the app's own colours.
  - **Spatial:** visionOS-style glass, keeping only accent and highlight colours.
- Both modes apply **automatic contrast correction** and a **minimum text size** (in viewing angle), which the iPhone 11's resolution needs.

## Encoding

- **Protobuf.** Wire generates the Kotlin Multiplatform client code; swift-protobuf generates the Mac host code. Schemas live in `proto/`.
- **Compress snapshots only** (deflate, built into both platforms). Patches are too small to benefit.
- Rejected:
  - **JSON:** too large and slow; still fine for debug dumps.
  - **FlatBuffers / Cap'n Proto:** zero-copy reads don't pay off for tiny patches, and padding makes them larger.
  - **Custom binary:** smallest, but brittle. Revisit only if measurements demand it.

## Schema sketch

```proto
message Node {
  uint32 id = 1;
  Kind kind = 2;
  uint32 flags = 3;              // bitfield
  uint32 actions = 4;            // bitmask
  string label = 5;
  oneof value { string text = 6; NumRange num = 7; bool on = 8; }
  sint32 x = 9; sint32 y = 10; uint32 w = 11; uint32 h = 12;  // relative to parent
  uint32 child_count = 13;       // snapshot only
  bytes icon_hash = 14;
  uint32 style = 15;             // style table ID
  fixed32 fill = 16;             // sampled background, RGBA
  repeated Run runs = 17;        // rich text, visible range only
  sint32 scroll_x = 18; sint32 scroll_y = 19;
  uint32 content_w = 20; uint32 content_h = 21;
  uint32 total_rows = 22;        // virtualized lists
}

message NumRange { double value = 1; double min = 2; double max = 3; }
message Run      { uint32 len = 1; uint32 style = 2; }
message Font     { uint32 id = 1; string family = 2; Generic generic = 3; }
message Style    { uint32 id = 1; uint32 font = 2; float size = 3; uint32 weight = 4;
                   bool italic = 5; fixed32 fg = 6; fixed32 bg = 7; uint32 deco = 8; }

message Snapshot {               // one window, tree pre-order
  uint32 window = 1; uint32 rev = 2;
  repeated Node nodes = 3;
}

message Patch {                  // one tick, one window
  uint32 window = 1; uint32 base_rev = 2; uint32 rev = 3;
  repeated Op ops = 4;
  repeated Font fonts = 5;       // new table entries, if any
  repeated Style styles = 6;
}

message Op {
  oneof op {
    Insert insert = 1;           // node + parent + index
    uint32 remove = 2;           // id (subtree removed)
    Update update = 3;           // id + only the changed fields
    Move move = 4;               // id + new parent + index
    TextEdit text_edit = 5;      // id + offset + delete + insert
  }
}
```

## Rough sizes (to be measured)

- A node in a snapshot: ~20–30 bytes. A typical 800-element window: ~20 KB raw, likely under 10 KB compressed.
- A keystroke in a text field or a toggle flip: tens of bytes.
- A style table entry: ~10–20 bytes, once per session.
- For comparison, a video stream of the same window: megabits per second.

`ax-explorer bench` will report real element counts, and `--styles` measures the cost of reading text styles. An encoded-size column is a planned addition.

## Open items

- ~~Exact `Kind` list and flag bits~~ → finalized in [protocol.md](protocol.md) and `proto/` (D91–D93).
- The cost of `AXAttributedStringForRange` across apps: measure with `--styles`.
- Pixel colour sampling: reuse the pixel-patch capture path (see Capture).
