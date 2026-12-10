# MACLand Host app

The menu bar app (SwiftUI): pairing QR, paired devices, excluded apps, permissions onboarding, streaming indicator and pause, headset input mode toggle. Depends on the `MLHostCore` library in this package.

**Not created yet.** Make the Xcode project on a Mac when Phase 2 starts:

- macOS App, bundle ID `dev.macland.host`, macOS 14+, `LSUIElement = YES` (menu bar only)
- **Not sandboxed** (needs AX access to other apps, D83 / P7)
- Add the local package `../` and link `MLHostCore`
- Usage descriptions for Accessibility, Screen Recording and Input Monitoring
