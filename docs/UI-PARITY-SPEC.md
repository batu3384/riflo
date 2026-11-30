# Riflo UI Parity Spec — wave-2 implementation target

## Desktop workspace

This revision supersedes the desktop library preview and remote-entry
card targets below. The status-surface model still applies.

- Windows and macOS share the same information hierarchy: sidebar navigation,
  a library title and a single summary, a prominent Connect by ID command,
  and saved devices with a separate nearby-discovery section. Platform-native
  window controls and session window ownership stay unchanged.
- Desktop device cards use a restrained graphite-blue surface, one platform
  icon, a textual state, and an always-visible Connect action. Secondary
  actions (including Wake and Forget) live in the separate action menu.
  Filtering applies to saved devices, not to nearby discovery.
- Validate keyboard activation, narrow/large-text layouts, confirmation
  isolation, and real device behavior independently. A passing build is
  not evidence of visual parity or a passing physical-device session.

Status: implementation contract for wave-2 agents. Companion document:
`docs/UX-STATUS-MODEL.md` (status surface rules; this spec references it as
**SM §n**). Design direction: `design-system/riflo/MASTER.md` (v5).
Evidence: live captures of signed macOS build (`/tmp/macos-native-*.png`),
Windows Flutter build (`/tmp/pcshots/*.png`), full source inventory.

Conventions:
- "Flutter" = `apps/flutter/riflo_ui` (Windows product + dev-runnable on macOS).
- "Native" = `apps/apple/RifloMac` + shared `apps/apple/RifloKit/Sources/RifloKit/UI`.
- Token SSOT: Flutter `lib/src/theme/riflo_theme.dart`, `riflo_colors.dart`,
  `riflo_theme_ext.dart`; native `RifloKit/UI/Theme.swift`. Both already
  carry the same numeric values — divergences below are *usage* bugs, not
  token bugs, unless explicitly stated.
- Every item names: component, file, before → after. Items marked
  **[decision]** feed the open-questions list in §12 instead of guessing.

---

## 1. Shell / navigation structure

### 1.1 Sidebar selection capsule inset (Flutter bug)
File: `lib/src/app/riflo_shell.dart` (`RifloSidebar`, ~line 185-285).
Before: selected capsule bleeds to the sidebar's right edge — visible in
`/tmp/pcshots/zoom-sidebar.png`; the native capsule is inset 10 px on both
sides (`MainWindow.swift:85` `.padding(.horizontal, 10)` wraps the column;
item itself has `.padding(.horizontal, 10)` internally).
After: the `Column` inside the sidebar keeps
`RifloSpacing.sidebarPaddingH` (10) horizontal padding for *all* rows
including the selection capsule — the capsule's accent border must never
touch the sidebar hairline. Verify at `sidebarWidthIdeal` (228): capsule
right edge at x = 228 − 10.

### 1.2 Brand subtitle stops being a status surface (both platforms)
Files: `riflo_shell.dart:234-240`, `MainWindow.swift:68-72`.
Before: `sharing ? "Bu Mac paylaşımda"/"Bu bilgisayar paylaşımda" :
"Uzaktan masaüstü"` — per SM R5 this copy is false whenever no session is
active, and per SM R1 it duplicates the hero/tray.
After: subtitle removed entirely; the brand row is `BrandMark(size: 36)` +
"Riflo" wordmark only. Keep the layout height stable (remove the
`Padding(left: 46)` subtitle block in Flutter; remove the second `Text` in
the native `VStack`). Host state continues to be carried by the nav
trailing dot (S6) and the This-device hero (S4).

### 1.3 Trailing dot semantics (already correct both platforms — freeze)
`riflo_shell.dart:260-264`, `MainWindow.swift:110-116`: warning when
sessions > 0, online-green when sharing, dim otherwise. No change; this is
the canonical cross-page indicator per SM §4. Add the same glow shadow in
Flutter for the warning state as for the online state (currently only
`RifloColors.online` gets the glow — `riflo_shell.dart:393`).

