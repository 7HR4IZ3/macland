# client

Kotlin Multiplatform clients. Design: [docs/code-structure.md](../docs/code-structure.md).

| Module | What |
| --- | --- |
| `shared-core` | Pure Kotlin: protocol (Wire-generated from `../proto`), session, model, scene, input, platform interfaces |
| `shared-ui` | Compose Multiplatform UI; exports the iOS framework `MACLandShared` |
| `desktop-sim` | Desktop simulator (JVM): streamed windows as glass panels, mouse as head (hover = gaze, rest = dwell, click = clicker). In pixel mode a click where the tree has no control, and any right click, is a real click at that point on the Mac (the window comes to the front there); a quick second click opens; the wheel scrolls; after a click the keyboard types into the app |
| `mock-host` | Fake host (JVM): replays ax-explorer dumps from `../fixtures/ax`, applies actions like the app would, ~30 Hz patches, plus a ticking Clock window |
| `ios/` | Xcode app (created on a Mac; see its README) |
| `android/` | v1.1 |

```sh
./gradlew :shared-core:jvmTest :mock-host:test   # framing, model, dwell, session, and an end-to-end socket test
./gradlew :mock-host:run                          # serves fixtures/ax on port 7420
./gradlew :desktop-sim:run                        # simulator window; the paired Mac over pinned TLS, else the mock host on 127.0.0.1:7420
./gradlew :desktop-sim:run --args="--pair 'LINK'" # pair with a Mac (`macland-host serve --pair` prints LINK); --mock forces the mock host
./gradlew :desktop-sim:run --args="--drop-at 4000:3000 --screenshot sim.png"   # drop at 4 s for 3 s: checks resume (D33)
./gradlew :desktop-sim:run --args="--screenshot sim.png --dwell-at 300,299"   # headless frame + scripted dwell
./gradlew :desktop-sim:run --args="--budget 600x400 --window ID"   # resize that Mac window to a 600×400 pt panel budget (D38); 600x0 keeps its height
./gradlew :desktop-sim:run --args="--rebuild"     # the native rebuild (D137) instead of pixel mode (D138)
./gradlew :desktop-sim:run --args="--compare real.png --window ID --screenshot diff.png"   # pixel mode vs `screencapture -o -l ID real.png`
./gradlew :desktop-sim:run --args="--dump-tree"   # print the AX tree the simulator received
./gradlew :shared-ui:linkDebugFrameworkIosSimulatorArm64   # macOS only
```

What's in `shared-core` so far (Phase 1):

| Package | Status |
| --- | --- |
| `protocol` | Framing, chunking, reassembly, lane scheduler, lane envelopes, snapshot deflate (JVM; iOS in Phase 3) |
| `model` | Window node tables: snapshots, patches (insert, remove, update, move, text edits), resync on gaps |
| `session` | Handshake, window list and subscriptions, heartbeat and stall detection, actions with prediction and rollback, immutable view trees |
| `input` | Dwell state machine (timing, grace, no repeat) |
| `scene` | Phase 4 |

iOS targets only build on macOS; on Linux they're skipped.
