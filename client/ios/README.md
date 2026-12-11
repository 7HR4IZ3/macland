# iOS app

The iOS client: a Swift app that hosts the shared Kotlin framework (`MACLandShared`, from `shared-ui`) and provides the native services (D99): Metal renderer + Cardboard SDK, Network.framework `BytePipe`, Keychain/Secure Enclave `KeyStore`, head tracking, `PanelSurfaces`, buttons, dictation, thermal, media.

**For now its only screen is the spike S2 bench** (Compose panels drawn straight into Metal textures; results in `docs/rendering.md`). The headset shell replaces it in Phase 4.

## Build and run

The Xcode project is generated from `project.yml` (`brew install xcodegen`) and isn't committed:

```sh
cd client/ios
xcodegen generate
open MACLand.xcodeproj        # pick your team under Signing, then run on the phone
```

Or from the command line (needs a signing team, e.g. a free Apple developer profile):

```sh
xcodebuild -project MACLand.xcodeproj -scheme MACLand -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/dd \
  -allowProvisioningUpdates DEVELOPMENT_TEAM=<your team ID> build
xcrun devicectl device install app --device <UDID> build/dd/Build/Products/Release-iphoneos/MACLand.app
xcrun devicectl device process launch --device <UDID> --console dev.macland.client
```

The Run Script phase builds `MACLandShared` through Gradle (`:shared-ui:embedAndSignAppleFrameworkForXcode`), so the first build takes a few minutes.

The S2 bench runs six scenarios for about a minute in landscape and prints a Markdown results table to the console (also saved to the app's `Documents/s2-results.md`). The phone must be unlocked to launch it.

## Files

- `MACLand/MACLandApp.swift`: SwiftUI app with a full-screen `MTKView`.
- `MACLand/S2Renderer.swift`: the bench renderer (two textures per panel, redraw on change, frame pacing stats).
- `MACLand/Shaders.metal`: textured panel quads.
- Panel drawing itself is shared Kotlin: `client/shared-ui/src/iosMain/kotlin/dev/macland/ui/surface/MetalPanels.kt`, bench content in `.../ui/spike/S2Bench.kt`.
