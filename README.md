# Riflo

A personal remote-desktop system — macOS/iOS/Windows — built on QUIC (iroh)
with end-to-end encryption, hardware video encode/decode, multi-session
support and zero-config LAN discovery. The macOS and Windows code is
GPL-licensed open source; see the License section below.

Control your Mac from an iPhone, iPad, another Mac or a Windows PC with
end-to-end encrypted, low-latency access. No dependencies — no cloud account,
no subscription, no central server; your devices talk directly.

## Features

- **End-to-end encryption** — QUIC/TLS 1.3; keys are generated on-device and
  no server can see the traffic (even when a relay is used)
- **Hardware video** — VideoToolbox HEVC/H.264 on macOS, Media Foundation on
  Windows; the "sharp text" profile uses software x264 for 4:4:4 full color
- **Up to 120 fps** streaming, adaptive bitrate, client fps-ceiling negotiation
- **Concurrent multi-sessions** — multiple clients on one host over a shared
  capture/encode pipeline (fan-out)
- **Multi-monitor spanning** — two displays merged into a single canvas with
  span-aware input
- **Zero configuration** — mDNS/Bonjour discovery on LAN, iroh relay on the
  internet (or your own relay: `docs/self-host-relay.md`)
- **Pairing security** — single-use PIN or QR; locked after 5 wrong attempts;
  per-device access revocation
- **Clipboard** (text + PNG image, 16 MiB), **file transfer** and a remote
  **file browser**, **in-session chat**, **microphone** (client → host speakers)
- **Privacy shield** — blank the physical screen during sessions (macOS)
- **iOS background continuity** — audio sessions stay alive in the background
- **Turkish/English UI** — full localization with an in-app language picker
- Windows host + client: tray app, QR pairing, LAN discovery, single-file exe
  (static CRT)

## Architecture

```
crates/            Rust core — networking, protocol, identity, Windows host/client
  riflo-net        QUIC (iroh) transport, sessions, pairing, discovery
  riflo-protocol   wire format: video/audio/input/clipboard/file/chat
  riflo-ffi        C ABI bridge (for the Apple side)
  riflo-winapp     Windows tray app (host + client)
  riflo-host-win   Windows capture/encode/injection
apps/apple/        Apple side (Swift)
  RifloCore        FFI wrapper
  RifloMedia       capture, VideoToolbox/x264 encode, decode, Metal render
  RifloKit         shared macOS+iOS session engine and UI
  RifloMac         macOS app (menu bar + host)
  RifloIOSApp      iOS app
docs/              architecture, protocol, security model, ADRs
```

Details: `docs/ARCHITECTURE.md`, `docs/PROTOCOL.md`, `docs/SECURITY.md`.

## Building

Prerequisites: Rust (stable), Swift 6 / Xcode 26, `brew install x264` for the
sharp profile on macOS. `cargo-xwin` for the Windows target.

```sh
cargo test --workspace                              # Rust core tests
cd apps/apple/RifloMac && swift build               # macOS app
scripts/package-macos-app.sh release                # dist/Riflo.app
scripts/testflight-ios.sh                           # iOS .ipa
cargo xwin build --release --target x86_64-pc-windows-msvc -p riflo-winapp
```

After adding new FFI symbols, run `cargo build -p riflo-ffi` before the Swift
build (refreshes the static library).

## Security model

The threat model, pairing cryptography and known limits are documented
honestly in `docs/SECURITY.md`. Summary: Ed25519 identity key pairs, no
trust-on-first-use — every device is paired explicitly, PINs are single-use
and brute-force locked.

## License

This repository is licensed under **GNU GPL v3 or later** (`LICENSE`).

- The macOS binary contains x264 (GPL v2+) — distributed macOS builds are
  therefore subject to GPL terms, and this repository is the corresponding
  source.
- The iOS and Windows binaries contain **no** x264 code.
- Third-party attributions: `NOTICE`.

Copyright © 2026 Batuhan Yüksel.
