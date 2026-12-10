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
| `App/` | Menu bar app (Xcode project; not created yet) |
| `TestApp/` | Fixture app for integration tests (not created yet) |

```sh
cd host
swift build
swift test
```

Needs `protoc`: `brew install protobuf`, then `PROTOC_PATH=$(which protoc) swift build` (the swift-protobuf plugin also looks on your `PATH`).

`Sources/MLProtocol/Proto` is a symlink to the repo's `proto/` folder, because the swift-protobuf plugin needs the schemas inside the target. If your setup doesn't follow the symlink, replace it with a copy: `rm Sources/MLProtocol/Proto && cp -R ../proto Sources/MLProtocol/Proto` (and don't commit the copy).

**Status:** written on Linux, **never compiled**. Expect to fix small issues on the first `swift build` on a Mac.
