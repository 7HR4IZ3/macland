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
| `App/` | Menu bar app (xcodegen project; see its README) |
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
.build/debug/macland-host serve --apps calculator --verbose --pair # serve on port 7420 (TLS, Bonjour unless --no-bonjour); --pair prints a pairing QR + link
.build/debug/macland-host probe calculator "All Clear" 7 Multiply 6 Equals --pair 'LINK'   # headless client: pair, press buttons, check patches
.build/debug/macland-host probe calculator "All Clear" @34,211 keys:3*4=          # steps can also be pointer clicks at window points and keystrokes
cd ../client && ./gradlew :desktop-sim:run --args="--pair 'LINK'"   # the desktop simulator: pair once, later runs need no --pair
.build/debug/macland-host devices                                  # paired devices; `revoke <id|all>` removes them
```

Pairing (D79, details in [cross-cutting.md](../docs/cross-cutting.md#pairing-d79)): the link is valid for 2 minutes and works once; after that clients sign their Hello with their device key. The host keeps its certificate and the paired devices in `~/Library/Application Support/MACLand` (0600); the simulator keeps its key and the Mac's pin in `~/.macland/desktop-sim`, the probe in `probe.json` next to the host's files. The link and QR contain the Mac's name and addresses, so don't post them.

`--apps` limits the window list to some apps; the simulator subscribes to every listed window at full detail. Don't paste `capture --dump` output anywhere public: it contains window contents. `serve` asks for Screen Recording for window pixels (pixel mode, D138) and for fills and icons (D25); without it the AX tree still streams, with `--no-pixels` it isn't asked. In pixel mode macOS draws its "window is being shared" indicator over the traffic lights of every captured window; that's on purpose and can't be turned off. Clients with a panel budget get their full-detail windows resized so apps reflow (D38); originals are kept in `frames.json` and restored when the last viewer leaves, on quit (Ctrl-C) and after a crash at the next start. `--keep-size APP,…` exempts apps (Slack is exempt already), `--no-resize` turns resizing off. Debugging: `ML_FORCE_SYNTH=1` makes presses use synthesized clicks (to check the fallback, D72), `ML_STREAM_DEBUG=1` logs each captured buffer's geometry, and `ML_DUMP_KEYFRAME=path.png` writes the latest lossless keyframe, to compare with `screencapture -o -l ID`.

The menu bar app (`App/`, see its README) runs the same host with a streaming indicator, pause, pairing QR and device list.

**Status:** Phase 2 complete on 2026-12-11 (see [roadmap](../docs/roadmap.md#phase-2-mac-host-core)): capture, server (TLS with QR pairing), action router and host core work against real apps. Builds and unit tests pass in CI (macOS runner).
