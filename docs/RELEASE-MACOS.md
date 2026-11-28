# macOS Release & Notarization — Riflo

`scripts/macos-release.sh` is the single entry point for a credentialed macOS
release. It builds the Rust FFI staticlib + Swift executable, assembles
`Riflo.app`, injects version/privacy keys into `Info.plist`, signs with
Developer ID + hardened runtime + secure timestamp, notarizes with Apple,
staples the ticket, and produces a drag-and-drop DMG that is itself signed,
notarized and stapled.

```
scripts/macos-release.sh                  # full release (requires credentials, below)
scripts/macos-release.sh --no-notarize    # local verification: signed app + dmg, no Apple submission
```

Artifacts:

| artifact | state after full run |
|---|---|
| `dist/Riflo.app` | Developer ID signed, notarized, ticket stapled |
| `dist/Riflo-<version>.dmg` | signed, notarized, ticket stapled — this is what you ship |

Versioning: `RIFLO_VERSION` (default `0.1.0`) → `CFBundleShortVersionString`,
`RIFLO_BUILD_NUMBER` (default: timestamp `YYYYMMDDhhmm`) → `CFBundleVersion`.

## One-time credential setup

### 1. Signing certificate (required)

A `Developer ID Application` certificate must sit in the login keychain.
Check:

```
security find-identity -v -p codesigning | grep "Developer ID Application"
```

If missing: Xcode › Settings › Accounts › select team `7YVWLQPCG4` ›
*Manage Certificates…* › **+** › *Developer ID Application*. (Requires the
Apple Developer Program membership; the cert may also be created on
developer.apple.com/account/resources/certificates.)

`CODESIGN_IDENTITY` overrides auto-detection if multiple identities exist.

### 2. Notary credentials — pick ONE of three methods

**Method A — keychain profile (recommended, primary).** One-time interactive
setup, afterwards nothing is needed in the environment:

```
xcrun notarytool store-credentials riflo-notary --team-id 7YVWLQPCG4
# prompts for Apple ID + app-specific password (create one at appleid.apple.com › App-Specific Passwords)
```

The script uses the `riflo-notary` profile automatically
(`RIFLO_NOTARY_PROFILE` overrides the name). Validate any time:
`xcrun notarytool history --keychain-profile riflo-notary` should list past
submissions instead of erroring.

**Method B — App Store Connect API key.** No keychain setup; pass env vars
per run (or from your shell env):

```
export APPLE_API_KEY="$HOME/private_keys/AuthKey_XXXXXXXXXX.p8"
export APPLE_API_KEY_ID="XXXXXXXXXX"
export APPLE_API_ISSUER="xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
```

Create the key at App Store Connect › Users and Access › Integrations ›
Team Keys (role *Developer* suffices for notarization). `APPLE_API_ISSUER` is
required for team keys, omit it for individual keys.

**Method C — Apple ID + app-specific password (bootstrap).** If you only
have these, the script converts them into the keychain profile on first run,
then uses the profile — the password is not exposed in `ps` during the long
notarization wait:

```
export APPLE_ID="you@example.com"
export AC_PASSWORD="xxxx-xxxx-xxxx-xxxx"   # app-specific password
export APPLE_TEAM_ID="7YVWLQPCG4"          # optional, this is the default
```

Precedence when several are set: **B > C > A**.

## Operator runbook

```
git status                       # clean tree recommended; dist/ is gitignored
scripts/macos-release.sh
```

Expected duration: incremental build 1–3 min, clean build 10–20 min,
notarization 1–10 min per submission (two submissions: app zip, then DMG).

If notarization comes back `Invalid`, the script automatically fetches the
Apple notary log and prints the first issues — fix and re-run; re-runs are
incremental.

After success, smoke-test before publishing:

```
open dist/Riflo-<version>.dmg     # window shows Riflo.app + Applications shortcut
# copy to /Applications, launch — no Gatekeeper warning expected
spctl --assess --type execute -vv /Applications/Riflo.app   # accepted, source=Notarized Developer ID
```

## Entitlements audit — what the app needs and why (as of 0.1.0)

The release signature carries **no entitlements file** — deliberately:

