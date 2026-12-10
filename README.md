# MACLand

A visionOS-inspired spatial OS for phones in Cardboard-style VR viewers, with your Mac as the host.

> **Status:** design complete (decisions D1–D126), project skeleton builds in CI; spikes next. Try the [3D UI kitchen sink](https://claude.ai/artifact/8TRdqWmLp6MB7rc5wtCC74) ([source](design/kitchensink/)). See the [roadmap](docs/roadmap.md) for v1 scope.

![The MACLand shell (kitchen sink)](design/kitchensink/screenshots/1-home.jpg)

## The idea

- **Client (iOS first, then Android):** a spatial shell you wear in a cheap phone viewer. Head-gaze reticle, dwell-to-select, pinch via the rear camera, passthrough, windows anchored in your room.
- **Host (macOS):** instead of mirroring pixels, the host reads each Mac app's **accessibility tree** (the same structure VoiceOver and computer-use agents rely on) and streams it as structured UI. The client **rebuilds every window as native spatial UI** and sends interactions back as accessibility actions. Pixels are streamed only where there is no structure (images, video, canvases).

The result: crisp text even on low-resolution phones, tiny bandwidth, gaze targets that snap to real controls, and Mac apps that can be re-laid-out for space (toolbars as ornaments, the menu bar as a gaze menu, sidebars as separate panels).

## Docs

| Doc | What's in it |
| --- | --- |
| [Vision](docs/vision.md) | Product concept, modes, input, spatial and shell features |
| [Architecture](docs/architecture.md) | Platform split, client renderer, host, transport, protocol |
| [Data model](docs/data-model.md) | Node table, patches, styles, encoding: light and low-bandwidth |
| [Capture](docs/capture.md) | Reading Mac apps: queues, notifications, stable IDs, diffing, pixels |
| [Protocol](docs/protocol.md) | Kinds, flags, actions, messages per lane, versioning ([schemas](proto/README.md)) |
| [Code structure](docs/code-structure.md) | Repo layout, modules, native boundary, threading, codegen, CI |
| [Channels](docs/channels.md) | Transport, lanes, backpressure, instant actions, reconnect |
| [Scene and layout](docs/scene-layout.md) | Legibility, world vs user layer, window manager, spatial rules |
| [Rendering](docs/rendering.md) | Frame pipeline, text sharpness, glass, thermals |
| [Interaction](docs/interaction.md) | Gaze and dwell, dock tools, physical buttons, Mac headset input mode |
| [First run and errors](docs/first-run-and-errors.md) | Setup flow, permissions, error states and reconnecting |
| [UI design](docs/ui-design.md) | Liquid glass style, window controls, launcher, dock, Control Center, keyboard ([mockups and kitchen sink](design/README.md)) |
| [Action router](docs/action-router.md) | Turning phone actions into real effects on the Mac |
| [Cross-cutting](docs/cross-cutting.md) | Pairing, security, performance targets, testing, platforms |
| [Standalone](docs/standalone.md) | One OS with window sources; Home and Cinema in v1 |
| [Semantic streaming](docs/semantic-streaming.md) | Rebuilding Mac UI from the accessibility tree, in detail |
| [Roadmap](docs/roadmap.md) | De-risking spikes, phases, exit criteria, risks |
| [Decisions](docs/decisions.md) | What's decided, what's proposed, open questions |

## What it can't do

MACLand can't run other installed phone apps inside the headset, on iOS or Android: the platforms don't allow it. Without a Mac, it runs its own built-in apps (Home and Cinema in v1).

## First target hardware

- iPhone 11 (A13, 4 GB RAM, 1792×828 LCD at 60 Hz)
- MacBook Air M1 (host and dev machine)
- Any Cardboard-style viewer, ideally with a cutout for the rear camera

## Repo layout

```
proto/        protobuf schemas (single source of truth for host and clients)
fixtures/     golden protocol messages, scrubbed AX dumps
client/       Gradle KMP: shared-core, shared-ui, desktop-sim, mock-host, ios/, android/
host/         Swift package + menu bar app (MACLand Host)
tools/        ax-explorer (spike S1), proto-check
docs/         design docs
```

See [client/README.md](client/README.md) and [host/README.md](host/README.md) to build.

## License

Apache-2.0 (see [Decisions](docs/decisions.md), D83). A `LICENSE` file will be added with the first code.
