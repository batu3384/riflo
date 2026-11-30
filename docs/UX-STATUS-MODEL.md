# Riflo Status Surface Model — one rule-set for all three platforms

Status: proposed standard, wave-2 implementation input.
Scope: every user-visible string, dot, badge, banner, icon or menu row that
communicates *state* (as opposed to navigation or static help copy) in
RifloMac, RifloIOS and the Flutter app (Windows + dev macOS).
Evidence base: full source inventory of all three apps (file:line citations
below) plus live screenshots of the signed macOS build and the Windows
Flutter build (`/tmp/pcshots/`).

---

## 1. Product state enumeration

These are the ONLY states the product knows how to be in. Every status
surface in every app must be derivable from this table — no surface may
invent ad-hoc state combinations.

### 1.1 Host states (this device is the controlled side)

| ID | State | Condition |
|----|-------|-----------|
| H0 | Remote access off | sharing disabled |
| H1 | Ready | sharing enabled, 0 sessions, permissions/infra OK |
| H1a | Ready but degraded | sharing enabled, 0 sessions, missing permission (macOS) or identity not yet created |
| H2 | Being controlled | sharing enabled, ≥1 active session |
| H3 | Approval pending | a connection request is waiting for the local user's decision (time-boxed, 30 s) |

Notes:
- H2 is **security-relevant**: someone is looking at this screen and can
  move the mouse *right now*. It is never a passive fact.
- H1 and H0 are **configuration states**, not events. They do not deserve
  persistent screen real estate beyond the one canonical surface.
- Session count is a property of H2, not a separate state.

### 1.2 Client states (this device is the controlling side)

| ID | State | Condition |
|----|-------|-----------|
| C0 | Library idle | no session, directory ready |
| C0a | Starting | directory/backend initialising |
| C0b | Directory failed | backend could not start (e.g. no network permission) |
| C1 | Connecting | session stream opened, awaiting host ack/video |
| C2 | Connected | video flowing |
| C3 | Reconnecting | drop detected, backoff attempt N/4 in flight |
| C4 | Failed | terminal failure (incl. untrusted — needs re-pairing) |
| C5 | Video paused | connected, video suspended (iOS background) |

### 1.3 Per-device states (library rows/cards)

| ID | State | Condition |
|----|-------|-----------|
| D1 | Online + paired | LAN discovery live, trusted — can connect now |
| D2 | Nearby + unpaired | LAN discovery live, not trusted — pair first |
| D3 | Reachable via internet only | paired, no LAN address (relay/hole-punch path) |
| D4 | Offline | paired, not seen; may carry last-connected timestamp |
| D5 | In active session | a live session to this device exists on this client |

---

## 2. Surface taxonomy

Each platform has exactly these surfaces. Nothing else may carry state.

| Surface | Platform | Class |
|---------|----------|-------|
| **S1 — Library header summary** | all | ambient |
| **S2 — Device card subtitle** | all | ambient |
| **S3 — Device card chip** (top-right) | all | ambient |
| **S4 — Home/This-device hero status line** | macOS, Windows | ambient |
| **S5 — Controlled banner** | macOS, Windows | **attention** |
| **S6 — Sidebar/nav trailing dot** | macOS, Windows | ambient |
| **S7 — Tray / menu-bar status row** | macOS, Windows | ambient |
| **S8 — Tray / menu-bar icon** | macOS, Windows | ambient |
| **S9 — Session chrome** (toolbar + stats) | all | ambient |
| **S10 — Session phase overlay** (connecting/reconnecting/failed) | all | attention |
| **S11 — Approval prompt** | macOS, Windows | **blocking attention** |
| **S12 — Toast/snackbar** (transient confirmations) | all | transient |
| **S13 — Empty states** (library empty, filter empty, chat empty) | all | static help, not state |
| **S14 — Badges** (unread chat) | all | ambient |

Surfaces that must NOT exist:
- State text in the brand area of the sidebar (currently both macOS and
  Windows render `host.running ? "Bu Mac paylaşımda" : "Uzaktan masaüstü"`
  under the wordmark — `MainWindow.swift:70`, `riflo_shell.dart:237`).
  The brand area is not a status surface; see rule R1.