### 1.4 Sidebar iconography
Before: Flutter uses Material icons (`Icons.devices_other`,
`Icons.desktop_mac`, `Icons.settings_outlined`) — visually alien to the
macOS SF Symbols (`rectangle.on.rectangle`, `macmini`, `gearshape`).
After: **[decision — icon set, see §12-Q1]** Default pending decision:
keep Material icons but normalize weights/sizes to 15 px w500
(`riflo_shell.dart` already uses size 15 — enforce filled variant when
selected via the existing `selectedIcon` mechanism; currently both states
use the same glyph for Devices/ThisPC, only Settings differs).

### 1.5 Nav structure (no change)
Three sections — Devices / This-device / Settings on desktop; two tabs on
iOS (client-only). The iOS tab bar does not gain a host section.

---

## 2. Window chrome

### 2.1 Windows caption strip surface color
File: `lib/src/app/window_chrome.dart` + `windows/runner` (38 px strip).
Before: strip is opaque black (`/tmp/pcshots/zoom-caption.png`) while the
content below is dark navy — visible seam across the window top.
After: strip background must match the content region it overlays —
`RifloColors.sessionBlack` is correct for the *session* page, but over the
main shell it should sample the shell background (transparent strip letting
`AmbientMeshBackground` show through; if transparency is impractical in
the runner, use `RifloColorsX` mesh base `#FF0D0D0D`…`#FF121212` blend —
pick the static mesh corner color `meshGrayLow` and note the compromise in
one comment). Buttons/hover behavior unchanged — they are correct
platform-native glyphs already.

### 2.2 Caption strip is content-only (already correct — freeze)
Sidebar remains full-height like the native unified-titlebar look
(`window_chrome.dart:146-148` comment documents this). No change.

### 2.3 macOS traffic lights (native, no change)
Native keeps `hiddenTitleBar` with traffic lights over the sidebar. No
parity action — this is correct platform differentiation.

---

## 3. Library page

### 3.1 Kill the duplicated summary (Flutter, worst active violation)
File: `lib/src/app/library_page.dart:216-234`.
Before: `SectionHeader(title: S.savedDevices, detail: S.deviceSummary(...))`
— duplicates the page-header summary and can disagree with it (SM V-dupe-1).
After: `SectionHeader(title: S.savedDevices)` with no detail — matching
native `LibraryView.swift:196` exactly.

