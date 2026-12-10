# client

Kotlin Multiplatform clients. Design: [docs/code-structure.md](../docs/code-structure.md).

| Module | What |
| --- | --- |
| `shared-core` | Pure Kotlin: protocol (Wire-generated from `../proto`), session, model, scene, input, platform interfaces |
| `shared-ui` | Compose Multiplatform UI; exports the iOS framework `MACLandShared` |
| `desktop-sim` | Desktop simulator (JVM) |
| `mock-host` | Fake host replaying fixtures (JVM) |
| `ios/` | Xcode app (created on a Mac; see its README) |
| `android/` | v1.1 |

```sh
./gradlew :shared-core:jvmTest        # protocol smoke test, runs anywhere
./gradlew :desktop-sim:run            # simulator window
./gradlew :mock-host:run
./gradlew :shared-ui:linkDebugFrameworkIosSimulatorArm64   # macOS only
```

iOS targets only build on macOS; on Linux they're skipped.