| capability | mechanism | entitlement needed? |
|---|---|---|
| Screen recording (ScreenCaptureKit) | TCC user consent + `NSScreenCaptureUsageDescription` in Info.plist | **No** — screen capture is consent-based, not entitlement-based |
| Microphone (AVAudioEngine input) | TCC + `NSMicrophoneUsageDescription` | **No** — `com.apple.security.device.audio-input` is a *sandbox* entitlement; the app is not sandboxed |
| Input injection (CGEvent) | Accessibility TCC consent | **No** |
| Network (iroh/QUIC, mDNS) | no sandbox → no network entitlement; `NSBonjourServices` + `NSLocalNetworkUsageDescription` cover local-network privacy prompts | **No** (`com.apple.security.network.*` only applies to sandboxed apps) |
| Keychain (identity/trust keys) | Security framework, app's own keychain items | **No** — `keychain-access-groups` is only needed for sharing items across apps/team |
| Login item (SMAppService.mainApp) | ServiceManagement | **No** entitlement; requires the app to live in `/Applications` for the service to persist |

Hardened-runtime specific: the Rust core is **statically** linked
(`libriflo_ffi.a`, verified every build — the packaging script aborts if any
`riflo_ffi` dylib reference survives), x264 is static as well, and all dynamic
references are Apple system frameworks signed by Apple. Therefore
`com.apple.security.cs.disable-library-validation` is **not** needed. No JIT,
no unsigned executable memory, no `dlopen` of third-party dylibs anywhere in
the Rust crates — the remaining `com.apple.security.cs.*` exceptions are
equally unnecessary.

Re-audit trigger: if a future feature adds a bundled helper tool, XPC service,
plug-in or third-party dylib, the entitlement set must be revisited and the
helper signed inside-out *before* the bundle (the script currently signs the
single executable, then the bundle — extend there).

## Pipeline internals / troubleshooting

- **Secure timestamp is mandatory.** Notarization rejects signatures made
  with `--timestamp=none`. The release script always uses a secure timestamp
  (requires network access to `timestamp.apple.com` during signing).
- **`codesign --deep` is not used** — it is deprecated; the single-binary
  bundle is signed inside-out instead.
- **Two notarization submissions** are intentional: (1) the zipped app, so
  the stapled ticket travels *inside* `Riflo.app` and Gatekeeper passes even
  offline after the user copies it out of the DMG; (2) the DMG itself, so the
  downloaded image assesses cleanly too.
- **`spctl` before notarization**: a correctly signed but unnotarized app is
  *expected* to print `rejected` / `Unnotarized Developer ID`. That is the
  correct pre-submission state, not a signature problem. After stapling it
  must read `accepted` / `source=Notarized Developer ID`.
- **DMG window cosmetics** (icon positions) are best-effort AppleScript. The
  first run may trigger a Finder automation consent prompt; if it times out
  the pipeline falls back to a plain DMG — cosmetic only, never fatal.
  `Riflo.app` + `Applications` symlink are always present.
- **Architecture**: arm64 only. `LSMinimumSystemVersion` is 26.0; the x264
  dependency is the host's `/opt/homebrew/lib/libx264.a` (static).
- **GPL note**: x264 (GPLv2+) is statically linked into the macOS binary, so
  the distributed app is GPL-covered — see `NOTICE`. Keep the license and
  source-offer obligations in mind when publishing the DMG.
- **Keychain vs ad-hoc builds**: only stable Developer ID signatures keep
  keychain items and TCC grants (screen recording, accessibility) valid
  across rebuilds. Ad-hoc-signed dev builds re-prompt — expected, not a bug.

Environment variable reference:

| variable | default | purpose |
|---|---|---|
| `CODESIGN_IDENTITY` | first `Developer ID Application` in keychain | signing identity |
| `RIFLO_VERSION` | `0.1.0` | marketing version → `CFBundleShortVersionString`, dmg name |
| `RIFLO_BUILD_NUMBER` | timestamp | `CFBundleVersion` |
| `RIFLO_NOTARY_PROFILE` | `riflo-notary` | notarytool keychain profile (method A) |
| `APPLE_API_KEY` / `APPLE_API_KEY_ID` / `APPLE_API_ISSUER` | — | API key auth (method B) |
| `APPLE_ID` / `AC_PASSWORD` / `APPLE_TEAM_ID` | — / — / `7YVWLQPCG4` | bootstrap auth (method C) |
