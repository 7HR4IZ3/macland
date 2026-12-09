# Decisions

## Decided

| # | Decision |
| --- | --- |
| D1 | **Host is macOS, clients are phones in Cardboard-style viewers.** |
| D2 | **Clients target both iOS and Android.** First test device: iPhone 11. Dev/host machine: MacBook Air M1. |
| D3 | **Kotlin Multiplatform + Compose Multiplatform for the clients, with native parts where needed.** Go fully native per platform only if Kotlin proves too limiting. |
| D4 | **Semantic streaming:** rebuild Mac windows from the accessibility tree rather than only streaming window video. Pixels are a fallback. |
| D5 | **Open source.** |
| D6 | **Project name: MACLand** (repo `macland`), public. |

## Proposed (not yet confirmed)

| # | Proposal | Why |
| --- | --- | --- |
| P1 | iOS client first, Android after the shared core proves out | Test device is an iPhone 11 |
| P2 | Mac host in Swift | ScreenCaptureKit, AX API, CGEvent, VideoToolbox have no Kotlin equivalent |
| P3 | Protocol in protobuf (Wire for Kotlin, swift-protobuf for Swift) | One schema, no drift between host and clients |
| P4 | WebSocket transport first; video channel later | Tree diffs are small; video only needed for pixel mode |
| P5 | Faithful mode before spatial mode | Proves the pipeline before layout heuristics |
| P6 | Apache-2.0 license | Matches the Cardboard SDK; permissive for contributors |
| P7 | Host distributed outside the App Store (notarized GitHub releases + Homebrew cask) | Needs non-sandboxed access to other apps |

## Open questions

- License choice (P6)?
- Minimum iOS / Android versions?
- Should standalone (no Mac) mode ship in v1, or linked mode only?
- Which viewer(s) to treat as reference hardware?
- Name for the host app vs. the client app?
