# transport-bench

Spike S4 from the [roadmap](../../docs/roadmap.md): how fast are actions, acks and patches over TLS 1.3 + TCP with MACLand's framing, alone and while snapshots stream? Results: [channels.md › Spike S4](../../docs/channels.md#spike-s4-transport-latency-2026-12-10).

- `Sources/transport-bench/Bench.swift`: server (macOS) and client (macOS and iOS), Network.framework.
- `Framing.swift` and `Lanes.swift` are symlinks to `host/Sources/MLProtocol/`: the bench runs the host's real framing and lane scheduler. Payloads are not protobuf, just sized like the real messages.
- `iOS/`: the iPhone client (an xcodegen spec plus a small SwiftUI screen).

## Mac

```sh
cd tools/transport-bench
swift build -c release
codesign -f -s "Apple Development" .build/release/transport-bench   # keeps the firewall's "Allow" across rebuilds
.build/release/transport-bench loopback --out results.md            # server + client in one process
.build/release/transport-bench server --out results.md              # waits for the iPhone (Bonjour)
.build/release/transport-bench client --host <mac-ip> --port <port> # a client on the Mac
```

The first time the server listens, macOS asks whether `transport-bench` may accept incoming connections: allow it, or only loopback works. The server makes a self-signed certificate with `/usr/bin/openssl` in `.cert/` (git-ignored) and advertises `_macland-bench._tcp` with its SHA-256 in the TXT record; the client pins it. (In MACLand itself the pin comes from QR pairing, D35.)

## iPhone

```sh
cd tools/transport-bench/iOS
xcodegen generate
xcodebuild -project TransportBench.xcodeproj -scheme TransportBench -configuration Release \
  -destination 'id=<UDID>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team> -derivedDataPath ../.build/ios build
xcrun devicectl device install app --device <UDID> ../.build/ios/Build/Products/Release-iphoneos/TransportBench.app
```

With a free developer team: trust the profile once (Settings › General › VPN & Device Management), and note that a device holds at most 3 free-profile apps. On first launch allow Local Network access. Start the Mac server first; the app finds it over Bonjour, runs every phase with the screen kept awake, and sends its report back to the server's `--out` file.

## Phases

300 actions at 50 Hz (lane 0 → ack on lane 1) and patches at 30 Hz (lane 3, echoed back on lane 2) per phase; load phases also stream 64 KB snapshots on lane 4 in 16 KB chunks:

| Mode | The host may write ahead… |
| --- | --- |
| `none` | (no load) |
| `creditAdaptive` | rate × (min RTT + 20 ms) beyond what the client confirmed, floor 32 KB |
| `credit128` | 128 KB beyond what the client confirmed |
| `limit64` | 64 KB handed to Network.framework and not yet consumed |
| `naive` | 4 MB handed to Network.framework |

Between phases the client waits until the snapshot stream has fully drained.