### 3.2 Uniform counting (both platforms, SM R6)
Files: `library_page.dart:103-105,153`, `LibraryView.swift:128,167-171`.
Before: header total/online counts mix paired and nearby devices
differently per platform; macOS can even render online > total.
After: implement `deviceSummary` with total = paired count, online =
paired-and-online count — one helper per platform, used only in the S1
header. When no paired devices exist but nearby do, show
`devicesFoundNearby(n)` (this key already exists in both l10n tables —
Flutter's is currently dead) — matching native `summary()`. When the
directory is empty entirely: `scanningNetwork`.

### 3.3 Directory starting/failed surfaces (Flutter gap)
File: `lib/src/app/library_page.dart` + `data/device_directory.dart:9,30`.
Before: `DirectoryStatus.starting/failed` exist in the model but have no
UI — the keys `rifloStarting`/`rifloCouldNotStart` are dead
(`riflo_l10n.dart:168-169`). Native shows `StartingView` /
`ContentUnavailableView` (`LibraryView.swift:64-67`).
After: switch the content region on `directory.status`: starting →
centered spinner + `S.rifloStarting`; failed → centered error block with
`S.rifloCouldNotStart` + message; ready → current content. Mirror the
native structure, using `GlassCard` not a native-looking Apple
ContentUnavailableView clone.

### 3.4 Empty library state — minor alignment
The Nearby devices section remains in place with or without results.
Its labeled indicator follows local discovery startup and availability,
not a page timer. Show results immediately below it and use a static
indicator with reduced motion. When discovery is unavailable, keep saved
devices and Connect by ID usable.

### 3.5 Sharing prompt (already parity — freeze)
`SharingPromptCard` (`library_page.dart:411-450`) matches native
`SharingPrompt` (`MainWindow.swift:240-267`). No change beyond copy
rules in SM §5.

---

## 4. Device cards

### 4.1 Preview iconography — the single largest visual gap
Files: `riflo_widgets.dart` `DevicePreview` (336-413) + `device_model.dart:44-56`
vs native `Theme.swift:144-182` + `Device.swift:62-77`.
Before: every device renders the same filled Material monitor glyph
(`Icons.desktop_windows`-family) — fat, flat, clipart-like
(`/tmp/pcshots/zoom-cards.png`). Native uses per-model ultralight
hierarchical SF Symbols (macmini/macstudio/laptopcomputer/macpro/pc/
iphone/ipad) with a white→0.72 vertical gradient and a soft floor shadow.
After:
1. Use distinct glyphs per platform+form-factor through the existing
   `DevicePlatformX.icon()` mapping — but switch to thin-style Material
   symbols (`Icons.desktop_windows_outlined`, `Icons.laptop_mac`,
   `Icons.phone_iphone`, `Icons.tablet_mac`…) so stroke weight reads
   closer to SF ultralight. **[decision — Q1 icon set]** default: outlined
   Material icons.
2. Keep the existing ShaderMask gradient (already correct) but raise icon
   size factor toward native: native frame is `side * 0.58 × 0.42` —
   verify Flutter's `side * 0.42` square is not visually smaller;
   adjust to width-biased sizing.
3. Floor shadow ellipse exists in Flutter (`riflo_widgets.dart:370-387`)
   but is nearly invisible — match native opacity (`black 0.55`, blur
   `side * 0.03`, offset `side * 0.27` below center; currently positioned
   at `top: side * 0.76` which pushes it too low on squat aspect — align
   to native ratio).

### 4.2 "Etkin" session chip (Flutter gap)
Files: `riflo_widgets.dart:498-507` vs `LibraryView.swift:332-336`.
Before: Flutter card chip shows Online/Nearby only; the dead `S.nearby`
branch in `DeviceCard` never fires (unpaired devices never reach the
paired grid) and there is no in-session indicator.
After: pass live-session presence into `DeviceCard` (the directory knows
active client sessions — plumb the same signal native uses:
`directory.sessions[device.id]?.isAlive`). Chip priority: **Etkin >
Çevrimiçi > nothing** (offline: no chip). Remove the dead Nearby branch.

### 4.3 Subtitle fact-split (both, SM R4.4)
Files: `device_model.dart:88-92`, `Theme.swift:50-54`.
Before/after per SM: online paired → path only ("Yerel ağ" /
"İnternet üzerinden" depending on reachability) — drop the redundant
"Hazır" prefix word; offline with history → `lastConnected(when)`;
offline never-connected → `overInternet` is misleading — **[decision —
Q4]** default: show "Çevrimdışı" / "Offline" (key exists, unused).

### 4.4 Play button + menu button positions (already parity — freeze)
Hover-reveal play circle + bottom-right ellipsis match native.
Native also offsets the ellipsis `padding(.trailing, 70)` to clear the
play button — Flutter already mirrors this layout. No change.

---

## 5. Filter bar

Files: `riflo_widgets.dart:863-902` vs `LibraryView.swift:227-248`.
Before: Flutter selected chip reads as solid blue fill (accent tint over
glass fill alpha-blends to near-opaque); unselected chips show a visible
border; native chips are translucent tinted glass with no visible border.
After:
1. `FilterBar` chips: use `GlassSurface` with `tintOpacity:
RifloGlass.tintFilterActive` (0.55) for selected — but set base fill to
fully transparent for unselected (`fill: Colors.transparent`) so
unselected chips read as borderless glass like native `.regular.interactive()`.
2. Keep capsule shape + padding tokens (already correct:
`filterChipPaddingH/V` 11/6, spacing 6).
3. Position inside the "Kayıtlı cihazlar" row (already correct).

---

## 6. Remote entry card ("Başka ağdaki cihaza bağlan")

Files: `library_page.dart:365-409` vs `LibraryView.swift:142-165`.
Before: Flutter icon sits in a solid accent-tinted circle
(`GlassCircle(tint: accent)` reads opaque) and the row is flat dark;
native uses a plain glass circle with a brand-gradient glyph and a glass
row.
After: `GlassCircle` with no tint (plain glass) + glyph colored with the
brand gradient (use the `ShaderMask` pattern already in `BrandMark`).
Row stays `GlassCard` at `RifloRadius.remoteEntry` — verify the tint is
not set (it currently isn't; the flat look comes from `glassFill` over
the dark mesh, acceptable).

---

## 7. This-device page

### 7.1 Controlled banner gains its action (Flutter, SM R7)
File: `this_device_page.dart:118-141`.
Before: text-only warning banner; no way to act.
After: add trailing `RifloButton(label: S.disconnectAll, destructive: true)`
wired to the directory's terminate-all — matching native
`ThisMacView.swift:80`. (Rust API: verify a terminateAllSessions host call
is exposed over FRB; if missing, that is core work, flag it in the PR.)

### 7.2 Hero icon platform correctness (both platforms)
Files: `this_device_page.dart:210-216`, `ThisMacView.swift:44-47`.
Before: Flutter hardcodes `Icons.desktop_mac` on Windows PCs; native
hardcodes `macmini` on all Macs.
After: choose glyph from the local platform/form-factor (Windows →
desktop_windows outlined; macOS keeps `macmini` unless the model says
laptop — acceptable to stay hardcoded on macOS, low value). Trivial but
user-visible polish.

### 7.3 Clients list vs paired list — semantics fix (both, SM V6)
Files: `ThisMacView.swift:167-185`, `SettingsView.swift:68-91`,
`this_device_page.dart` `_ClientsCard`, `settings_page.dart:195-255`.
Before: two different device lists with near-identical presentation —
"This Mac'e bağlanabilen cihazlar" (host trust store) vs "Eşleşmiş
cihazlar" (client trust store). On the audit machine one showed iPhone,
the other was empty — user-inexplicable.
After: **[decision — Q2]** Default: label-copy clarification only (no
data-model change this wave): the settings card becomes
"Bu cihazdan bağlanılabilen cihazlar" is wrong too — simplest correct
fix: settings list title stays "Eşleşmiş cihazlar" but gains detail
"bu cihazın kontrol edebildiği" / This-device list title gains detail
"bu cihazı kontrol edebilen". Exact copy per SM §5 deck addition.

### 7.4 Host chat surfaces (Flutter)
Per SM R4.3: sidebar badge remains the cross-page indicator; the
This-device chat card keeps the count text but not a second badge chip —
or vice versa. Default: card keeps `S.openChat` button + count text,
sidebar keeps the numeric badge (they are never both needed because the
sidebar badge is precisely for when you are *not* on the page — overlap
is acceptable per SM since they serve different contexts; freeze as-is).
No code change required — documented here so implementers don't "fix" it
inconsistently.

### 7.5 Missing permission concept (Windows)
No action — Windows has no permission surface and none should be invented.

---

## 8. Settings page

Structure is already parity (cards at `settingsCardPadding` 20, radius 22,
fill `settingsCardFill`). Items:

### 8.1 Page title alignment (native bug, fix in native)
Files: `MainWindow.swift:162-168` vs `ThisMacView.swift:18-19`.
Before: "Ayarlar" title is pinned to the page edge (`.padding(.leading, 28)`)
while the cards are centered in a 760 column — on wide windows they
misalign; "Bu Mac" and "Cihazlarınız" titles are inside their scroll
columns and stay aligned. Visible in `/tmp/macos-native-settings.png`.
After: move the Ayarlar title inside `ClientSettingsForm`'s scroll column
(same pattern as ThisMacView) so all three pages share one title geometry.
Flutter already renders the title inside the centered column
(`settings_page.dart:73-78`) — no Flutter change; this is a native fix.

### 8.2 Language picker style
Before: Flutter uses a Material `DropdownButton` in a filled container —
acceptable, but menu items render in a hardcoded `Color(0xFF181D26)` —
replace literal with `RifloColors.sidebarBase` (SSOT rule: no literals).
File: `settings_page.dart:101`. Same literal in `library_page.dart:55` and
`riflo_widgets.dart:579` (`Color(0xEE161B24)` popup) — centralize as a
named token `RifloColorsX.menuSurface`.

---

## 9. Session chrome + overlays

### 9.1 Auto-hide behavior (major interaction divergence)
Files: `session_page.dart:517-527` vs `SessionView+macOS.swift:58-66,174-190`.
Before: Flutter top bar is always visible, full-width glass strip; native
is a centered floating capsule that hides after 4 s idle and reappears
when the pointer approaches the top edge.
After: Flutter adopts the native behavior:
1. Center the chrome as a floating capsule (not full-width) at
   `toolbarTopOffset` 10 — the width collapses to content.
2. Auto-hide after `RifloMotion.chromeHideDelay` (4 s — token already
   exists) when the pointer is not within the top 64 px region and no
   popover is open; reappear on pointer entering the top region.
3. While connecting (pre-`_started`), the minimal capsule stays visible
   (no auto-hide) — unchanged from today.

### 9.2 Chrome contents — fill the gaps
Before: Flutter chrome has device name, stats, quality, monitor picker,
chat, disconnect. Native additionally: mic toggle, speaker/mute,
file browse+send, shortcuts menu, session options (audio/view-only/
monitor), fullscreen.
After (priority order):
1. **Mic toggle** — client mic capture already exists in the engine
   (ledger: mic parity proven); expose in chrome.
2. **Audio mute** when receiving audio.
3. **File actions move into the chrome** — currently two floating circles
   pinned mid-right edge (`session_page.dart:592-626`) which no platform
   has; relocate browse+upload as chrome buttons, delete the floating
   column.
4. **[decision — Q3]** shortcuts menu + view-only + fullscreen: default
   defer (Windows host keyboard-shortcut injection needs design); document
   as follow-up, do not block wave-2.
5. Monitor picker stays as-is (Flutter already surfaces it better than
   native, which buries it in the options menu — native should adopt the
   Flutter placement; see §11).

### 9.3 Telemetry cleanup (SM R5.4)
File: `session_page.dart:489-497,630-648,655-666`.
Before: `wire=N decoded=M` center text and bottom-right
`fps · ms · q= · drop= · gap=` capsule — developer jargon in product UI.
After: gate both behind `kDebugMode` or an env flag (`RIFLO_DEBUG_STATS`);
the user-facing stats remain the `"N fps · N ms"` chrome label +
popover detail (already parity). Remove `drop=`/`gap=` entirely from the
user-visible string even in debug (keep in logs).

### 9.4 Reconnecting card position (unify)
Before: native center card (`SessionChrome.swift:30-37`); Flutter bottom
card (`session_chrome.dart:350-395`).
After: keep Flutter's bottom-card position — it is better (does not
occlude the still-live video during brief drops) and adopt it in native
macOS/iOS as well. **[decision — Q3]** default: bottom card everywhere,
same copy per SM deck.

