# Riflo Architecture Specification

Status: target specification. Implementation 2026-11-26: C ABI (`riflo-ffi`), no UniFFI. Windows app: Flutter (`apps/flutter/riflo_ui`) — the legacy native `riflo-winapp` (tray + webui) was retired in FAZ5; no WinUI 3. Session-0 lifecycle: `riflo-winservice`. Session, clipboard and file transfer live in `riflo-net`. The current work list is in `AGENTS.md`.  
Scope: low-latency remote desktop between macOS, Windows and iOS, LAN-first.

## 1. Architectural Goals

Riflo is not three separate apps but a single system with thin platform layers. Networking, protocol, identity, session state, input normalization, audio and adaptive bitrate decisions live in the Rust core. The platform side only handles:

- screen and system audio capture,
- hardware video encode/decode,
- zero-copy presentation to GPU surfaces,
- OS input injection,
- OS secure key storage and the user interface.

Hard constraints:

1. No Electron, Chromium, WebView, React Native or Flutter.
2. No avoidable copies into CPU memory on the media path.
3. Telemetry only shows measured values; unmeasurable fields read `N/A`.
4. No per-frame heap allocation in hot-path loops; frame pools, ring buffers and reused encode buffers are mandatory.
5. No `unwrap`, `expect`, `panic` or `unimplemented` in production code.

## 2. Layer and Crate Boundaries

```text
┌──────────────────────────────────────────────────────────────┐
│ Native UI                                                    │
│ macOS SwiftUI/AppKit · iOS SwiftUI · Windows WinUI 3         │
└──────────────▲────────────────────────────────┬─────────────┘
               │ UniFFI control/state           │ C ABI media/input pointers
┌──────────────┴────────────────────────────────▼─────────────┐
│ riflo-ffi                                                   │
│ session API, event callbacks, zero-copy frame bridge        │
└──────────────▲────────────────────────────────┬─────────────┘
               │ typed results                  │ raw frame/NAL/input buffers
┌──────────────┴────────────────────────────────▼─────────────┐
│ riflo-core                                                  │
│ session state machine, ABR, FEC/PLI, cursor, clipboard, file│
├──────────────────────────────────────────────────────────────┤
│ riflo-net                                                   │
│ QUIC, LAN discovery, NAT traversal, relay, WoL              │
├──────────────────────────────────────────────────────────────┤
│ riflo-protocol                                              │
│ fixed binary headers, stream/datagram codecs                │
├──────────────────────────────────────────────────────────────┤
│ riflo-crypto                                                │
│ Ed25519 identity, OS key-store interface, pairing primitives│
└──────────────────────────────────────────────────────────────┘
```

Platform host engines sit in the platform adapter layer, not below the core:

- `RifloMac`: ScreenCaptureKit, VideoToolbox, Metal, CGEvent.
- `riflo-host-win` + `RifloService`: DXGI Desktop Duplication, MFT/NVENC/AMF/QSV, D3D11, SendInput, WASAPI.
- `RifloShared`: shared Metal renderer and VideoToolbox decoder on the Apple side.

## 3. Connection and Session Setup

Connection priority in order:

1. **LAN:** `EndpointId` and direct UDP addresses are learned from the `_riflo._udp.local.` mDNS record. QUIC connects directly to that address.
2. **P2P:** without LAN, the iroh hole-punching flow is used. The relay is only a first-contact and NAT traversal helper.
3. **Relay:** behind symmetric NAT or restricted networks, traffic keeps flowing through the relay as encrypted QUIC. The relay cannot see plaintext media or input.
4. **WoL:** a Magic Packet is sent to the LAN for a known offline/sleeping device. WoL is only meaningful on networks with layer-2 access.

The QUIC connection is established with the `riflo/1` ALPN. The Ed25519 `EndpointId` is the connection identity. Authorization is mandatory in addition to authentication: if the peer is not in the host's `Trusted Peers` list, the session is closed.

## 4. QUIC Channel Model

