# Code structure

How the code is organized: repo layout, modules, the boundary between shared Kotlin and native code, threading, code generation and CI.

Status: **decided** (see [decisions.md](decisions.md), D97–D104). The skeleton exists in the repo.

## Repo layout (D97)

```
macland/
├─ proto/                      wire protocol (shared by both sides)
├─ fixtures/                   golden protocol messages + scrubbed AX dumps (shared by both sides)
├─ client/                     Gradle (Kotlin Multiplatform) root
│  ├─ shared-core/             pure Kotlin, no UI: protocol, session, model, scene, input, platform ports
│  ├─ shared-ui/               Compose Multiplatform: panel components, system UI, Home, Cinema; exports the iOS framework
│  ├─ ios/                     Xcode app (Swift): Metal renderer, Cardboard, native services
│  ├─ android/                 Android app (v1.1)
│  ├─ desktop-sim/             JVM desktop simulator (D82)
│  └─ mock-host/               JVM fake host replaying fixtures (D82)
├─ host/                       Swift package + Mac app
│  ├─ Sources/MLProtocol/      generated Swift + framing and lane scheduler
│  ├─ Sources/MLCapture/       AX reader, mapping, IDs, diff, styles, pixel patches
│  ├─ Sources/MLRouter/        action router
│  ├─ Sources/MLServer/        TLS, sessions, pairing, Bonjour, tick, backpressure
│  ├─ Sources/MLInput/         headset input mode (event tap)
│  ├─ Sources/MLHostCore/      composition: subscriptions, window list, resize budget, privacy
│  ├─ App/                     MACLand Host menu bar app (SwiftUI, Xcode project)
│  └─ TestApp/                 SwiftUI app with known controls (D82)
├─ tools/ax-explorer/
└─ docs/
```

## Kotlin modules (D98)

**Two modules**, with clear packages inside:

| Module | Contents | Why |
| --- | --- | --- |
| `shared-core` | Packages `protocol`, `session`, `model`, `scene`, `input`, `platform` | No Compose: tests run fast on the JVM |
| `shared-ui` | Compose components, system UI, Home, Cinema | Depends on `shared-core`; **exports the single iOS framework** (`MACLandShared`) |

One module per area was rejected: slower builds, and iOS can only easily import one Kotlin framework. Package boundaries inside `shared-core` are kept by convention and review.

| Package | Responsibility |
| --- | --- |
| `protocol` | Generated messages (Wire), framing, chunking, lane scheduler |
| `session` | Connection, pairing, resume, clock, predictions and rollback |
| `model` | Node tables, applying snapshots and patches, style tables, subscriptions |
| `scene` | Layers, window manager, layout and spatial rules, the scene list |
| `input` | Gaze, snapping, dwell, tools, input events |
| `platform` | Interfaces implemented natively (below) |

## Shared ↔ native boundary (D99)

**Kotlin interfaces, implemented in Swift (iOS) or Android Kotlin, passed in at startup** (`Services`). Swift implements Kotlin interfaces exported through the iOS framework, which is much easier for Swift-heavy work than `expect`/`actual`. `expect`/`actual` is only for tiny utilities (clock, logging, IDs).

| Interface | Job | iOS implementation |
| --- | --- | --- |
| `BytePipe` | Raw TLS byte stream (D28) | Network.framework |
| `KeyStore` | Device key, pinned host certificate (D79) | Secure Enclave / Keychain |
| `HeadTracker` | Head pose at a time, recenter | Cardboard SDK; ARKit for 6DoF |
| `PanelSurfaces` | A texture per panel for Compose to draw into | `MTLTexture` (spike S2) |
| `Renderer` | Draw the scene list | Metal + Cardboard distortion |
| `ButtonInput` | Clickers, volume keys, recenter chord | GameController / capture events |
| `Dictation` | Speech to text | Speech framework, on-device |
| `Thermal` | Thermal state (D52) | `ProcessInfo.thermalState` |
| `MediaLibrary`, `VideoPlayer` | Cinema | PhotoKit, AVPlayer → texture |
| `Lifecycle` | Interruptions (D89) | UIApplication notifications |

## Threads and the frame loop (D100)

- **Native code owns the frame loop.** The display callback (CADisplayLink / Choreographer) calls `MacLandCore.frame(timeNanos, pose)`, gets a **read-only `SceneList`**, and renders it on its own thread (D51).
- **Shared logic is single-threaded:** all model, scene and input changes happen on one coroutine dispatcher. No locks; deterministic ordering; reliable tests.
- **Networking** runs on its own thread and hands decoded messages to the logic thread.
- **Compose** draws panels only when they change (D47).

## Mac host (D101)

- **A Swift package** (`host/Package.swift`) with the modules above, plus an **Xcode project** for the menu bar app (entitlements, Info.plist, signing).
- **One plain serial `DispatchQueue` per app** for AX calls (D21), **not Swift actors**: AX calls block, and blocking Swift's cooperative thread pool would stall unrelated work. Actors only at the non-blocking edges (sessions, server).
- `MLCapture` and `MLRouter` are testable against `TestApp` without the network.

## Code generation (D102)

- **Kotlin:** the Wire Gradle plugin reads `proto/` into `shared-core`.
- **Swift:** the swift-protobuf **SwiftPM build plugin** generates code on every build. Its config (`proto/swift-protobuf-config.json`) sits in `proto/`, which is linked into `host/Sources/MLProtocol/Proto` (the plugin needs the protos inside the target).
- **Generated code is never committed**, so it can't go stale.
- **iOS app ↔ Kotlin:** the standard KMP Xcode build step (`embedAndSignAppleFrameworkForXcode`).

## Namespace (D103)

- Kotlin packages `dev.macland.*`; generated protocol classes in `dev.macland.proto.v1`.
- Swift protocol types prefixed `ML` (`MLNode`, `MLPatch`).
- Bundle IDs `dev.macland.client`, `dev.macland.host`.
- These are namespaces only; the domain doesn't need to be owned.

## CI (D104)

| Job | Runner | Runs |
| --- | --- | --- |
| `proto` | Linux | Compile the schemas; golden fixtures still decode (D96) |
| `shared` | Linux | `shared-core` JVM tests; build mock host and desktop simulator |
| `host` | macOS | Swift build and unit tests; build `ax-explorer` |
| `ios` | macOS | Build the iOS framework (the app once it exists); no device tests |

AX integration tests run locally (D82): CI machines can't be granted Accessibility permission.

## Toolchain (pinned in the skeleton)

| Tool | Version |
| --- | --- |
| Gradle (wrapper) | 9.9.3 |
| Kotlin | 2.5.0 |
| Compose Multiplatform | 1.13.0 |
| Wire | 7.2.2 |
| kotlinx-coroutines | 1.11.0 |
| swift-protobuf | 1.43+ (needs `protoc`, e.g. Homebrew) |
| Swift tools | 5.9 (macOS 14+) |
