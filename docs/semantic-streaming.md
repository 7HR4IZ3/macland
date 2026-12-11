# Semantic streaming

Rebuild Mac windows on the phone from the macOS accessibility (AX) tree instead of mirroring pixels. Pixels are a fallback, per region or per window.

## Pipeline

```
AXUIElement tree ─► read (batched) ─► normalize ─► assign IDs ─► diff ─► send
                         ▲                                             │
       AXObserver notifications                                         ▼
                                                    phone: apply patch ─► Compose ─► texture
                                                                            │
   AXPerformAction / set AXValue / CGEvent ◄── action router ◄── gaze, pinch, voice
```

## Reading

- `AXUIElementCreateApplication(pid)` → windows → recursive children.
- Batch attribute reads with `AXUIElementCopyMultipleAttributeValues` (role, subrole, title, description, value, position, size, enabled, focused, children, actions).
- Set a messaging timeout per app (`AXUIElementSetMessagingTimeout`) and run each app on its own worker so a hung app can't stall the host.
- Read only what's visible: `AXVisibleRows` / `AXVisibleChildren` for tables, lists and outlines; lazily expand collapsed sections.
- Observe instead of re-reading: `AXObserver` for value changed, created, destroyed, focused element changed, window created / moved / resized, title changed, selected children changed, layout changed.
- Safety net: some apps don't send reliable notifications, so periodically reconcile the focused window (e.g. every 0.5–1 s) and diff.

## Normalizing: AX role → component

| AX role (subrole) | Component |
| --- | --- |
| AXWindow (AXStandardWindow, AXDialog, AXFloatingWindow) | Window / Modal |
| AXSheet, AXPopover | Modal |
| AXToolbar | Toolbar (→ ornament in spatial mode) |
| AXButton | Button |
| AXCheckBox / AXRadioButton | Toggle / Radio |
| AXPopUpButton, AXMenuButton | Picker / MenuButton |
| AXTextField (AXSearchField) | TextField |
| AXSecureTextField | SecureField (value never sent) |
| AXTextArea | TextArea |
| AXStaticText | Text |
| AXLink | Link |
| AXImage | Image (pixel patch or cached icon) |
| AXList, AXTable, AXOutline, AXRow, AXCell | List / Row / Cell |
| AXTabGroup | Tabs |
| AXSlider, AXIncrementor | Slider / Stepper |
| AXProgressIndicator, AXBusyIndicator | Progress |
| AXScrollArea | Scroll |
| AXSplitGroup | Split |
| AXGroup | Group |
| AXWebArea | WebArea (children walked like any subtree) |
| AXMenuBar, AXMenu, AXMenuItem | Menu |
| AXDisclosureTriangle | Disclosure |
| anything unknown or childless-but-large | Opaque (pixel patch) |

## Identity and diffing

AX elements have no stable IDs across reads, so the host assigns them:

1. `AXIdentifier` when the app provides one.
2. Otherwise a hash of role, subrole, label and index path among siblings.
3. During a session, keep a map from live `AXUIElementRef`s (compared with `CFEqual`) to IDs so unchanged elements keep their ID across re-reads.

Patches are versioned lists of `insert`, `remove`, `update(attrs)` and `move` ops. The client acks the last applied version; on a gap, the host resends a snapshot.

## Actions

| Interaction | Preferred | Fallback |
| --- | --- | --- |
| Click / select | `AXPress`, set `AXSelected` / `AXSelectedRows` | CGEvent click at element center |
| Text input | Set `AXValue` / `AXSelectedText`, or keystrokes | CGEvent keystrokes (always for secure fields) |
| Menus | `AXShowMenu`, `AXPress` on menu items | Keyboard shortcut |
| Scroll | Set scroll bar `AXValue` | CGEvent scroll wheel |
| Steppers / sliders | `AXIncrement` / `AXDecrement`, set `AXValue` | Drag via CGEvent |
| Focus / raise | Set `AXFocused`, `AXRaise` | Click |

## Pixel patches

For content with no useful structure: images, video, canvases, maps, games, custom-drawn views.

- ScreenCaptureKit captures just the element's frame (`sourceRect`) at the resolution it occupies in the headset.
- Small icons are captured once and cached by content hash.
- Live regions (video) move to the video channel later.
- Whole-window pixel mode is always available as a last resort.

## Render modes (per window, mixable per region)

- **Spatial:** components re-laid-out for space, with per-app adapters.
- **Faithful:** the Mac window as it is, as close to 1-1 as the AX tree plus pixel patches allow (D137): controls at their original positions, drawn by a macOS-look component set; the real text, fonts and colours; icons, images and custom-drawn views as pixel patches. The only intended differences are for legibility (host resize D38, 0.9° text floor D134, contrast correction D18). The first mode to build.
- **Pixel:** plain capture.

## App coverage

Measured with `ax-explorer` (spike S1) on the dev Mac (MacBook Air M1, 8 GB, macOS 27.0 build 26A428) on 2026-12-10. Read times are the warm median of 5 runs with default options (values and actions read, 2 AX calls per element). Raw dumps stay local (`ax-dumps/` is git-ignored).

