# Execution Ledger — Flutter Pivot + Full Remediation Program

## Decision frame (user-approved)
- Flutter pivot: YES — webui receives ZERO further investment, wholesale deletion at Flutter parity.
- Windows UI must be a replica of the macOS SwiftUI design language.
- UAC/secure-desktop input piping: post-FAZ5.
- Windows "Tumu" span capture: hidden in picker for now, implementation later if wanted.
- 4:4:4 sharp-text encoder: post-release quality mode.

## Rulings log
- Ruling: /tmp one-off diagnostic scripts are NOT imported into repo — canonical set already in scripts/windows-e2e/, importing ephemeral diagnostics would violate the no-junk rule. Cost if wrong: regenerate small scripts when needed.
- Ruling: webui-specific bugs (dead toggles, XSS in index.html, DOM chat panel, reconnect chain duplication) are intentionally NOT fixed — dead code walking. Cost if wrong: Windows users keep broken settings toggles until Flutter parity lands; accepted trade.
- Ruling: core/protocol/host-side bugs ARE fixed now because Flutter rides the same core.

## Batch plan
### Batch 1 (parallel, in flight)
- SA-rust-core (e783a1c9): session ack protocol + close-reason observability + trust determinism. Files: crates/riflo-protocol, riflo-net, riflo-crypto, riflo-ffi, riflo-winapp/src/host.rs, RifloE2EHarness/main.swift
- SA-swift-core (2724d869): monitor sentinel+stomp+reconnect restore, input race, zombie host, ABR config merge, decoder reconfigure+teardown. Files: RemoteSession, InputInjector, HostController, HostService, DecodeEngine, CaptureEngine
- SA-swift-ui (55907e8b): Enter key 0x28, focus steal, tap threshold, panel idle, l10n coverage, KeyBar sticky mods. Files: RemoteCanvas+iOS, SessionScreen+iOS, SessionChrome, FileBrowser, LibraryView, L10n, RifloIOSApp
- SA-flutter-theme (f9b84dd4): token extraction + Flutter theme replica. Files: apps/flutter/riflo_ui/lib/src/theme/**

### Batch 2 (after batch-1 reviews)
- Flutter shell + navigation replica + device library + pairing flow
- Windows host core hardening (encoder cache, annexb fallback, fps control, audio align, service races)
- macOS host hardening wave 2 (accept-loop spawn-per-conn, remoteSpeaker leak, context leaks)

### Batch 3
- Flutter session: video texture pipeline + input (normalized 0-65535 from day one) + multi-monitor + chat
- PC e2e session-drop closure proof

### Batch 4
- Flutter parity: files/settings/reconnect/cursor/WoL
- Connect-race attempt-token structural fix in Rust core

### Batch 5
- Webui execution: delete assets/webui, webview deps, IPC/frame ring chains
- Installer refresh, macOS notarization, production Mac pair dogfooding