### 9.5 Failed/untrusted copy (SM R5.6)
File: `session_page.dart:158-161,192-195,214`.
Before: `'${S.connectionFailed}: $error'` — raw FFI error text leaks.
After: map to the typed states only: untrusted → `S.untrustedHost` title
per SM deck with a single "Cihazlara dön"-style action (close); network →
`S.connectionFailed` + retry. Never interpolate the error object into
user copy (log it instead).

### 9.6 Session windowing model (architectural, documented not changed)
Native opens a separate window per session; Flutter replaces the shell
content in-window. **[decision — Q5]** default: keep both (platform-
appropriate); do not rebuild windowing this wave.

---

## 10. Tray / menu bar

### 10.1 Windows tray menu localization (hard violation)
File: `windows/runner/tray_icon.cpp:78-83`.
Before: "Show Riflo"/"Exit" hardcoded English; status row is a disabled
greyed menu item.
After:
1. Push all three strings from Dart over the existing `riflo/shell`
   channel next to `setTrayStatus` (extend the same message or add
   `setTrayMenu` with `{show, status, exit}`); localized per SM deck —
   reuse existing keys `Riflo'yu aç` → new key `trayShow` ("Riflo'yu
   göster"/"Show Riflo") and `Çıkış` → `trayExit` mirroring Apple menu
   wording.
2. Status row stays non-actionable but must not use `MF_GRAYED` dimming
   into invisibility — use the owner-drawn or default-enabled-then-disabled
   style consistently across platforms; simplest honest fix: keep it
   disabled but drop `MF_GRAYED` so it renders at normal brightness.

### 10.2 Stateful tray icon (Flutter/Windows gap, SM R2)
File: `windows/runner/tray_icon.cpp` + Dart `tray_status.dart`.
Before: static R logo in all states; macOS flips
`display`/`display.2`/`display.trianglebadge.exclamationmark`.
After: extend the `setTrayStatus` payload with a `state` enum
(off/ready/controlled) — Dart already computes exactly this in
`TrayStatusPusher.statusText`; native picks one of three prebuilt icon
variants (badge dot overlay on the R glyph is enough — a small
warning-colored dot when controlled). Icon assets: generate 3 variants in
`windows/runner/resources`.

### 10.3 Tray action parity (deferred — decision)
macOS menu bar has connect-to-device quick list, sharing toggle,
disconnect-all, chat entry. **[decision — Q6]** default for wave-2:
add only "Tüm bağlantıları kes" when sessions active (security-relevant,
SM R2/R7) and leave the rest as follow-up.

---

## 11. macOS-native and iOS improvements (same wave, smaller scope)

1. **§8.1 title alignment fix** (native bug).
2. **Adopt Flutter's monitor picker prominence**: move monitor selection
   out of `SessionOptionsMenu` into the macOS toolbar as a segmented
   control when >1 monitor (`SessionView+macOS.swift:146`) — matches the
   Flutter chrome and is more discoverable. iOS keeps it in the options
   menu (space constraint).
3. **Reconnecting card reposition** per §9.4 (shared
   `SessionChrome.swift` — one change covers macOS+iOS).
4. **Library counting fix** per §3.2 (`LibraryView.swift:167-171`).
5. **"Hazır" prefix drop** per §4.3 (`Theme.swift:51`).
6. **Offline-never-connected copy** per §4.3 (`Theme.swift:53`).
7. iOS: no structural changes beyond shared RifloKit ones. The iOS hint
   capsule system (`SessionScreen+iOS.swift:65-76`) stays as-is — it is
   the platform-correct transient surface.
8. Native `ThisMacView` hero: keep — it is the canonical S4 surface. No
   change beyond copy deck.

---

## 12. Open questions (product decisions — minimal list)

- **Q1 — Icon strategy for Flutter.** Material outlined icons (cheap,
  immediate, slightly alien) vs bundling a custom SVG/vector set matching
  SF shapes (costly, best fidelity) vs shipping SF Symbols-derived assets
  (licensing risk — SF Symbols are not licensed for Windows).
  Default if unanswered: outlined Material, per-model mapping.
- **Q2 — Trust-list semantics.** Host-side "devices that can connect to
  me" vs client-side "devices I can control" are asymmetric lists. Merge
  into one trust view (correct long-term, needs core work) or clarify
  copy only? Default: copy clarification this wave.
- **Q3 — Session chrome feature completion.** Shortcuts menu, view-only
  mode, fullscreen control on Windows. Default: deferred; reconnect-card
  unification proceeds.
- **Q4 — Offline-never-connected card copy.** "Çevrimdışı" vs path hint.
  Default: "Çevrimdışı".
- **Q5 — Session windowing on Windows.** In-window (current) vs separate
  windows per session. Default: in-window stays.
- **Q6 — Tray action parity depth.** Default: disconnect-all only.
- **Q7 — Rounded typeface** (carried from ledger): SF Rounded is
  unlicensable for Windows; closest cross-platform rounded geometric sans
  (e.g. Nunito/Manrope) for titles only, or keep Inter everywhere.
  Default: keep Inter everywhere (no new font dependency) unless the user
  wants the rounded feel — in which case titles-only rounded font, body
  stays Inter.

---

## 13. Execution notes for implementers

- Order of safety: §3.1 (dupe removal), §9.3 (telemetry gating), §7.1
  (banner action), §10.1 (tray l10n) are independent quick wins — land
  first. §9.1/§9.2 (chrome) is the largest single item — isolate it.
- Do not touch `crates/` except: terminate-all FRB exposure (§7.1) if
  missing, and tray channel payload (§10.1/§10.2).
- Every strings change goes through `riflo_l10n.dart` tables (both
  languages, both Windows override tables where applicable) and
  `RifloKit/L10n.swift` — never inline literals. New keys required by
  this spec: `trayShow`, `trayExit`, plus the §7.3 detail copy.
- Verification baseline: `flutter test` must stay green (currently
  187/187); native: `swift test` in RifloKit/RifloMac. Visual verification
  protocol: same screenshot set as this audit — window, sidebar zoom,
  caption zoom, cards zoom, filters zoom, tray — compared against
  `/tmp/macos-native-*.png` references.
- Do not regress the sidebar capsule inset when touching the sidebar for
  any reason (§1.1 is a one-line-class bug that keeps coming back).
