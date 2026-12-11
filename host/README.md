# host

MACLand Host: the Mac side. Design: [docs/code-structure.md](../docs/code-structure.md), [capture](../docs/capture.md), [channels](../docs/channels.md), [action router](../docs/action-router.md).

| Target | What |
| --- | --- |
| `MLProtocol` | Generated protocol types (`ML…`, via the swift-protobuf build plugin) + framing |
| `MLCapture` | Reading apps through the accessibility API |
| `MLRouter` | Performing actions |
| `MLServer` | Networking, sessions, pairing |
| `MLInput` | Headset input mode |
| `MLHostCore` | Wires it all together |
| `macland-host` | Command-line host for development and headless runs |
| `App/` | Menu bar app (Xcode project; not created yet) |
| `TestApp/` | Fixture app for integration tests (not created yet) |

```sh
cd host
swift build
swift test
```

Needs `protoc`: `brew install protobuf`, then `PROTOC_PATH=$(which protoc) swift build` (the swift-protobuf plugin also looks on your `PATH`).

`Sources/MLProtocol/Proto` is a symlink to the repo's `proto/` folder, because the swift-protobuf plugin needs the schemas inside the target. If your setup doesn't follow the symlink, replace it with a copy: `rm Sources/MLProtocol/Proto && cp -R ../proto Sources/MLProtocol/Proto` (and don't commit the copy).

## Running it

The terminal app you run it from needs Accessibility (System Settings → Privacy & Security → Accessibility).

```sh
swift build
.build/debug/macland-host windows                                  # on-screen windows (id, app, title, size)
.build/debug/macland-host capture Calculator --dump                # read a window, print its tree, then each patch
.build/debug/macland-host capture Finder --styles                  # also read text styles; prints the style table
.build/debug/macland-host capture Finder --pixels                  # sample fills and icon patches from the window capture
.build/debug/macland-host serve --apps calculator --verbose        # serve on port 7420 (Bonjour unless --no-bonjour)
.build/debug/macland-host probe calculator "All Clear" 7 Multiply 6 Equals   # headless client: press buttons, check patches
cd ../client && ./gradlew :desktop-sim:run                         # the desktop simulator against the real host
```

`--apps` limits the window list to some apps; the simulator subscribes to every listed window at full detail. Don't paste `capture --dump` output anywhere public: it contains window contents. `serve` asks for Screen Recording for fills and icons (D25); without it windows still stream, with `--no-pixels` it isn't asked.

**Status:** Phase 2 exit reached on 2026-12-11 (see [roadmap](../docs/roadmap.md#phase-2-mac-host-core)): capture, server (plain TCP for now), action router and host core work against real apps. Builds and unit tests pass in CI (macOS runner).