| App type | Expected tree quality | Measured (S1) | Notes |
| --- | --- | --- | --- |
| Native AppKit (Finder, Activity Monitor, Disk Utility, Xcode) | Good | **Good.** Finder: 537 elements over 5 windows, depth 7, 233 ms. Activity Monitor: 4,707 elements (one 664-row outline), 2.1 s full / **214 elements, 138 ms with `--visible-only`**. Disk Utility: 109 elements, 95 ms. Xcode (welcome window): 115 elements, 112 ms warm, 2.6 s cold. | Finder icon views report about 18% of the window as childless images/groups (thumbnails): pixel patches or cached icons. Finder scroll areas list some children twice; the host must dedupe children by `CFEqual`. |
| SwiftUI (System Settings) | Good | **Good.** 143 elements, depth 8, 100 ms warm / 400 ms cold. | The detail pane's root counts as one large childless region, so the pixel-area figure (100%) overstates it. |
| Third-party AppKit / cross-platform (AnyDesk) | Varies | **Good.** 65 elements, 106 ms. | |
| Notes | Good | **Good tree, slow off screen.** 481 elements, depth 7, **3.5 s** full; **149 elements, 99 ms with `--visible-only`**. 10 unique text styles. | Off-screen rows of the notes list cost 80–100 ms *per attribute read* (Notes builds the cell to answer); visible elements cost < 1 ms. Visible-only reads are mandatory here. Sends almost no notifications (below). |
| Mail | Good | Not measured: no account set up, so the window was the 6-element welcome screen. | Rerun with an account. |
| Safari (Wikipedia "macOS", a long article) | Good, including web content via AXWebArea | **Good tree, too big to walk.** 8,987 elements, depth 18, **3.8 s** warm; 33% of the window flagged as needing pixels (images). `--visible-only` doesn't help (8,935): web content has no `AXVisibleChildren`/`AXVisibleRows`, and only 5% of its elements are inside the window. | Use WebKit's **`AXUIElementsForSearchPredicate` with `AXVisibleOnly`** on the `AXWebArea`: 514 visible elements in ~150 ms, plus ~100 ms to batch-read their attributes (≈ 250 ms total vs 3.8 s). 316 repeated elements skipped per read. |
| Electron (T3 Code, Slack) | Good once enabled | **Good once enabled, and the flag is required.** Freshly launched Slack without `AXManualAccessibility`: a 12-element shell. With it, after ~3 s: 484 elements, depth 28, 127–169 ms warm. T3 Code: 291–567 elements, depth 28–29, 90–125 ms. | The tree is built **asynchronously** after the flag is set: a read right after setting it still sees the shell. Set the flag at app launch and re-read after a settle. `--visible-only` doesn't prune Electron (484 → 484), same as web content. Deep, `AXGroup`-heavy trees (Group ≈ 2× StaticText). |
| Chromium browsers | Good once enabled | Not measured: none installed. | |
| Gecko (Zen / Firefox) | Unknown | Not measured: no window on the current Space. | |
| Some Microsoft apps (Outlook, Teams) | Reported to expose elements only while VoiceOver or Accessibility Inspector runs | Not measured. | Investigate; pixel mode meanwhile |
| Games, creative canvases, Java apps | Poor | Not measured. | Pixel mode |

### What S1 found beyond the table

