# iOS app

The iOS client: a Swift app that hosts the shared Kotlin framework (`MACLandShared`, from `shared-ui`) and provides the native services (D99): Metal renderer + Cardboard SDK, Network.framework `BytePipe`, Keychain/Secure Enclave `KeyStore`, head tracking, `PanelSurfaces`, buttons, dictation, thermal, media.

**For now it runs the spike benches** (results in `docs/rendering.md`): **S3** by default (Cardboard SDK stereo + lens distortion with Compose text panels laid out in degrees), and **S2** (Compose panels drawn straight into Metal textures) when launched with the argument `S2`. The headset shell replaces them in Phase 4.

## Build and run

The Xcode project is generated from `project.yml` (`brew install xcodegen`) and isn't committed:

```sh
cd client/ios
./Vendor/fetch-cardboard.sh   # Google Cardboard SDK v1.36.0 into Vendor/cardboard (git-ignored)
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

Add `-- S2` after the bundle ID to run the S2 bench instead of S3.

The **Cardboard SDK** is compiled from source as the static library target `Cardboard` (iOS + Metal parts only). Its one dependency, Protobuf-C++, is replaced by `Cardboard/cardboard_device.pb.h`, a ~100-line decoder for the one message it parses (viewer parameters).

The **S3 bench** first measures each eye-image scale (1.0×, 1.3×, 1.6×) for 15 s looking straight ahead, prints a table, and saves one frame to `Documents/s3-frame.png`. Then it follows your head: tap the screen to cycle the eye scale, use the top button's menu to scan your viewer's QR code or pick a built-in profile (Cardboard v1 at 40°, or generic wide at 60° for viewers without a code), and the bottom one to recenter. A soak line (frame pacing, GPU, thermal) is printed and saved to `Documents/s3-results.md` every 30 s.

The S2 bench runs six scenarios for about a minute in landscape and prints a Markdown results table to the console (also saved to the app's `Documents/s2-results.md`). The phone must be unlocked to launch it.

## Files

- `MACLand/MACLandApp.swift`: SwiftUI app with a full-screen `MTKView`.
- `MACLand/S3Renderer.swift`: stereo renderer (head tracker, side-by-side eye texture, Cardboard distortion, mipmapped panels, sky grid, reticle).
- `MACLand/S2Renderer.swift`: the S2 bench renderer (two textures per panel, redraw on change, frame pacing stats).
- `MACLand/Shaders.metal`: panel quads, reticle, sky.
- `Cardboard/cardboard_device.pb.h` and `Vendor/fetch-cardboard.sh`: the Cardboard SDK build.
- Panel drawing itself is shared Kotlin: `client/shared-ui/src/iosMain/kotlin/dev/macland/ui/surface/MetalPanels.kt`, bench content in `.../ui/spike/S2Bench.kt` and `S3Scene.kt`.
