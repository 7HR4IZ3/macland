# iOS app

The iOS client: a Swift app that hosts the shared Kotlin framework (`MACLandShared`, from `shared-ui`) and provides the native services (D99): Metal renderer + Cardboard SDK, Network.framework `BytePipe`, Keychain/Secure Enclave `KeyStore`, head tracking, `PanelSurfaces`, buttons, dictation, thermal, media.

**Not created yet.** The Xcode project is made on a Mac at spike S2/S3 (see `docs/roadmap.md`):

1. Create an iOS App project here (`MACLand`, bundle ID `dev.macland.client`, iOS 17+).
2. Add a Run Script build phase before *Compile Sources*:
   ```sh
   cd "$SRCROOT/.." && ./gradlew :shared-ui:embedAndSignAppleFrameworkForXcode
   ```
3. Add the framework search path `$(SRCROOT)/../shared-ui/build/xcode-frameworks/$(CONFIGURATION)/$(SDK_NAME)` and `import MACLandShared` in Swift.
