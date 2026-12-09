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
- **Faithful:** native components drawn at their original positions (scaled). The first mode to build.
- **Pixel:** plain capture.

## App coverage

| App type | Expected tree quality | Notes |
| --- | --- | --- |
| Native AppKit / SwiftUI (Finder, Notes, Mail, System Settings) | Good | |
| Safari | Good, including web content via AXWebArea | Large trees on heavy pages |
| Electron (Slack, VS Code, Discord) | Good once enabled | Set `AXManualAccessibility` = true on the app element |
| Chromium browsers | Good once enabled | Set `AXEnhancedUserInterface` |
| Some Microsoft apps (Outlook, Teams) | Reported to expose elements only while VoiceOver or Accessibility Inspector runs | Investigate; pixel mode meanwhile |
| Games, creative canvases, Java apps | Poor | Pixel mode |

Spike S1 measures this for real on the dev Mac.

## Fallbacks for apps without a tree

- **Vision-based UI detection.** MacPaw's open-source Screen2AX generates accessibility hierarchies from screenshots (reported ~79% F1 on hierarchy reconstruction). Candidate for apps with no tree.
- **OCR** (Apple Vision text recognition) for text inside pixel regions, so voice and snapping still work.

## Per-app adapters

Small, community-contributable modules that improve spatial mode for specific apps: e.g. Finder sidebar → its own panel, Mail's message list + reader as two panels, Music's player as a floating mini panel. Adapters only transform the normalized tree; they never touch AX directly.

## Performance targets (to validate)

- Initial read of a typical window: aim for < 100 ms.
- Change notification → patch applied on phone: aim for < 50 ms on local Wi-Fi.
- Action → visible effect: aim for < 100 ms.