| Channel | Transport | Priority | Data |
|---|---|---:|---|
| `AudioDatagram` | QUIC datagram | highest | 20 ms Opus frames |
| `VideoDatagram` | QUIC datagram | high | MTU-safe video NAL fragments |
| `InputStream` | reliable stream | highest | HID scancodes, mouse, cursor coordinates |
| `ControlStream` | reliable stream | high | capability, monitor, quality, telemetry, PLI/IDR |
| `ClipboardStream` | reliable stream | normal | clipboard metadata and content |
| `FileTransferStream` | reliable stream | low | quota-limited file transfer |

The detailed bit layout is in `PROTOCOL.md`.

## 5. Media Pipeline

### 5.1 Sender: macOS

```text
ScreenCaptureKit SCStream
  └─ CVPixelBuffer (IOSurface-backed)
      └─ VTCompressionSession (HEVC/AV1/H.264, real-time low-latency)
          └─ encoded sample / NAL pool
              └─ riflo-net video fragmenter
                  └─ QUIC unreliable datagram
```

Rules:

- `showsCursor = false`; the cursor travels on its own channel.
- B-frames are off.
- `RealTime = true`, `MaxFrameDelayCount = 1`, low-latency rate control on.
- The capture timer follows the display refresh rate; idle FPS drops when nothing changes.

### 5.2 Sender: Windows

```text
IDXGIOutputDuplication
  └─ ID3D11Texture2D
      └─ MFT/NVENC/AMF/QSV encoder (same D3D11 device/context)
          └─ encoded bitstream pool
              └─ riflo-net video fragmenter
                  └─ QUIC unreliable datagram
```

`GetFrameDirtyRects` and `GetFrameMoveRects` are only used to improve capture/encode decisions; no unsafe partial-update protocol that would break bitstream integrity is applied.

### 5.3 Receiver: Apple

```text
QUIC datagram reassembly
  └─ access unit / frame buffer pool
      └─ VTDecompressionSession
          └─ CVPixelBuffer
              └─ CVMetalTextureCache
                  └─ Metal shader NV12/P010 → RGB
                      └─ CAMetalLayer
```

### 5.4 Receiver: Windows

```text
QUIC datagram reassembly
  └─ access unit / frame buffer pool
      └─ D3D11VA / Media Foundation decoder
          └─ ID3D11Texture2D
              └─ IDXGISwapChain1 / WinUI SwapChainPanel
```

## 6. Threading and Timing Model

The goal is that no thread ever blocks the UI and that media hot paths run short and predictably.

| Thread/task | Responsibility | Rule |
|---|---|---|
| UI main | window, HUD, user actions | never blocks on network/encode/decode calls |
| capture | OS frame callback | hands frame ownership to the encoder queue |
| encoder | codec submission | no network I/O inside blocking encoder callbacks |
| network runtime | QUIC I/O, streams/datagrams | bounded queues; old video drops when congested |
| decoder | compressed frame decode | delivers only ready surfaces to render |
| render/present | Metal/D3D presentation | vsync/ProMotion aligned, applies back-pressure |
| input injector | OS input injection | ordered and low-latency; never shared with file work |
| audio | capture/playback | fixed 20 ms frames, adaptive jitter buffer |

Tokio is used only for network and control tasks. GPU API callbacks must not block on the Tokio runtime for long.

## 7. Latency and Resource Budget

For LAN 1080p60 the glass-to-glass target of `< 15 ms` breaks down as:

| Stage | Target |
|---|---:|
| capture delivery | ≤ 2 ms |
| hardware encode | ≤ 4 ms |
| packetize + QUIC transmit | ≤ 1 ms |
| LAN propagation/jitter | ≤ 2 ms |
| reassembly + decode submit | ≤ 3 ms |
| render/present | ≤ 3 ms |
| **Total** | **≤ 15 ms** |

Resource targets:

| State | Target |
|---|---:|
| macOS idle agent RAM | < 50 MB |
| Windows idle agent RAM | < 65 MB |
| iOS idle RAM | < 45 MB |
| active 1080p/1440p streaming RAM | < 180 MB |
| active streaming CPU | < 10% |

