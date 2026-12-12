# Cross-cutting

Pairing, security and privacy, performance targets, testing, platform minimums and distribution.

Status: **decided** (see [decisions.md](decisions.md), D79–D84).

## Pairing (D79)

The Transferly QR pattern, made secure:

1. **Mac:** menu bar → *Pair new device* shows a QR code with the host's addresses and port, the **host certificate fingerprint** (D35), and a **one-time pairing secret** valid ~2 minutes.
2. **Phone** (in hand, before going into the viewer) scans it.
3. The phone connects over TLS, **checks the certificate against the fingerprint** (no interception possible) and proves it knows the secret.
4. The phone generates a **hardware-backed device key** (Secure Enclave on iOS, Keystore on Android); the host stores the public key in its paired-devices list.
5. **Afterwards:** Bonjour discovery and **mutual key checks**, no re-scanning.

- **Revoke** a device from the Mac menu.
- **Fallback:** a 6-digit code typed on the phone, if the camera can't be used. *Deferred (P19):* without the pinned fingerprint from the QR, someone in the middle could try all 10⁶ codes offline, so the code needs a PAKE (e.g. SPAKE2) first.

**Phase 2 implementation (P19):**

- **Host identity:** a self-signed EC P-256 certificate made once with `/usr/bin/openssl`, kept as `host.p12` + a random passphrase in `~/Library/Application Support/MACLand` (0600). The fingerprint is SHA-256 of the certificate's DER. On macOS 15+ the key is imported in memory only: in the login keychain, every rebuilt binary got an access prompt, and an unanswered prompt stalled every TLS handshake.
- **The link in the QR:** `macland://pair?v=1&n=<name>&h=<IPv4s>&p=<port>&f=<fingerprint>&s=<secret>` (base64url, no padding). The secret is 16 random bytes, works once, and expires after 2 minutes. `macland-host serve --pair` prints the QR in the terminal; the menu bar app shows it under "Pair a headset…".
- **First Hello:** `Hello.pair` = {secret, device public key (P-256, X9.63), device name}; the host stores the device in `devices.json` and answers `Welcome.auth = PAIRED`.
- **Later Hellos are signed:** `auth_time_ms` + `auth_signature`, ECDSA P-256/SHA-256 (DER) over `"macland-auth-v1" 0x00 | host fingerprint (32) | device ID (UTF-8) 0x00 | time (u64 BE)`. Binding the host fingerprint stops a signature made for one Mac from working on another; the time (±5 min) and a replay cache stop replays. The device's key is checked by its signature, so there's no client certificate in TLS.
- **Refusals:** `Welcome.auth` says why (`UNPAIRED`, `BAD_SECRET`, `BAD_SIGNATURE`), then `Goodbye(UNPAIRED)`, and the host closes. The client shows "not accepted by the Mac".
- **Tools:** `macland-host devices` / `revoke <id|all>`; `desktop-sim --pair LINK` (keys in `~/.macland/desktop-sim`), `macland-host probe --pair LINK`. The mock host stays plain TCP with no auth (`desktop-sim --mock`).
- Shared test vectors (`AuthTests.testSharedVectors`, `PairingTest`) keep the Swift and Kotlin message and link byte-identical.

## Security and privacy (D80)

| Threat | Protection |
| --- | --- |
| Someone on the same Wi-Fi | Can't connect without pairing; can't read (TLS); can't intercept (pinned certificate) |
| Lost phone | Revoke from the Mac; its key is useless alone |
| Text in streamed apps (web pages, messages) | **Displayed only.** The client never executes streamed content or treats it as instructions. |
| The host's permissions (Accessibility, Screen Recording, Input Monitoring) | **Local network only.** No internet relay or remote access in v1. |
| Sensitive apps | Excluded apps, streaming indicator, pause (D27); rate limits and destructive checks (D77) |
| Data collection | **No telemetry.** Logs stay local. Speech recognition on-device only. |

## Performance targets (D81)

Acceptance criteria for v1:

| Metric | Target |
| --- | --- |
| Frame rate | Steady 60 fps, < 1% dropped frames |
| Head motion → image update | < 20 ms (local rendering) |
| Action → ack, local Wi-Fi | < 20 ms |
| Action → visible result | < 150 ms typical |
| New window → first content | < 300 ms |
| AX read, typical window | < 100 ms |
| Bandwidth | idle < 1 KB/s · typing < 10 KB/s · scrolling < 50 KB/s |
| Client memory (iPhone 11, 4 GB) | < 400 MB |
| Host CPU (M1) | < 10% of a core idle with panels, < 30% active |
| Thermal | 30 min at steady 60 fps on iPhone 11, room temperature, before any step-down |

## Testing (D82)

| Layer | How |
| --- | --- |
| Client without a Mac | **Mock host** replaying recorded AX dumps (scrubbed of personal content) plus scripted patches; also usable by contributors |
| Host without a phone | **Mock client** sending scripted actions |
| Shared Kotlin | Fast JVM unit tests: input state machine, dwell, layout rules, patch application, prediction and rollback |
| Protocol | Golden protobuf fixtures shared by Swift and Kotlin; fuzzing the frame decoder |
| Host integration | Against a **small SwiftUI test app** with known controls. GitHub's macOS runners can't be granted Accessibility permission, so **integration tests run locally** (or on a self-hosted Mac later); CI runs unit tests only |
| Panels | Compose screenshot tests |
| Device | Frame-time logging; **30-minute thermal soak** on the iPhone 11 |
| Fast iteration | **Desktop simulator:** a JVM window running the shared scene and input logic, mouse as head |

## Platforms and distribution (D83, D84)

| | Decision |
| --- | --- |
| Order | **iOS client first**, Android once the shared core works (confirms P1) |
| Host language | **Swift** (confirms P2) |
| License | **Apache-2.0** (confirms P6) |
| Minimum versions | **iOS 17+** (iPhone 11 is supported through iOS 27), **Android 10+ / API 29** (thermal status API), **macOS 14+** |
| Distribution | Host: notarized GitHub releases + Homebrew cask. iOS: TestFlight. Android: GitHub release APKs, F-Droid later (confirms P7). Notarization and TestFlight need the paid Apple Developer account; until then, build from source. |
| Names | **MACLand** (phone), **MACLand Host** (Mac) |
| v1 scope | **Mac-linked, plus Home and Cinema** (D86, see [standalone.md](standalone.md) and [roadmap.md](roadmap.md)). |
