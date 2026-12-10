# ax-explorer

Spike S1 from the [roadmap](../../docs/roadmap.md): find out what real Mac apps expose through the Accessibility API, how fast it can be read, and how reliable change notifications are.

No dependencies. Needs macOS 13+ and the Xcode command line tools (Swift 5.9+).

## Build

```sh
cd tools/ax-explorer
swift build -c release
alias axe="$PWD/.build/release/ax-explorer"
```

## Permission

The app you run it from (Terminal, iTerm, VS Code…) needs **Accessibility** permission:
System Settings › Privacy & Security › Accessibility. After enabling it, quit and reopen that app.

## Commands

```sh
axe list                                   # running apps + whether permission is granted

axe dump --app Finder --out finder.json    # full tree of every Finder window
axe dump --delay 3 --focused-window        # switch to any app within 3 s; prints JSON to stdout
axe dump --app Slack --electron            # Electron apps: expose the tree first
axe dump --app "Google Chrome" --enhanced-ui --menubar

axe bench                                  # default set: Finder, Notes, Mail, Safari, System Settings, Chrome, Slack, VS Code
axe bench --apps "Finder,Notes,Xcode" --repeat 5 --visible-only
axe bench --styles                         # also read fonts and colours of text elements (measures the cost)

axe watch --app Notes --seconds 30         # log AX notifications while you use the app
```

`bench` writes `ax-dumps/summary.md` (a markdown table) plus one JSON file per app.

## What to look at

- **Elements and read time.** Is a typical window under ~100 ms? How much does `--visible-only` help on big lists?
- **Regions needing pixels.** Large childless groups/images: content with no structure that will need pixel patches. The pixel-area column shows how much of the largest window that covers.
- **Electron and Chromium.** Compare element counts with and without `--electron` / `--enhanced-ui`.
- **Style cost.** Compare read times with and without `--styles`: that's the extra price of fonts and colours (see [data model](../../docs/data-model.md)). How many unique styles does a window really use?
- **Notifications.** Use `watch` while typing, scrolling, switching tabs and opening menus. Which events never fire? That decides how much periodic re-reading the host needs.

## JSON shape

```jsonc
{
  "app": "Finder", "bundleId": "com.apple.finder", "pid": 123,
  "totals": { "elements": 812, "readMs": 64.2, "axCalls": 1650, "axErrors": 0, "axTimeouts": 0,
              "needsPixelsRegions": 2, "roleCounts": { "AXStaticText": 210, "AXButton": 48 } },
  "windows": [{
    "title": "Downloads", "frame": [100, 80, 920, 560], "elements": 790, "maxDepth": 17,
    "readMs": 61.0, "needsPixelsRegions": 2, "needsPixelsAreaRatio": 0.04,
    "tree": { "role": "AXWindow", "title": "Downloads", "actions": ["AXRaise"], "childCount": 9,
              "children": [ /* ... */ ] }
  }]
}
```

Elements already seen in the same tree are not walked twice: the parent gets `repeatedChildren` and the window/totals get `repeatedElements`. Some apps list a child twice, and AX trees can loop.

Secure text fields are always recorded as `<redacted>`. Dumps can still contain personal content (file names, email subjects, message text), so check before sharing or committing them. `ax-dumps/` is git-ignored.

## Notes

- `--enhanced-ui` sets `AXEnhancedUserInterface`, which can interfere with window animations and window-manager apps. The tool turns it back off after the dump.
- Some Electron versions report an error when `AXManualAccessibility` is set even though it worked. Trust the element count.
- AX calls are synchronous IPC into the target app; a global 2 s messaging timeout (`--timeout`) keeps a hung app from stalling the run.
