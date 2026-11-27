# Riflo Design System — v3 (Raycast/Linear discipline)

> This file is not a leftover from the first pass (teal/orange Aurora); it is the final v3 language.
> Research summary: competitors (Screens 5, Jump Desktop, Parsec) are premium through
> content, not decoration; Apple 2025 HIG declared glass-everywhere an anti-pattern;
> the Linear/Raycast formula = neutral layers + single accent + hairlines + typographic hierarchy.

## Principles

1. **Content is the hero** — no decorative gradients/glows/auroras. Every pixel carries information.
2. **Depth comes from layers** — surface ladder + 1px hairlines; not shadows and glow.
3. **Single accent** — semantic colors only carry meaning (green=online, red=danger).
4. **Native-first** — SF Symbols, system typography, 4/8px spacing grid.
5. **Empty states are designed** — every empty state is one sentence + one CTA.

## Color tokens (dark-first; light adaptive)

| Token | Dark | Usage |
|-------|------|-------|
| canvas | `#07080A` | background |
| surface | `#0D0D0D` | sidebar, recessed areas |
| elevated | `#101111` | cards, inputs |
| card | `#121212` | raised cards |
| hairline | `#242728` | all borders (1px) |
| text | `#F4F4F6` | primary text |
| textSecondary | `#CDCDCD` | secondary |
| textTertiary | `#9C9C9D` | captions, placeholders |
| accent (blue) | `#57C1FF` | connection actions, selection |
| online (green) | `#59D499` | online/status only |
| danger | `#FF6161` | revoke, errors, emergency disconnect |
| warning | `#FFC533` | pending approval |

**Primary CTA:** white background + black text (enabled) → degrades to ghost style (disabled).
**Destructive:** danger-colored text, never a filled red button.
Radius: cards 10, buttons/inputs 8. Borders are always hairlines, never colored glows.

## Typography

- Page title: title2 semibold + caption description
- Section header: 11pt medium, textTertiary, wide tracking, uppercase
- Card title: body medium; meta: subheadline textTertiary
- Mono only for PIN/identity/peer-id — digit-box PIN fields 34×44, radius 8

## Signature patterns

- macOS: hidden titlebar + custom sidebar (elevated pill when selected, live status line at the bottom)
- iOS: immersive session fullScreenCover; list header fixed, content scrolls
- Copy feedback: checkmark + symbolEffect micro-interaction
- iOS 26 scroll-edge inset is system behavior — not overridden, respected

## Anti-patterns (forbidden)

- Gradient mesh/aurora backgrounds, glowing cards, glass-everywhere
- Multiple accent colors shouting on the same screen
- Content squeezed into decorative icon tiles (colored boxes carrying no information)
- Narrow leading-aligned columns that waste screen space (content is centered)

## v4 direction decision (user-approved) — AnyDesk/RustDesk model

The competitor set was corrected to AnyDesk+RustDesk. v4 design direction:
- **Single-screen density** — every control at hand in one window instead of a 4-tab split
- **Your own ID as hero** — large, one-click copyable; the peer ID input beside it
- **In-session HUD richness** — latency/quality indicators always visible, audio/clipboard toggles one click away
- **Live/last-seen screen previews on device cards** (like RustDesk favorites)
- Information density > minimalism; remote desktop users want speed

Status (v4): macOS single-screen consolidation, iOS hero parity, macOS+iOS live session HUD and macOS+iOS last-seen preview cache implemented. The trusted-device chain was fixed end-to-end (client-store direction, FFI trustedPeerIds parse bug, live list refresh); trusted cards have preview+Connect+online dot. Error/connecting UX is visible on both platforms; the WAN/iroh path and host approval chain (zero frames pre-approval, 30s timeout enforcement) verified end-to-end — positive resolution (resolveApproval(true) → frames=40), auto-accept (frames=58) and the active-session card are proven; the approval alert resolves the device name from the host store. The pairing PIN now refreshes automatically after consumption/TTL — the banner never shows a stale PIN. A protocol-level thumbnail service for live previews is deliberately in the backlog for security-model reasons; it must not mean hidden screen capture (competitor analysis: RustDesk also shows only last-session thumbnails, our implementation is at parity).

## v5 (written from scratch)

v4's AnyDesk-style "identity + peer id field + settings on the main screen" approach was abandoned. The main screen is now a **device library**: cards with last-session previews, "Nearby devices" (unpaired, on top) and "My devices" (paired). One tap = connect; unpaired devices ask for the 6-digit code, then the session opens immediately. Hex identity is visible only in "Connect by identity" and Settings.

- macOS: sidebar (Devices / This Mac / Settings). "This Mac" is a single flow: remote access toggle → permissions → add new device (QR + code) → devices that can reach this Mac → options. The menu bar agent keeps running when the window is closed.
- Session: video fills the whole area; controls are Liquid Glass. On macOS they appear when approaching the top edge; on iOS they open from a corner handle and close after 5 seconds.
- Color: single accent `Riflo.accent`, status colors only report status. Cards `background.secondary`; glass on controls and cards.
- Motion, glass, hover glow, card shadows and the living background (`AmbientBackground`) are this product's language. They are not removed under the excuse of simplification.