- Raw telemetry as user-facing text (see rule R6).
- Disabled/greyed menu rows used as labels (current Windows tray,
  `tray_icon.cpp:80-81`); a menu row that can never be clicked is not a
  surface, it is noise. The tray/menubar status must be a proper first-row
  item like the macOS `MenuBarExtra` (`MenuBarContent.swift:12`) — or a
  header section, but consistently styled across platforms.

---

## 3. The rules

### R1 — One fact, one surface per screen (deduplication)

Any single fact may be rendered **at most once** within any one visible
screen. If two surfaces would say the same thing, the higher-priority
surface wins and the other is removed or repurposed.

Priority order for host state (high → low):
**S5 controlled banner > S11 approval prompt > S4 hero status > S7 tray/menubar text > S6 nav dot > S8 tray icon.**

Current violations:
- **V-dupe-1 (Flutter, worst):** the library header summary and the
  "Kayıtlı cihazlar" section header BOTH render `deviceSummary(...)`
  (`library_page.dart:153` vs `library_page.dart:222`) — and with
  *different inputs* (header counts all devices incl. unpaired nearby,
  section header counts paired only), so the same screen can show two
  different numbers in identical format. Visible in
  `/tmp/pcshots/final-verify-window.png`: "2 cihaz · 0 çevrimiçi" twice.
  macOS does NOT have this duplication (`LibraryView.swift:196` —
  SectionHeader without detail); it is a Flutter-only addition and must
  be removed.
- **V-dupe-2 (macOS):** `HostService.statusText` is rendered verbatim in
  the menu bar (`MenuBarContent.swift:12`) AND in the This-Mac hero
  (`ThisMacView.swift:53`). When the window is open both are visible
  (menu bar is always on screen). Rule application: the hero keeps it
  (it is the canonical ambient host surface in the window); the menu bar
  row stays because the window is usually closed — this is the *same
  surface class in two contexts*, allowed ONLY because exactly one is
  visible per context. The real violation is inside the window itself:
- **V-dupe-3 (both desktops):** during an active session on the
  This-device page, the screen simultaneously shows: sidebar subtitle
  "Bu Mac paylaşımda" / "Bu bilgisayar paylaşımda", sidebar trailing dot
  (warning color), hero status "1 cihaz bağlı", and the controlled
  banner "Bu Mac şu anda uzaktan kontrol ediliyor". Four overlapping
  statements of one fact. Rule application: banner + hero stay (they say
  different things — see R3), sidebar dot stays as the cross-page
  indicator, **brand subtitle stops being a status surface** (R5).

### R2 — Being controlled is security-relevant: always visible somewhere (escalation)

Whenever H2 (being controlled) is true, an unambiguous indication must be
visible **even if the main window is closed**. On macOS this is the
menu-bar icon flip to `display.trianglebadge.exclamationmark`
(`HostService.swift:62`) plus the menu status row. On Windows the tray
icon must change the same way — currently it is a static R logo in all
states (`tray_icon.cpp:41`), violating R2's spirit: the greyed menu text
is invisible until the user opens the menu.

Within the window, H2 must produce:
1. the controlled banner (S5) on the This-device page — with the
   disconnect action (see R7);
2. the nav trailing dot in warning color (S6) — so the state is visible
   from other pages too;
3. nothing else. The hero (S4) shows the count because the hero is the
   canonical host surface.

### R3 — Ambient vs attention

- **Ambient** surfaces may restate configuration state (H0/H1) in exactly
  one place per screen. They never use warning/danger colors for H0/H1.
- **Attention** surfaces (S5, S10, S11) are for states that need a
  decision or awareness *now*: being controlled, approval pending,
  connection failed, reconnecting. Only these may use `Riflo.warning` /
  `Riflo.danger` tints.
- H1 ("ready for connections") is never attention-styled. H0 is never
  attention-styled. Currently the sidebar subtitle treats H1 as if it
  were worth a permanent green-adjacent claim — it is not.

### R4 — What may never be duplicated or surfaced

1. Session count may appear in exactly one text surface per screen
   (hero on This-device page; tray/menubar when window closed). Never in
   two text surfaces on the same screen.