- **Per-element cost is 0.4–1 ms** (Finder, Activity Monitor and T3 Code ≈ 0.43 ms; SwiftUI and smaller apps 0.7–1.6 ms, where fixed per-window costs dominate). The < 100 ms initial-read target therefore holds up to roughly 150–250 elements per window. That means virtualizing large tables (`AXVisibleRows`) is required, not optional: it took Activity Monitor from 2.1 s to 138 ms. Reading actions lazily (only for focused or gazed elements) would halve the AX calls.
- **Cold reads are 2–4× slower** than warm ones (250–900 ms typical, 2.6 s for Xcode once). The first frame of a newly opened window needs a progressive or skeleton path.
- **Text styles** (`--styles`) cost ≈ 0.3–0.45 ms per styled text element (Finder: 63 elements, 7 unique styles, 19 ms; Activity Monitor: 125 elements, 6 unique styles, 56 ms). Few unique styles per window supports caching them (D19).
- **Web and Electron text needs a different style path.** Their `AXStaticText` has no `AXNumberOfCharacters`, so `AXAttributedStringForRange` (what `--styles` uses) returns nothing: `--styles` found 1 styled element in Safari and Slack. **`AXTextMarkerRangeForUIElement` → `AXAttributedStringForTextMarkerRange` works**: Safari 59/61 text elements with font family and size (Georgia 28.8, Helvetica 14–17.6) in 46 ms; Slack 60/60 in 38 ms (sizes only, no family name). ≈ 0.7 ms per element.
- **Batched reads are ~3.5× cheaper.** `AXUIElementCopyMultipleAttributeValues` (role, value, title, frame) over Safari's 8,911 web elements: 1.06 s, ≈ 0.12 ms per element, against ≈ 0.43 ms per element for the explorer's one-call-per-attribute walk. The host should batch every read (capture.md §3 already plans this).
- **Some actions are synchronous.** Selecting a note in Notes by setting `AXSelectedRows`: the call takes 58–260 ms to return and the editor already shows the new note when it does. For such apps, one re-read right after the action returns catches the change; the after-action checks at 150/500 ms are for apps that update asynchronously.
- **AX trees are not always trees.** In one session every app with windows (Finder, Safari, System Settings, Activity Monitor, Disk Utility, Xcode, T3 Code) recursed to the depth limit (64) and hit the element cap (20,000 per window), with reads taking 3.6–40 s. Later sessions returned the same apps at depth 5–8. The looping path wasn't captured, so the cause (a child listing an ancestor, or a transient system state) is unconfirmed. Separately, Finder scroll areas list the same child twice. The host must track visited elements per read (`CFEqual`) and cap depth and element count. `ax-explorer` now skips repeated elements and reports `repeatedElements`; rerun the bench if deep trees reappear.
- **`AXWindows` only lists windows on the current Space.** Apps whose windows were on another Space (Music, Slack, Zen, Ghostty) reported 0 windows, and the counts changed between runs as Spaces switched. The host needs a plan for Spaces: CGWindowList to discover windows, plus moving windows to the streaming Space or reading them when it's active. A third option, tested afterwards: the private `_AXUIElementCreateWithRemoteToken` (as used by AltTab) builds an element from a pid and element ID, so brute-forcing IDs 0–2,000 finds windows `AXWindows` omits. It found Ghostty's off-Space window and read its whole tree (14 elements, 84 ms) without switching Spaces, but found nothing for Music or Slack in that ID range. It's private API and app-dependent, so at most an optimization on top of the CGWindowList + Space plan; untested: whether off-Space windows send notifications or accept actions.
- **Unresponsive apps block for the full messaging timeout.** Disk Utility once returned a timeout on its first call (2 s at the default). With per-call timeouts and thousands of calls, one hung app can stall a read for minutes. This confirms per-app workers and a short live timeout (capture.md, D21).
- **Notifications are sparse** (`watch`, 20 s each). Activity Monitor: only `AXValueChanged` (97, from its live table), with no `AXRowCountChanged` even though rows change. Finder, while a file was created, renamed and deleted three times in the visible folder: 9 `AXValueChanged` on static text and 5 `AXSelectedChildrenChanged`, with no `AXCreated`, `AXUIElementDestroyed` or `AXRowCountChanged`. T3 Code (Electron), idle: nothing at all. **Notes sent nothing** while a note was created, edited and deleted (AppleScript), nor while rows were selected through AX, nor even `AXApplicationActivated`/`Deactivated` when switching apps (a control run on Safari got those): one stray `AXCreated` in 40 s. Structural changes must come from background re-reads and diffing, not from notifications; for apps like Notes, the background check is the only signal.

## Fallbacks for apps without a tree

- **Vision-based UI detection.** MacPaw's open-source Screen2AX generates accessibility hierarchies from screenshots (reported ~79% F1 on hierarchy reconstruction). Candidate for apps with no tree.
- **OCR** (Apple Vision text recognition) for text inside pixel regions, so voice and snapping still work.

## Per-app adapters

Small, community-contributable modules that improve spatial mode for specific apps: e.g. Finder sidebar → its own panel, Mail's message list + reader as two panels, Music's player as a floating mini panel. Adapters only transform the normalized tree; they never touch AX directly.

## Performance targets

| Target | Aim | Measured (S1, M1 Air, 2026-12-10) | Status |
| --- | --- | --- | --- |
| Initial read of a typical window | < 100 ms | Warm: 90–135 ms for 100–400-element windows (System Settings 100, Disk Utility 95, Xcode 112, T3 Code 90–125, Slack 127–169, Notes visible-only 99, Activity Monitor visible-only 138). Cold: 250–900 ms, one 2.6 s outlier. Full 4,700-element table: 2.1 s; Notes full: 3.5 s; Safari article: 3.8 s (≈ 250 ms via visible-only search predicate + batched reads). | **Borderline.** Met warm only for small or virtualized windows. Needs visible-only reads (table rows, and the search predicate for web areas), batched attribute reads, lazy actions, and a progressive first frame. |
| Change notification → patch applied on phone | < 50 ms on local Wi-Fi | Not measured (needs host + transport, spike S4). Notifications themselves are sparse (see above), so many changes are found by background re-reads instead, which adds up to the check interval. | Open |
| Action → visible effect | < 100 ms | End to end not measured (needs the action router). On the Mac side alone, Notes takes 58–260 ms to apply a row selection, already over budget for that app. | Open; client-side prediction (D32) has to hide the app's own latency. |
