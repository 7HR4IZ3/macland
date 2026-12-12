# Capture

The Mac side of semantic streaming: watching apps, reading their accessibility trees, keeping element IDs stable, diffing, and capturing pixels where structure is missing. Produces the snapshots and patches defined in [data-model.md](data-model.md).

Status: **decided** (see [decisions.md](decisions.md), D20–D27). The numbers marked *tune* get set from `ax-explorer bench` / `watch` measurements.

```
window server ──► window list (summary level, every window)
                         │ client subscribes a window at full detail
                         ▼
 per-app queue ─► initial read ─► node cache ─► diff ─► patch ops ─► ~30 Hz tick ─► sync channel
       ▲                              ▲
       │                              └── keyed ID matching
       ├── AX notifications ─► re-read subtree
       ├── after-action checks (≈50 / 150 / 500 ms)
       └── background check (≈1 Hz, tune)

 low-res capture stream (full-detail windows) ─► colour sampling + pixel patches
```

## 1. What gets read, by detail level (D20)

| Level | Source | Cost |
| --- | --- | --- |
| `summary` (every window) | Window server (ScreenCaptureKit shareable content / CGWindowList): title, bounds, owning app, icon | Almost free; no AX calls |
| `full` (panels in view) | AX tree + text styles + pixel sampling | The expensive part |

- **No AX calls for windows that aren't subscribed at full detail.**
- App launches and quits come from NSWorkspace notifications; window open/close/move from the window list (and AX window notifications for full-detail apps).

## 2. Threading and timeouts (D21)

- **One serial queue per app.** AX calls are synchronous IPC into the target app; a frozen app stalls only its own queue.
- **Live messaging timeout ≈ 250 ms per call** (*tune*). The explorer's 2 s default is for measurement only.
- **Stale apps:** an app that keeps timing out is marked stale; its windows fall back to pixel mode until reads succeed again. *Phase 2:* three unhealthy reads in a row (any timeout, or a failure at the window itself) make the app stale. AX reads of its windows then pause, with the pause growing from 5 s to 60 s between probe reads. Video carries on (D138), and viewers get `HostState{APP_NOT_RESPONDING, window_id, bundle_id}`, also on subscribe and resume. The first healthy read clears it with `HOST_CONDITION_OK`. The desktop simulator freezes and dims the window with "Not responding" (D123). Checked by stopping Calculator with `kill -STOP` and resuming it.
- **Priority:** focused window → gazed panel → other visible panels. A per-tick read budget stops one huge window from starving the rest.

## 3. Staying current (D22)

1. **Initial read:** batched attribute reads (`AXUIElementCopyMultipleAttributeValues`) of visible elements only.
2. **Notifications:** per-app `AXObserver` for value changed, created, destroyed, focus changed, layout changed, title changed, selected children/rows changed, row count changed, window created/moved/resized, menu opened/closed. Each one re-reads **only the affected element's subtree**, to a bounded depth.
3. **After-action checks:** apps often skip notifications. After the user acts on an element, re-read its container at roughly **50, 150 and 500 ms** (*tune*), when a missed update would be most noticeable.
4. **Background check:** a slow re-read of the focused window at **≈ 1 Hz** (*tune* from `watch` results), diffed like any other read.

## 4. Stable IDs (D23)

Each element reference returned by the AX API is matched in two steps:

1. **Same reference:** a `CFHash`/`CFEqual` map of every live `AXUIElementRef` seen this session returns its existing ID.
2. **Keyed match:** some apps (notably web content) return a fresh reference for the same element on every read. If the parent ID, kind, identifier or label, and sibling position all match a cached node, it keeps that node's ID (like React's keyed reconciliation).

Anything unmatched gets a new ID. IDs are never reused within a session (D8).

## 5. Diffing (D24)

- **Fields:** compare each re-read node with its cached copy; emit `update` with only the changed fields.
- **Children:** compare child ID lists; emit `insert`, `remove` and `move`. A longest-increasing-subsequence pass keeps moves minimal.
- **Text areas:** compare old and new value, emit `text_edit` (offset, delete count, insert) instead of the whole text (D13).
- Ops go into the ~30 Hz tick, except changes caused by the user's own action, which flush immediately (D11).

## 6. Pruning and virtualization (implements D10)

- **Collapse** wrapper groups with no label, no actions and exactly one child; the child takes their place.
- **Skip** elements with zero size or no visible area within the window.
- **Lists, tables, outlines:** read only visible rows (`AXVisibleRows` / `AXVisibleChildren`) plus a margin; report `total_rows`. The client requests ranges as it scrolls.
- **Web areas (Safari, Electron):** these have no visible-rows attribute. Query the `AXWebArea` with `AXUIElementsForSearchPredicate` and `AXVisibleOnly` instead (S1: 514 of 8,957 elements, ≈ 250 ms with batched reads vs 3.8 s for a full walk). Read text styles there through text markers (`AXAttributedStringForTextMarkerRange`), not character ranges.

