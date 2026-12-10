# Sync and action channels

How host and client talk: tree patches and pixels to the phone, actions and text back. Goals: low latency for the user's actions, low bandwidth, fast recovery from Wi-Fi drops.

Status: **decided** (see [decisions.md](decisions.md), D28–D36). Supersedes proposal P4 (WebSocket first).

Message definitions per lane: [protocol.md](protocol.md) and [`proto/`](../proto/README.md).

## 1. Transport (D28)

**TLS 1.3 over TCP, with our own length-prefixed framing.**

| Option | Why not (for v1) |
| --- | --- |
| WebSocket | No browser involved, so its framing adds nothing; same head-of-line issue as raw TCP |
| QUIC | First-class on Apple, but no practical QUIC socket library for Kotlin on Android |
| WebRTC data channels | Heavy setup for mostly small, reliable messages (kept for video, see D36) |

- **Head-of-line blocking** is handled on the sender: large messages are split into ≤ 16 KB chunks and interleaved by priority, so an action waits behind at most one chunk (~1 ms on local Wi-Fi). `TCP_NODELAY` is on.
- **Works over any byte stream**, so the same protocol runs over a USB link later.

### Where the code lives

| Piece | iOS client | Android client | Mac host |
| --- | --- | --- | --- |
| Socket + TLS | Network.framework (`NWConnection`), custom certificate verification | Java sockets / `SSLSocket` with a pinning trust manager | Network.framework (`NWListener`) |
| Framing, chunking, priority scheduler, protocol logic | shared Kotlin (`commonMain`) | shared Kotlin | Swift |

Ktor's TLS configuration is built on JVM trust-manager classes and its docs list HTTPS limits on Kotlin/Native, so the socket layer is native per platform behind a small `expect`/`actual` byte-pipe interface.

## 2. Lanes (D29)

| Lane | Priority | Direction | Contents |
| --- | --- | --- | --- |
| 0 | highest | phone → Mac | **Actions:** press, set value, increment/decrement, focus, scroll, show menu, text input |
| 1 | | Mac → phone | **Acks and local input:** action results, plus mouse/trackpad/shortcut events from headset input mode (D67; pointer deltas merged per frame) |
| 2 | | both | **Control:** hello/resume, window subscriptions (detail level), window list, ping/pong |
| 3 | | Mac → phone | **Patches:** tick patches, style/font table additions |
| 4 | | Mac → phone | **Snapshots:** chunked, deflate-compressed |
| 5 | lowest | Mac → phone | **Blobs:** icons, pixel patches. Chunked; cancelled when the panel leaves view |

### Frame format

```
varint   length        // of everything after this field
uint8    lane
varint   message_id    // only for chunked lanes (4, 5)
varint   chunk         // only for chunked lanes: chunk_index << 1 | last
bytes    payload       // protobuf (a whole message, or one chunk of one)
```

- The `last` flag is the **low** bit, so a small chunk index stays one byte.
- Lane 4 payloads (snapshots) are `varint raw_length` + raw DEFLATE (RFC 1951) of the encoded `SnapshotLane`; the exact length lets both sides decode into a buffer of the right size.
- Limits: frames ≤ 4 MB, reassembled messages ≤ 32 MB; anything else closes the connection.
- Test vectors shared by the Kotlin and Swift implementations: [`fixtures/frames/v1.txt`](../fixtures/frames/v1.txt).

Implemented in `client/shared-core` (`dev.macland.core.protocol`) and `host/Sources/MLProtocol/Framing.swift`.

## 3. Per-window consistency (D30)

- While a window's snapshot is in flight, the host **holds and merges that window's patches**, then sends one patch based on the snapshot's revision. The client never buffers or reorders.
- The client **acks the latest applied revision per window** (on the control lane, piggybacked on pings when idle).
- Revision mismatch → client requests a fresh snapshot (D7).

## 4. Backpressure: latest state wins (D31)

When the client falls behind (slow Wi-Fi, busy or throttled phone), queues must not grow:

- The host measures bytes in flight and ack lag per window.
- A lagging window gets a **lower tick rate**: more merging, last value per field wins.
- Pending blobs for panels out of view are **dropped**; snapshots for windows downgraded to `summary` are cancelled.

The phone sees slightly coarser updates, never a growing delay.

## 5. Instant actions (D32)

Every action carries a client sequence number `seq`, the target node ID and the window revision the client saw.

1. **Predict locally, immediately:** toggles flip, buttons show pressed, selection highlights move, typed text appears.
2. **Ack:** host replies `{seq, ok | error(reason)}` on lane 1, then the real result arrives as a normal patch.
3. **Reconcile:** the confirming patch replaces the prediction. On error, or no confirmation within ~500 ms (after the last after-action check, D22), the prediction **rolls back** with a subtle shake.
4. **Typing:** pending local edits are rebased onto incoming `text_edit` ops (collaborative-editor style), so the caret never jumps.
5. **Gone targets:** if the node no longer exists, the host rejects with `target_gone` rather than acting on whatever now occupies that spot. Coordinate clicks are only used in pixel regions, which name the region they target.

## 6. Reconnect and resume (D33)

- The hello carries a **resume token** and the client's revision per window.
- The host keeps a **ring buffer of the last few seconds of patches per window**. If it covers the gap, it replays just those; otherwise it sends a snapshot.
- Session font and style tables survive a resume; a new session starts them fresh.

## 7. Heartbeat and clock (D34)

- **Ping/pong every 1 s** with timestamps: round-trip time and host/client clock offset (needed later for reprojecting video frames).
- **No pong for 3 s** → panels show a "reconnecting" state; the client keeps retrying with backoff.
- RTT feeds the prediction timeout in D32.

## 8. Discovery and security (D35)

- **Discovery:** Bonjour service `_macland._tcp`, with the pairing QR code as a fallback (it carries host address and port).
- **Security:** TLS 1.3, with the host's certificate exchanged at QR pairing and **pinned** by the client. Pairing details are part 8 (cross-cutting).

## 9. Video (D36)

Whole-window pixel mode and live regions (video, games, remote rendering) use a **separate WebRTC path**, reusing VRMac's pipeline, added after the semantic path works. It is negotiated over the control lane.

## Bandwidth targets (to validate in spike S4)

| Situation | Target |
| --- | --- |
| Idle, several panels open | < 1 KB/s (pings + acks) |
| Typing / clicking in one panel | < 10 KB/s |
| Scrolling a long list | < 50 KB/s (row ranges + scroll offsets) |
| Opening a new window | snapshot under ~10 KB compressed, typical |
| Action → ack round trip, local Wi-Fi | < 20 ms |
