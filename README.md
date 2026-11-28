<div align="center">
  <img src=".github/logo.png" width="128" height="128" alt="Riflo logo">
  <h1>Riflo</h1>
  <p><strong>End-to-end encrypted remote desktop for macOS, iOS and Windows — no cloud account, no subscription, no middleman.</strong></p>

  <p>
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--or--later-blue" alt="License"></a>
    <img src="https://img.shields.io/badge/protocol-QUIC%20%2F%20TLS%201.3-informational" alt="Protocol">
    <img src="https://img.shields.io/badge/platforms-macOS%20%C2%B7%20iOS%20%C2%B7%20Windows-lightgrey" alt="Platforms">
    <img src="https://img.shields.io/badge/UI-T%C3%BCrk%C3%A7e%20%2F%20English-red" alt="Languages">
  </p>
</div>

---

Riflo is a personal remote-desktop system built on a single Rust core. Your devices pair directly with each other using Ed25519 device keys and talk over QUIC — LAN first, over the internet through encrypted relay fallback or your own self-hosted relay. There is no account system, no central server, and nothing that can see your traffic.

## Features

| Area | What you get |
|---|---|
| **Security** | End-to-end encryption (QUIC/TLS 1.3), Ed25519 device identity, explicit pairing — no trust-on-first-use. Single-use PIN/QR pairing locked after 5 wrong attempts, per-device revocation that also terminates live sessions |
| **Video** | Hardware HEVC/H.264 encode/decode (VideoToolbox / Media Foundation), up to 120 fps, adaptive bitrate with client-driven quality profiles, and a 4:4:4 full-color "sharp text" mode (x264, macOS) |
| **Multi-monitor** | Two displays merged into one continuous canvas with span-aware input |
| **Multi-session** | Concurrent clients on one host over a shared capture/encode pipeline — a second device never kicks the first |
| **Input** | USB-HID layout-independent keyboard (incl. hardware keyboards on iPad), trackpad/touch gesture engine with acceleration, scroll, drag, right-click |
| **Audio** | System audio streaming with adaptive jitter buffer + microphone forwarding from client to host speakers |
| **Files & clipboard** | Text + PNG clipboard sync (up to 16 MiB), drag-drop file transfer with SHA-256 integrity, and a full remote file browser |
| **Connectivity** | Zero-config mDNS discovery on LAN, iroh hole-punching over the internet, self-hostable relay, Wake-on-LAN |
| **Experience** | In-session chat, connection-quality telemetry (real measured values only), privacy shield that blanks the host's physical screens, iOS background session continuity, Turkish/English UI with in-app language picker |

## Quick start

```sh
git clone https://github.com/batu3384/riflo.git && cd riflo
cargo test --workspace                      # Rust core
cd apps/apple/RifloMac && swift build       # macOS app
scripts/package-macos-app.sh release        # → dist/Riflo.app
```

Prerequisites: Rust (stable), Xcode 26 / Swift 6, `brew install x264` (sharp mode), [`cargo-xwin`](https://github.com/rust-cross/cargo-xwin) for the Windows target. iOS packaging: `scripts/testflight-ios.sh`. Windows: the app is Flutter (`apps/flutter/riflo_ui`) — built on a Windows PC with `flutter build windows` (see `scripts/windows-e2e/` for the deploy pipeline); the Rust bridge cross-checks from macOS via `cargo xwin check -p rust_lib_riflo_ui --target x86_64-pc-windows-msvc`.

Then: launch Riflo on the Mac, enable remote access, show the pairing QR — scan it from the iPhone or enter the code on another device. Done.

## Architecture

```mermaid
flowchart LR
    subgraph Client["Client — iOS · macOS · Windows"]
        UI[Native UI] --> RC[Session engine]
        RC --> DEC[HW decode + GPU render]
    end
    subgraph Core["Rust core — shared by all platforms"]
        NET[QUIC transport<br>iroh · mDNS · relay · WoL]
        PRT[Binary protocol<br>video · audio · input · clipboard · files · chat]
        ID[Ed25519 identity<br>pairing · trust store]
    end
    subgraph Host["Host — macOS · Windows"]
        CAP[Screen capture] --> ENC[HW encode / x264 4:4:4]
        INJ[OS input injection]
    end
    Client <-->|encrypted QUIC| Core
    Core <--> Host
```

| Path | Role |
|---|---|
| `crates/` | Rust core: `riflo-net` (QUIC/iroh transport, sessions, pairing), `riflo-protocol` (wire format), `riflo-ffi` (C ABI), `riflo-host-win` (Windows capture/encode/input) + `riflo-winservice` (Session-0 agent) |
| `apps/flutter/riflo_ui` | Windows app — Flutter UI + Rust bridge (`rust_lib_riflo_ui`), host and client |
| `apps/apple/RifloMedia` | Capture, encode, decode, Metal rendering, input injection |
| `apps/apple/RifloKit` | Shared macOS+iOS session engine, UI, localization |
| `apps/apple/RifloMac`, `RifloIOSApp` | Platform apps |
| `docs/` | [Architecture](docs/ARCHITECTURE.md) · [Wire protocol](docs/PROTOCOL.md) · [Security model](docs/SECURITY.md) · [Self-host relay](docs/self-host-relay.md) · [ADRs](docs/ADR/) |

## Security model

Every device generates its own Ed25519 key pair, stored in the OS keychain/credential manager. Nothing is trusted implicitly: pairing requires a single-use code or QR scan on the host's screen, and five wrong attempts lock pairing. Revoking a device terminates its active sessions immediately. The honest threat model — including what is *not* protected — is documented in [docs/SECURITY.md](docs/SECURITY.md).

## Platform status

| | macOS | iOS | Windows |
|---|---|---|---|
| Host (controlled) | ✅ | — | ✅* |
| Client (controlling) | ✅ | ✅ | ✅* |

\* Windows (Flutter app) host and client verified end-to-end on real hardware — video, audio, input, clipboard, chat, files, mic. Service (lock-screen/UAC) support is partial.

## License

GPL v3 or later — see [LICENSE](LICENSE). The macOS binary contains x264 (GPL v2+); iOS and Windows binaries contain no x264. Third-party attributions: [NOTICE](NOTICE).
