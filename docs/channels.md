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

- **Head-of-line blocking** is handled on the sender: large messages are split into chunks and interleaved by priority, and bulk lanes (4–5) may only run a small, receiver-confirmed window ahead (D130), so an action waits behind at most about one chunk. Chunks are ≤ ~5 ms of airtime at the measured rate, 1–16 KB (D131). `TCP_NODELAY` is on. (Spike S4 showed priority alone isn't enough: bytes already in the socket buffer go first.)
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

**Phase 2 implementation (P20):**

- Every Welcome carries a fresh 16-byte token. A session that drops without a Goodbye (and wasn't refused or broken by a protocol error) is **parked for 2 minutes** with its subscriptions; the windows it had stay captured, so their revisions carry on.
- A reconnect sends the token and its revision per window in an authenticated Hello. The token is bound to the device ID and works once. A session that hasn't noticed the drop yet (the host's 15 s watchdog) is closed as superseded.
- Each window keeps a **ring of its last 10 s of patches** (at most 512). A window whose gap the ring covers gets the missed patches in order (chained by `base_rev`); otherwise it gets a snapshot. A snapshot clears the ring.
- Tables: the client keeps its tables on a resume; the host starts its per-session record empty, so a replayed or later patch may send an entry the client already has (harmless: IDs are host-wide).
- Client: one `ClientSession` for the whole run; `start()` again on each reconnect. `Welcome.start = RESUMED` keeps windows, models and pending predictions; anything else clears them. The desktop simulator reconnects after 100 ms, backing off to 2 s, and drops a link that has had no pong for 3 s (D34).
- Measured on the dev Mac (`desktop-sim --drop-at 4000:4000`): 4 s offline → Activity Monitor resumed with 9 replayed patches and Calculator with none; 15 s offline → Activity Monitor got a snapshot (past the ring), Calculator replayed 2 patches.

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

## Spike S4: transport latency (2026-12-10)

Measured with `tools/transport-bench`: TLS 1.3 over TCP with `TCP_NODELAY` (Network.framework on both sides), the host's real framing and lane scheduler (`Framing.swift`, compiled into the bench unchanged), and bench payloads sized like the real messages (action 16 B, ack 13 B, patch 200 B, snapshots 64 KB in 16 KB chunks). Per phase: 300 actions at 50 Hz, patches at 30 Hz echoed back, and, in load phases, a continuous snapshot stream on lane 4. The load phases differ only in how far the host may write ahead:

| Mode | Rule |
| --- | --- |
| naive | up to 4 MB handed to Network.framework |
| limit64 | ≤ 64 KB handed over and not yet consumed by the stack |
| credit128 | ≤ 128 KB beyond what the client has confirmed receiving (the client credits every chunk on the control lane) |
| adaptive | credit window = measured delivery rate × (min RTT + 20 ms), floor 32 KB |

**Mac only** (M1 Air, client and server on the same Mac; no radio). Action → ack, p50 / p95:

| Path | Handshake p50 | Idle | adaptive | credit128 | limit64 | naive |
| --- | --- | --- | --- | --- | --- | --- |
| Wi-Fi address (192.168.x) | 4–5 ms | 0.4 / 0.7 ms | 2.3 / 6.3 ms | 0.8 / 2.8 ms | 2.7 / 6–87 ms | **3.4 / 6.3 s** |
| 127.0.0.1 | 4 ms | 2.5 / 33 ms | — | 0.9 / 1.7 ms | 3.3 / 39 ms | **0.8 / 2.2 s** |

**iPhone 11 over home Wi-Fi.** The link was poor: the Mac on 2.4 GHz channel 11, 20 MHz, −73 dBm, MCS 1 (34 Mbit/s PHY rate); router ping averaged 69 ms (max 247 ms) with the Mac nearly idle; the bench got 1–3 Mbit/s. Two runs 15 minutes apart:

| | Handshake p50 | Idle action → ack (p50 / p95) | Idle patch → echo | Under load (best mode) |
| --- | --- | --- | --- | --- |
| Run 1 | 87 ms | 41 / 120 ms | 24 / 150 ms | (phases contaminated by the naive backlog; bench fixed afterwards) |
| Run 2 | 1.1 s (max 18 s) | 6.0 / 6.7 s | 6.9 / 7.9 s | adaptive 751 / 1,335 ms; credit128 1.1 / 1.8 s; limit64 5.4 / 8.6 s; naive 16.6 / 18 s |

What this shows:

- **TLS and framing cost nothing that matters.** On the Mac the whole path adds well under 1 ms; the handshake is 4–5 ms locally and ~90 ms over Wi-Fi.
- **The lane scheduler alone does not bound action latency.** Priority only applies to frames still in the scheduler. Bytes already handed to Network.framework and the kernel's send buffer go first, so with a deep write-ahead an action waits behind *megabytes*, not one chunk: 0.8–3.4 s even with no radio. Limiting writes by the stack's "content processed" callbacks (limit64) isn't enough either, because the socket buffer still fills. **Only receiver-confirmed credit kept the queue short** (p95 1.7–2.8 ms on the Mac). See D130.
- **On a slow link the window and the chunk size must scale with the measured rate.** At ~1 Mbit/s a fixed 128 KB window is ~1 s of queue and one 16 KB chunk is ~130 ms of airtime, so an action can't beat that floor. The adaptive window did best on the phone (751 ms vs 1.1 s for credit128) but its 32 KB floor was still ~370 ms at the measured 0.7 Mbit/s. See D130 and D131.
- **The < 20 ms action → ack target (D81) is not validated.** It holds without a radio; on this Wi-Fi the idle round trip alone was 41 ms p50 in the better run and the link is the bottleneck. Rerun on a decent 5 GHz link before treating D81 as met or missed. Client-side prediction (D32) is what keeps the UI responsive on links like this one.
- **Practical notes for the host:** the macOS application firewall blocks incoming connections to the host until the user allows them (a system prompt on first listen; loopback is unaffected), so first-run (D118) needs a step for it. Bonjour advertises a randomized `<uuid>.local` hostname for the service, which resolved and connected fine from the phone (over IPv6 link-local).