2. "Sharing enabled" as a binary fact: hero toggle position + status
   line carry it. The brand subtitle must not.
3. Chat unread count: one badge only. Currently Flutter renders it in
   the sidebar item badge (`riflo_shell.dart:267`) AND in the This-device
   chat card (`this_device_page.dart` `_HostChatCard`) AND inside the
   chat panel — sidebar badge + card badge is a violation when both on
   screen. Rule: the badge lives on the surface that opens the chat
   (sidebar item OR card, not both); the card keeps the count text, the
   sidebar badge is the cross-page indicator — exactly one per screen.
4. Device online/offline: card chip + card subtitle must not restate the
   same fact in words twice. The chip carries the state (D1/D2/D5), the
   subtitle carries *complementary* info (path or last-connected), never
   the same word. Currently Flutter subtitle `"Hazır · Yerel ağ"`
   duplicates the "Çevrimiçi" chip's meaning (`device_model.dart:89` vs
   `riflo_widgets.dart:501`). Rule: when chip = Online, subtitle shows
   path ("Yerel ağ" / "İnternet") — one fact each. (This is the existing
   Apple split; keep it, drop the redundant word "Hazır".)

### R5 — Copy rules (both languages)

1. **Sentence case, concise, no redundancy.** State texts are fragments,
   not sentences with trailing commentary.
2. **Never claim activity that is not happening.** "Bu Mac paylaşımda" /
   "This Mac is being shared" is false whenever no session is active —
   sharing *enabled* is not sharing. This string is the single most
   complained-about copy and is **retired** by this model. Replacement
   logic:
   - H2 in progress: activity wording is acceptable ("being controlled")
     because it is true — but it belongs only to S5/S7.
   - H1: "Bağlantılara hazır" / "Ready for connections".
   - H0: "Uzaktan erişim kapalı" / "Remote access is off".
3. **One phrasing per fact, across all surfaces.** Today three different
   phrasings describe H2:
   `trayOneDeviceControlling` ("Bir cihaz bu Mac'i kontrol ediyor"),
   `devicesConnected(n)` ("{n} cihaz bağlı"),
   `controlledRemotely` ("Bu Mac şu anda uzaktan kontrol ediliyor").
   Canonical mapping (copy deck in §5): banner = security wording,
   count surfaces = count wording, and they must never both appear in a
   way that restates; the singular/plural count form is the ONLY
   count phrasing.
4. **No telemetry jargon in user-facing text.** Flutter session page
   renders `wire=N decoded=M` (`session_page.dart:492`) and
   `q=… drop=… gap=…` (`session_page.dart:655-666`). These are developer
   diagnostics and violate the copy contract; they move behind a debug
   flag. User-facing stats remain `"60 fps · 12 ms"` (already the Apple
   form, `SessionChrome.swift:124-128`).
5. **No mixed-language surfaces.** The Windows tray menu hardcodes
   "Show Riflo" / "Exit" in English (`tray_icon.cpp:78,83`) while the
   status row is localized — the same menu must be one language. Native
   menu strings are pushed from Dart where l10n lives (same pattern as
   the existing `setTrayStatus` push, `tray_status.dart`).
6. **Errors are sentences with a next step.** Keep the existing good
   examples (`wrongOrExpiredCode`, `deviceUnreachable`) as the template:
   what happened + what to do. Never a bare error object interpolation
   (`'${S.connectionFailed}: $error'`, `session_page.dart:214` — leaks
   Rust/FFI text into UI).

### R6 — Counting semantics must be uniform

`{total} cihaz · {online} çevrimiçi` means, on every platform:
- total = count of **paired** devices (the library is a paired-devices
  library; nearby unpaired devices are a separate section),
- online = count of those paired devices currently online.

Current violations: macOS header mixes paired-total with all-online
(`LibraryView.swift:128,168-170` — `total = pairedDevices.count` but
`online = devices.filter(online).count` including unpaired); Flutter
header uses all-devices total AND the section header re-counts paired —
the two disagree on screen. One formula, one surface.

### R7 — Attention surfaces must carry their action or explicitly refuse it