## 7. Pixels (D25)

- **One low-resolution ScreenCaptureKit stream per full-detail window** at about **1–2 fps** (*tune*). It serves:
  - colour sampling for non-text fills (D16), on layout change;
  - **pixel patches** for regions with no structure (large childless groups, images, canvases).
- Patches are content-hashed and encoded as **JPEG** (photos, canvases) or **PNG** (icons, flat UI), then sent on the low-priority stream (D13).
- Live content (video, games) moves to a video channel: see the channels part.
- **Whole-window pixel mode** is the fallback for stale apps and apps without a usable tree.

## 8. Enablement flags (D26)

- **Electron apps:** set `AXManualAccessibility` automatically. Detect them by an `Electron Framework.framework` inside the app bundle. S1 confirmed it's required (Slack: 12-element shell without it, 484 elements with it) and that the tree appears **asynchronously**, within ~3 s: set it when the app launches, not when a window is first subscribed.
- **Chromium browsers:** `AXEnhancedUserInterface` can disturb window animations and window managers, so it's an **opt-in setting per app**.
- **Everything else without a usable tree:** pixel mode.

## 9. Privacy (D27)

- **Excluded apps list**, with password managers and banking apps excluded by default. Excluded windows show as a placeholder panel.
- **Secure text fields are never read** (and the AX API doesn't expose their values anyway).
- **A visible indicator on the Mac** (menu bar) whenever anything is being streamed, with one-click pause.

## Phase 2 implementation (2026-12-11)

Built in `host/Sources/MLCapture` and `MLHostCore`; `macland-host capture <app>` reads a window and prints each patch.

- **Done:** window list from the window server with AX titles when Screen Recording is off; `_AXUIElementGetWindow` (looked up at runtime, frame match as fallback) maps CGWindowIDs to AX windows; one serial queue per app; a 250 ms read timeout and 1 s for actions; batched attribute reads; visible rows only above 30 children, with the total count; children outside the nearest scroll view skipped; unlabeled single-child groups collapsed; actions not read for roles where they never matter (static text, images, scroll bars…); notifications mark the app's windows dirty; after-action checks at 0/150/500 ms; 1 Hz background check; reads coalesced (one in flight, one pending).
- **Stable IDs work on real apps:** Activity Monitor's live table produces 4–9 field updates per read (74–183 bytes), with no insert/remove churn.
- **Diffs remove last:** nodes inside a container that got a new ID are moved into the new one rather than removed and re-inserted (a SwiftUI wrapper group collapsing or uncollapsing would otherwise resend its whole subtree).
- **Reads are slower than S1 on some apps:** Calculator (SwiftUI) costs 5–20 ms per AX call, 280 ms–1.9 s per read of 38 elements, and Activity Monitor swings between 190 ms and 2 s while it's sampling. AX requests are served on the app's main thread, so a busy app is slow whatever we do.
- **SwiftUI builds its AX tree lazily:** the first read of a fresh Calculator window returned 7 nodes; the next read filled in the rest (28 ops).
- **Reads that hit timeouts are dropped** (up to three in a row) rather than published, so nodes don't vanish and come back.
- **Text styles (D15, D19) work:** text elements (static text, fields, text areas, combo boxes, links) get a style from `AXAttributedStringForRange`, or from text markers for web and Electron text. Styles are normalized (family, generic class, size to 0.5 pt, weight 100–900, italic, sRGB colours, underline and strikethrough) and interned in one host-wide table; each session sends a window the entries it uses once, with the first snapshot or patch that needs them, and none to clients without the styles capability. Mixed text gets runs (first 2,000 UTF-16 units). The first read sends structure only and styles follow in the next read; an element's style is read again only when its text changes.
  - Measured: Finder 23 style reads in 123–179 ms (3 unique styles), Activity Monitor 125 in 113–330 ms (6 unique styles), so 0.9–2.6 ms per element, slower than S1's 0.3–0.45 ms when the app is busy. Cached re-reads cost 2–3 ms in total.
  - The system font's private names (`.SFNS-Semibold`) don't resolve through CoreText (it falls back to Times), so its weight and slant come from the name's suffix.
  - SwiftUI apps expose many labels only as button titles (System Settings' sidebar is cells holding labeled buttons, with no text elements), so there's no attributed string to read: those take the component set's default style for the kind (D137).
- **Partial first reads are dropped too** (Activity Monitor timed out on the window itself once and produced a 1-node snapshot).
- **Fills and pixel patches (D16, D25) work:** one ScreenCaptureKit stream per subscribed window, at the highest resolution a subscriber asked for (0.5–2 px/pt, `Subscribe.pixels_per_point`) and at most 2 fps; idle frames (nothing changed) are skipped. Each frame and each layout change re-samples the last frame:
  - **fills:** the dominant colour of containers and controls (binned at 5 bits per channel, ≥ 40% of a ≤ 24×24 sample grid), sent only where it differs from the colour behind;
  - **patches:** images, opaque regions and icon-only controls (no AXTitle, ≤ 64 pt, no children) are cut out, hashed (SHA-256 of the top 5 bits per channel, so translucent backgrounds blending what's behind the window don't make new patches), and encoded as PNG (≤ 256 px) or JPEG; nodes carry the hash and clients fetch blobs with `BlobRequest` from a 64 MB LRU store.
  - Pixels are kept per node ID across AX reads, and change through their own patches. Clients get fills with the styles capability and patch hashes with the pixel-patches capability (D96).
  - Measured (release build, 2 px/pt): Finder 1840×928 px frames, 8 fills and 40 patches (20 unique, 24 KB), 4–15 ms per frame after the first (~150 ms with the PNG encoding); Activity Monitor 11 fills and 7 patches in 6–9 ms. Debug builds are 5–10× slower. The first frame arrives ~2–3 s after the stream starts.
  - ScreenCaptureKit's `contentRect` is in points while the buffer is in pixels (and `scaleFactor` reported 1 on a Retina display), so pixels per point come from the configured scale × `contentScale`.
- **Subtree re-reads (§3.2) work:** a notification's element is traced to its node (itself, or its nearest ancestor in the tree, via `AXParent`), only that node is re-read (clipped to its scroll view), and the fresh subtree is spliced into a copy of the window and diffed like a full read; IDs come back through element matching. Notifications from the app's other windows are ignored. Window moves and resizes, destroyed elements, menus, more than 8 dirty elements, or an element that can't be traced fall back to a full read. Activity Monitor: 1–4 elements in 1–9 ms per update, against 260–360 ms for a full read. After-action and background checks stay full reads. Calculator sends no notifications.
- **Actions jump ahead of reads (D74):** a read checks between elements whether an action is waiting for its app; if so it stops and is thrown away, the action runs, and the after-action checks read again. Calculator: reads stopped after 7–26 elements, acks in 27–49 ms, and each press confirmed by a patch in 59–100 ms.
- **Apps can hang on their own:** the slow Calculator reads earlier in the day (0.3–1.9 s) were the start of a SwiftUI update loop in Calculator itself (3.5 h at ~80% CPU, main thread in `ForEachChild.updateValue`, no AX frames); after a restart its reads take 30–90 ms. The stale-app rule (D21) will have to catch this case.
- **Since then, all done on 2026-12-11:** TLS, pairing and resume (D33, D35, D79); pixel mode (D138); synthesized-event fallbacks, resize budget and safety checks (D72, D76–D77); the panel budget field (D134); stale apps (D21); the menu bar app with the streaming indicator and pause (D27, `host/App`).

## Tuning checklist (from spike S1)

| Setting | Starting value | Measure with | S1 result (2026-12-10, see [semantic-streaming.md](semantic-streaming.md#app-coverage)) |
| --- | --- | --- | --- |
| Live AX timeout | 250 ms | `bench` timeouts column, slow apps | No timeouts from responsive apps. A hung Disk Utility blocked a whole read at the 2 s tool default: keep it short. **Actions need longer:** setting `AXSelectedRows` in Notes took up to 260 ms to return, which 250 ms would cut off. Use ≈ 250 ms for reads and ≈ 1 s for actions. |
| After-action checks | 50 / 150 / 500 ms | `watch` while clicking, which notifications fire | Partly measured. Notes applies a row selection synchronously (the call returns after 58–260 ms with the editor already updated), so add a **0 ms check, right after the action returns**. Keep 150 / 500 ms for asynchronous apps (not yet measured: web navigation, Electron). |
| Background check rate | 1 Hz | `watch`: apps whose notifications never fire | Needed: Finder sent no created/destroyed/row-count events for file adds and removes; Activity Monitor sends only `AXValueChanged`; idle Electron sent none; **Notes sent none at all**, even app activation, so for Notes the background check is the only change signal. |
| Pixel stream rate | 1–2 fps | later, on the host | n/a |
| Initial read budget | aim < 100 ms per typical window | `bench` cold/warm read times, `--visible-only` | Warm 90–135 ms for 100–400 elements (≈ 0.4–1 ms per element); cold 2–4× slower. `--visible-only` cut Activity Monitor from 2.1 s to 138 ms and Notes from 3.5 s to 99 ms; web areas need the search predicate (Safari 3.8 s → ≈ 250 ms). Batched reads are ≈ 3.5× cheaper per element than one call per attribute. |
