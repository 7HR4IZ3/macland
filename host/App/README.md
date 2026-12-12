# MACLand Host app

The menu bar app (SwiftUI `MenuBarExtra`), running `MLHostCore` in-process:

- **Streaming indicator** (D27): the menu bar icon shows when windows are being streamed (radio waves), paused, or idle.
- **One-click pause** (D27): stops capture, reads and actions; headsets get `HOST_CONDITION_STREAMING_PAUSED` and actions answer `busy`.
- **Pair a headset** (D79): a 2-minute pairing QR, with **Copy link** and **Copy simulator command** (the `desktop-sim --pair` command, to paste in `client/`).
- **Apps to stream**: All, or Chosen with a tick list of the apps that have windows open (saved between launches). Apps taken off the list leave the headset's window list right away, and windows resized for it get their size back. Excluded apps (password managers, Keychain Access) are greyed out.
- **Headsets**: the paired devices, with the connected ones marked; Remove revokes a device and drops its connection.
- **Permissions**: Accessibility and Screen Recording, with a shortcut to System Settings.
- **Quit** puts resized Mac windows back to their own size (D76).

Still to come: editing excluded apps (D27) and the per-app keep-size list (D128), first-run onboarding (D118), headset input mode (D67, Phase 4), a signed and notarized build (D83).

```sh
cd host/App && xcodegen generate
xcodebuild -project MACLandHost.xcodeproj -scheme MACLandHost -derivedDataPath build -skipPackagePluginValidation build
open "build/Build/Products/Debug/MACLand Host.app"
```

- macOS 14+, bundle ID `dev.macland.host`, `LSUIElement` (menu bar only), **not sandboxed** (it reads other apps through Accessibility, D83). Ad-hoc signed for now, so macOS asks for Accessibility and Screen Recording again after each rebuild.
- It serves on port 7420 like `macland-host serve`, and shares its certificate, paired devices and saved window frames (`~/Library/Application Support/MACLand`). Run one or the other.
- Testing hooks: `MACLAND_PORT=7499` serves on another port; `MACLAND_RENDER_MENU=/path.png` writes the menu as an image a few seconds after launch (no clicking needed). Run the binary inside the bundle from Terminal to see the host's log.