- The controlled banner (S5) offers "Tüm bağlantıları kes" / "Disconnect
  all" on macOS (`ThisMacView.swift:80`) but the Flutter banner is
  text-only (`this_device_page.dart:118-141`) — a violation: an attention
  surface without its action is anxiety without agency. Add the action
  or (not recommended) drop the banner.
- Approval (S11) must be visible even when the window is closed —
  macOS uses a floating `NSPanel` (`HostPrompts.swift`); Flutter/Windows
  renders the approval overlay *inside the shell* (`riflo_shell.dart:91`)
  which is invisible when the window is closed to tray. This is a
  functional gap, not just a consistency one: approval requests time out
  unanswered. Windows needs a native prompt surface (small topmost
  window or tray-driven activation).

### R8 — Platform symmetry of surfaces

| Surface | macOS | Windows/Flutter | iOS |
|---------|-------|-----------------|-----|
| S1 library summary | ✓ | ✓ | ✓ |
| S2/S3 card subtitle+chip | ✓ | ✓ (no D5 "Etkin" chip — gap) | ✓ |
| S4 hero status | ✓ | ✓ | n/a (client-only) |
| S5 controlled banner + action | ✓ | partial (no action) | n/a |
| S6 nav dot | ✓ | ✓ | n/a (tab bar; no host) |
| S7 tray/menubar status row | ✓ | ✓ (style violation: greyed disabled row) | n/a |
| S8 stateful tray icon | ✓ | ✗ static — gap | n/a |
| S9 session chrome | ✓ auto-hide capsule | ✓ always-visible bar (divergence — see UI-PARITY-SPEC) | ✓ handle+idle collapse |
| S10 phase overlay | ✓ | ✓ | ✓ |
| S11 approval prompt | ✓ floating panel | ✗ in-window only — gap | n/a |
| S12 toasts | ✓ alerts | ✓ snackbars | ✓ hint capsules |

iOS is client-only by design ("iPhone kontrol eden taraftır",
`LibraryView.swift:516`): host surfaces are n/a there and must not
appear. The shared `RifloKit` library already enforces most of this.

---

## 4. State → surface matrix (normative)

For each state, exactly these surfaces render. Everything else stays silent.

### Host

| State | Window open | Window closed |
|-------|-------------|---------------|
| H0 off | S4 hero: "Uzaktan erişim kapalı" + S6 dim dot. Nothing else. | S7 row "Uzaktan erişim kapalı", S8 plain icon |
| H1 ready | S4 hero: "Bağlantılara hazır" + S6 green dot | S7 row "Bağlantılara hazır", S8 "sharing" icon variant |
| H1a degraded | S4 hero: permission/identity notice (macOS permissions card already exists) | same as H1 + menubar row "İzin bekleniyor" (macOS only) |
| H2 controlled | S5 banner (warning tint) with disconnect action + S4 hero count "{n} cihaz bağlı" + S6 warning dot | S7 row count wording + S8 alert-badge icon |
| H3 approval | S11 blocking prompt (owns attention; no other surface may repeat the request) | same — prompt must appear over anything |

### Client session

| State | Surface |
|-------|---------|
| C1 connecting | S10 center card: "X bağlanıyor…" + path hint + cancel. No chrome yet (Flutter currently shows a half-chrome capsule — unify). |
| C2 connected | S9 only. No additional "connected" text anywhere. |
| C3 reconnecting | S10 bottom card (macOS uses center card — pick one position per platform form-factor; see spec) with attempt count. |
| C4 failed | S10 center card: cause in plain language + single primary action (retry or back-to-devices for untrusted). |
| C5 video paused | S10 lightweight card (iOS only). |

### Library

| Fact | Surface |
|------|---------|
| Paired total + online count | S1 header summary — once |
| Local discovery starting, active, or unavailable | A persistent labeled status in the Nearby devices section, independent of result count and saved-device filters |
| Backend starting/failed | S1 area shows starting/failed instead of summary — Flutter currently lacks this entirely (dead keys `rifloStarting`/`rifloCouldNotStart` in `riflo_l10n.dart:168-169`; `DirectoryStatus.failed` has no UI) |
| Per-device state | S3 chip (state) + S2 subtitle (path or last-connected) |
| Active session to a device | S3 chip variant "Etkin" (D5) — macOS has it (`LibraryView.swift:332-333`), Flutter does not — parity gap |