These values are verified in release profile with `footprint`, Instruments, Windows Performance Analyzer and `tracing` measurements.

## 8. Back-pressure and ABR

Video datagrams are unreliable. An old video frame can never overtake a new one.

- Every access unit carries a `frame_seq`.
- The fragmenter uses MTU-safe payloads; the default ceiling is compatible with a 1200-byte UDP payload target.
- The reassembler drops frames that expire or fail to complete.
- On a missing keyframe or a frame incomplete for too long, a `RequestKeyframe` control message is sent.
- ABR evaluates RTT, jitter growth and loss rate in a 100-200 ms measurement window.
- Bitrate reductions apply within 200 ms; if needed the FPS tier steps down 120 → 60 → 30.
- The file transfer stream is low-priority and additionally capped by a byte/sec quota.

## 9. Telemetry Truthfulness

The UI only shows values from these sources:

- QUIC connection RTT and loss statistics,
- real decode/render frame times,
- bitrate/FPS reported by the encoder,
- active path information (`LAN`, `P2P`, `Relay`) — `N/A` when the path cannot be observed,
- codec information — verified through encoder capability negotiation.

No field is initialized with fixed placeholder values like `60 FPS` or `4 ms`. Without measurement the UI field is hidden or shows `N/A`.

## 10. FFI Boundary

Two separate bridges are used:

1. **UniFFI:** device list, pairing, session open/close, settings, typed errors, current telemetry.
2. **C ABI:** high-frequency media and input data. Raw pointer + length or a shared ring buffer. Ownership on the Rust side is explicitly documented; the pointer becomes invalid when the callback returns.

UniFFI does not carry hot-path media data.

## 11. Error Model

- Crate boundaries use typed errors via `thiserror`.
- Only safe, user-comprehensible error text reaches the UI.
- Protocol parse errors reject the connection; no partial objects are left in memory.
- Network hot-path errors are reported with bounded log sampling; no per-packet logging.

## 12. Phase 1 Implementation Scope

Implemented in phase 1:

- `riflo-protocol`: ALPN, stream preamble, frame codec, datagram codec, ping/pong, video/audio fragment headers.
- `riflo-crypto`: Ed25519 device identity, signing/verification, keyring-based OS secure storage interface, in-memory test store.
- `riflo-net`: iroh/QUIC endpoint, direct LAN connections, `_riflo._udp.local.` mDNS advertiser/browser, trusted-peer checks, stream helpers, datagram ping/pong RTT measurement, WoL Magic Packet.
- LAN integration tests: mutual Ed25519 authentication, reliable stream messaging, datagram RTT measurement.

Media codecs, input injection, audio and UI are outside this phase's scope.

## Phase 2 Status

- `riflo-core`: MTU-safe video fragmenter, pool-based reassembler (zero hot-path heap allocation), AIMD-based ABR controller (loss/jitter-driven, 120/60/30 fps tiers), session state machine, hash-cached hardware cursor model.
- `riflo-net::DatagramDispatcher`: ping/pong RTT measurement, video fragment and audio routing on a single datagram channel; old-video dropping under congestion with real drop counters. The single-consumer limitation from phase 1 was removed.
- `apps/apple/RifloMedia` (Swift): ScreenCaptureKit capture (showsCursor=false, NV12 IOSurface), VideoToolbox HEVC low-latency encode (B-frames off, real-time), VTDecompressionSession decode, Metal NV12→RGB zero-copy rendering. The hardware encode→decode roundtrip was tested with synthetic NV12 frames; the screen capture path requires system permission and could not be verified in this environment.
- `crates/riflo-host-win` (Rust/windows-rs): DXGI Desktop Duplication capture (with dirty-rect metadata) and a Media Foundation hardware HEVC encoder (NVENC/AMF/QSV, zero-copy sampling from GPU textures via `MFCreateDXGISurfaceBuffer`). Cross-compilation and clippy are clean for `x86_64-pc-windows-msvc`; runtime verification on Windows hardware was not possible in this environment. ICodecAPI low-latency/B-frame controls are noted as shortcuts.
