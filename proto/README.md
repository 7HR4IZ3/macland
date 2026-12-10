# proto

The MACLand wire protocol: one source of truth for the Mac host (Swift) and the clients (Kotlin Multiplatform).

Design: [docs/protocol.md](../docs/protocol.md), [docs/data-model.md](../docs/data-model.md), [docs/channels.md](../docs/channels.md).

| File | Contents |
| --- | --- |
| `macland/v1/node.proto` | `Kind`, variants, `NodeFlag` and `NodeAction` bit values, `Node`, fonts and styles |
| `macland/v1/window.proto` | Window list, subscriptions, snapshots, patches and ops, blobs |
| `macland/v1/session.proto` | `Hello` / `Welcome` / `Goodbye`, versioning and capabilities, `HostState`, ping/pong |
| `macland/v1/action.proto` | `Action`, `Ack`, headset input mode events |
| `macland/v1/lanes.proto` | One envelope message per lane |

## Code generation

- **Kotlin (clients):** [Wire](https://square.github.io/wire/) Gradle plugin in the shared KMP module.
- **Swift (host):** the [swift-protobuf](https://github.com/apple/swift-protobuf) SwiftPM build plugin, configured by `swift-protobuf-config.json` in this folder (linked into `host/Sources/MLProtocol/Proto`). The `swift_prefix` option gives types an `ML` prefix (`MLNode`, `MLPatch`, …).
- **Check schemas and golden fixtures** (any machine with Python): `python tools/proto-check/check.py`
- **Quick syntax check:**

  ```sh
  pip install grpcio-tools
  python -m grpc_tools.protoc -I proto --python_out=/tmp/out proto/macland/v1/*.proto
  ```

## Rules

1. **Never reuse a field number.** Remove a field by marking its number and name `reserved`.
2. **Minor versions only add** (fields, enum values, messages). Anything breaking is a new major version and a new package (`macland.v2`).
3. **Unknown enum values are normal.** An unknown `Kind` renders as `GROUP` (has children) or `OPAQUE` (no children). Unknown capabilities are ignored.
4. **`optional` means "changed" in updates.** In `Op.update`, only fields that changed are set. In snapshots, **the host omits default values** (an explicit `flags = 0` still costs 2 bytes).
5. **Text offsets are UTF-16 code units**, matching the AX API and both client platforms.
6. **Golden fixtures:** each released version keeps a set of encoded example messages; CI checks the current code still decodes them (D96).

## Measured sizes (encoded, v1)

| Message | Bytes |
| --- | --- |
| Button node in a snapshot (label "Send", frame, style) | 27 |
| Text node with a 30-character string | 50 |
| Patch: one toggle flipped (lane envelope included) | 18 |
| Press action (lane envelope included) | 14 |

Frame headers (D29) add 2–4 bytes.
