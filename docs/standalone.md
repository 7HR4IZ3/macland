# Standalone mode

What MACLand does on the phone without a Mac.

Status: **decided** (see [decisions.md](decisions.md), D85–D90). **v1: Home and Cinema.**

## One OS, several window sources (D85)

Standalone isn't a separate mode. It's the same shell with different **window sources**:

```
            ┌─ Mac host       (Mac windows, from the AX tree)
 sources ───┼─ built-in apps  (run on the phone)
            └─ web pages      (semantic browser, v1.x)
                       ↓  same component model (D7)
             same layout, renderer, dwell, dock tools, layers
```

- Built-in apps describe their UI as the same node trees the Mac sends, through a **local source** in shared Kotlin.
- When a Mac connects, its windows **join the same space** beside any open phone apps. No mode switch.

## What the phone can and can't do (D90)

| | iOS | Android |
| --- | --- | --- |
| Run **other installed apps** inside the headset | ✗ The sandbox doesn't allow it | ✗ Effectively not: one foreground app, and launching apps onto a virtual display needs system privileges |
| Our own built-in apps | ✓ | ✓ |
| Web pages | ✓ WKWebView | ✓ WebView |
| Other apps' notifications | ✗ No API | ✓ NotificationListenerService |
| Photos and videos | ✓ PhotoKit | ✓ MediaStore |

**MACLand can't run other installed phone apps in the headset.** The README says so plainly.

## Built-in apps (D86)

| App | What it does | When |
| --- | --- | --- |
| **Home** | Launcher, dock, control center, notifications, settings, environments (night lake, dusk, day), pairing; see [ui-design.md](ui-design.md) | **v1** |
| **Cinema** | Your videos and photos on a big virtual screen; 180°/360° videos wrap around you | **v1** |
| **Browser** | Web pages as panels (semantic browser below) | v1.x |
| **Files** | Local files and iCloud / Drive via the system picker; feeds Cinema and Browser | v1.x |
| Notes, clock, timer | Small utilities; good first contributions | later |

### Cinema (v1)

- **Library:** photos and videos from the device library (PhotoKit / MediaStore), browsed as a grid panel.
- **Screen:** a large curved screen in the world layer (default ~3 m away, ~60° wide), skybox dimmed while playing.
- **180° / 360°:** detected from metadata (or chosen manually); mapped onto a sphere around you. Stereo layouts (side-by-side, over-under) supported when tagged.
- **Controls:** a transport ornament under the screen (play/pause, scrub with the slider adjust mode, D61), hidden after a few seconds; dwell on the screen brings it back. Dock Pause (D62) keeps dwell from firing while watching.
- **Playback:** AVPlayer / ExoPlayer (Media3) decoding to a texture, zero-copy (D51).

## Semantic browser (D87, v1.x)

The same idea as the Mac side, applied to web pages:

1. Load the page in a **hidden WebView**.
2. A small injected script **extracts a simplified tree** (headings, text, links, buttons, inputs, images) into our node model.
3. **Render it natively:** large text, gaze-friendly links, the user's colour mode.
4. **Pixel fallback** for canvases, maps and video: snapshots of just those regions.
5. **Interactions** go back to the hidden page through the same script.

Complex web apps (Figma, Google Docs) won't rebuild well and fall back to pixels, as on the Mac.

## Community spatial apps (D88, later)

- Small HTML/JS apps with a manifest, installed from a URL, shown through the semantic browser path.
- The Mac host could serve them too.

## Interruptions and notifications (D89)

- **Calls and system alerts** take over the screen and break the view: detect the interruption, show "take off the viewer", and resume cleanly afterwards.
- **Phone notifications:** iOS shows only MACLand's own; Android mirrors all of them into the user layer.