---

## 5. Copy deck (canonical strings)

Key naming follows the existing Flutter `riflo_l10n.dart` keys; Apple keys
are the Turkish source strings. New/changed strings marked ★.

| Key | TR | EN | Used in |
|-----|----|----|---------|
| remoteAccessOff | Uzaktan erişim kapalı | Remote access is off | S4, S7 (H0) |
| readyForConnections | Bağlantılara hazır | Ready for connections | S4, S7 (H1) |
| waitingForPermission | İzin bekleniyor | Waiting for permission | S4, S7 (H1a, macOS) |
| devicesConnected | {count} cihaz bağlı | {count} devices connected | S4, S7 (H2 count) |
| controlledRemotely | Bu cihaz şu anda uzaktan kontrol ediliyor ★ | This device is being controlled right now ★ | S5 banner only |
| disconnectAll | Tüm bağlantıları kes | Disconnect all | S5 action, S7 menu action |
| deviceSummary | {total} cihaz · {online} çevrimiçi | {total} devices · {online} online | S1 only |
| scanningNetwork | Ağ taranıyor | Scanning the network | S1 fallback |
| statusOnlinePath | Yerel ağ | Local network | S2 subtitle (D1) |
| statusInternetPath | İnternet üzerinden | Over the internet | S2 subtitle (D3) |
| lastConnected | Son bağlantı {when} | Last connected {when} | S2 subtitle (D4) |
| chipOnline | Çevrimiçi | Online | S3 chip (D1) |
| chipNearby | Yakında | Nearby | S3 chip (D2 — within nearby section only) |
| chipActive | Etkin | Active | S3 chip (D5) |
| connectingTo | {name} bağlanıyor… | Connecting to {name}… | S10 |
| reconnecting | Bağlantı yeniden kuruluyor… | Reconnecting… | S10 |
| reconnectAttempt | Deneme {attempt}/4 | Attempt {attempt}/4 ★ (drop the trailing speculation clause — it is noise) | S10 |
| connectionLost | Bağlantı koptu. | Connection lost. | S10 |
| untrustedHost | Yeniden eşleştirme gerekli ★ | Re-pairing required ★ | S10 title |
| sessionPaused | Görüntü durdu | Video paused | S10 (iOS) |

Explicitly retired/changed:
- `thisMacShared` ("Bu Mac paylaşımda" / "Bu bilgisayar paylaşımda") —
  retired as a status string; the brand subtitle becomes the static word
  "Uzaktan masaüstü" / "Remote desktop" or is removed entirely (spec:
  removed, see UI-PARITY-SPEC §2).
- `trayOneDeviceControlling` — retired; H2 uses the count form
  `devicesConnected(1)` everywhere (one phrasing).
- `controlledRemotely` loses "Bu Mac"/"Bu bilgisayar" platform-forked
  wording in favor of "Bu cihaz"/"This device" — one string, no
  per-platform override table entries needed for it.
- Session telemetry lines (`wire=…`, `q=… drop=…`) — not user copy;
  behind debug flag.
- Windows tray "Show Riflo"/"Exit" — must be localized
  ("Riflo'yu göster"/"Çıkış" or matching Apple menu wording
  "Riflo'yu aç"/"Çıkış", already in `L10n`).

---

## 6. Non-goals and explicit non-changes

- The macOS menu bar extra is the *richest* host surface (status, toggle,
  disconnect-all, chat, connect-to-device quick list). Windows tray does
  not have to reach feature parity in this wave — but its status row and
  icon must follow R2/R5, and localization is mandatory. Menu action
  parity is flagged in UI-PARITY-SPEC as a follow-up decision.
- iOS gains no host surfaces.
- The permission-needed state (H1a) is macOS-only; Windows has no
  equivalent concept today (no surface invented for it).
- Directory `.starting/.failed` surfaces exist on Apple; Flutter must add
  them (they are client states C0a/C0b, surfaced in S1 area + empty
  region), reusing the already-translated dead keys.
