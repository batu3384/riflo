# Riflo Security Specification

Status: target specification. Implementation note 2026-11-26: the pairing transcript, attempt lockout and trust list exist in code. There is no Windows service (`RifloService`); the service items below describe target behavior.

## 1. Security Goals

As a remote desktop system, Riflo has a high-impact attack surface. The design's core goals:

1. Only explicitly paired devices can connect.
2. Neither a relay nor a network observer can read media, input, clipboard or file content.
3. A device identity cannot be impersonated by another device.
4. Input injection and clipboard/file features are never silently enabled without user consent.
5. Identity material is never stored in plaintext files.

## 2. Threat Model

In-scope threats:

- an attacker passively listening or actively performing MITM on the LAN,
- an attacker capturing/modifying packets on the internet,
- a malicious relay operator,
- connection attempts to the host from unknown devices,
- impersonation attempts with a stolen device identity,
- abuse of keyboard/mouse injection by a remote client,
- data leakage through clipboard and file transfer,
- crashes or memory corruption via malformed packets.

Out of scope / bounded assumptions:

- An attacker with root/admin rights on the host OS cannot be fully stopped.
- The OS user account's local password or screen lock is not modified by Riflo.
- WoL Magic Packets carry no authentication; they are therefore only for waking devices and grant no session authority.

## 3. Device Identity

Every device generates an Ed25519 key pair on first launch.

- The canonical representation of the public key is the device's `DeviceId`/`EndpointId`.
- The private key is stored in the macOS/iOS Keychain or Windows Credential Manager/DPAPI.
- The Rust side only reads the 32-byte Ed25519 seed from the OS store; memory is wiped with `zeroize` after use.
- The private key is never written into any log, telemetry or crash report.
- If the key is lost the device gets a new identity; old trusted-peer records are not migrated automatically.

## 4. Connection Authentication

The QUIC/TLS 1.3 connection is established through iroh. The identity used in the TLS handshake is bound to the Ed25519 endpoint key. Therefore the peer's public key is:

1. cryptographically verified during the connection,
2. checked for authorization against the host's `Trusted Peers` list.

Authentication alone is not authorization. For an unknown `EndpointId` the host closes the connection before the protocol session begins.

## 5. Pairing Flow

A cloud account is not required. Initial trust is established with a single-use proof the user sees on the host.

### 5.1 PIN flow

- The host generates a 6-digit, single-use, short-lived PIN.
- The PIN has attempt-count and time limits against brute force. Five failed signature proofs lock the window; no new PIN is generated until it expires.
- The PIN is not the session key itself; it is only part of the pairing transcript that authorizes the mutual registration of device public keys.
- Pairing messages are signed with the Ed25519 identities.
- The PIN becomes invalid after successful use or expiry.

### 5.2 QR flow

The QR payload carries at least:

- the protocol version,
- the host `EndpointId` public key fingerprint,
- a single-use pairing nonce/token,
- the LAN endpoint address when available.

The QR payload contains no private key or persistent session secret.

## 6. Trusted Peers

A trusted peer record contains at least:

- the peer's Ed25519 public key,
- the user-visible device name,
- pairing time,
- last-used time,
- revoked/inactive status,
- the host user's optional permission to connect without per-session approval.

Records are kept in platform-protected storage. A peer whose record integrity is broken cannot connect. The user can delete a peer from the host interface; after deletion any active session is also terminated.

## 7. Authorization and Session Approval

The macOS and Windows apps require host approval on every new connection by
default, including connections from paired devices. Pairing alone does not
authorize screen viewing or control. Only the host user can explicitly enable
unattended access for an individual paired device. Existing records without
that permission require approval. Denial or expiry ends the attempt without
removing the pairing; turning off the exception applies to future attempts.

The host also supports:

- allow connections only from the local network,
- lock the screen when the remote session ends,
- terminate all active sessions with an emergency disconnect shortcut.

While a session is active the host user is given a persistent or easily reachable connection indicator. There is no hidden-session mode.

## 8. Transport and Relay Privacy

- All application data is encrypted inside QUIC/TLS 1.3.
- The relay only carries encrypted UDP/QUIC traffic.
- The relay operator can see metadata such as endpoint identities and traffic volume; it cannot see media/input/clipboard/file content.
- The relay remains only a fallback when a direct path is possible.
- QUIC connection migration preserves the same encrypted session across network changes.

## 9. Input Injection

Input arriving from the remote side is a high-privilege user action for the host.

- The input stream is only accepted in an active, authorized session.
- While a session is open, input to the lock screen goes through the HID layer; the remote user can use the password field and clicking. There is no input before the user has logged in (no logon-window service).
- Secure-desktop actions like `Ctrl+Alt+Del` are only sent through a HUD command explicitly initiated by the user.
- Macro/record-replay on injected input is disabled by default.
- If input injection API permissions are missing the user is shown a clear error; there is no silent fallback.

## 10. Clipboard and File Transfer

- The clipboard carries text and PNG. The single-frame image ceiling is about 1 MiB. Larger PNGs are assembled from `0x03` chunks up to at most 16 MiB.
- Hash-based echo suppression is applied; identical content never loops between the two sides forever.
- File transfer blocks path traversal (`../`) and symlink overwrite attacks.
- File name and size are shown to the user; platform warnings are preserved for executable content.
- Transfer quota and disk-space checks are applied before writing. The receiver does not write chunks that exceed the announced size.

## 11. Protocol Security

- All length fields are bounded before being read.
- The stream frame ceiling is `1 MiB`.
- Even when datagram parsing is zero-copy, lifetimes are explicitly bound to the input buffer; the parser produces no ownership copies.
- Unknown mandatory message types are rejected.
- The parser and network layer do not panic in production code.
- For DoS protection the stream count, frame size, reassembly buffer and datagram queue are all bounded.

## 12. Wake-on-LAN

Magic Packet format: 6 bytes of `0xff` + 16 repetitions of the target MAC address (102 bytes total).

- WoL grants no privilege or session authority.
- Malformed MAC fields are rejected.
- The broadcast address is chosen from the user's own LAN subnet; no general internet broadcast is sent.
- WoL success cannot be measured reliably; the UI can only show "packet sent" state — only a later discovery/connection can confirm the device booted.

## 13. Log and Crash Report Policy

May be written to logs:

- abbreviated endpoint/public key fingerprints,
- connection state, error kinds, measured network statistics.

Must never be written to logs:

- the Ed25519 seed/private key,
- the PIN or pairing transcript secret,
- clipboard content,
- file content,
- text entered via keyboard,
- video frame content.

## 13.1 Session Preview Cache

The last-session previews shown on device cards are stored only on the client device, in the app-private Application Support directory, as small JPEG thumbnails.

- Previews are never sent to the relay, logs, telemetry or any network endpoint.
- When the user disables them in settings, no new previews are written and the existing cache is deleted.
- The preview cache is not a full copy of the session video; it is only low-resolution last-seen frames.
- On iOS preview files are written with complete file protection and excluded from backups.

## 14. Platform Notes

### macOS/iOS

- Keychain item access is restricted to the app group where possible.
- Screen recording and Accessibility permissions are checked separately.
- Without permissions, capture/injection does not start.

### Windows

- Credential Manager/DPAPI is bound to the user context.
- `RifloService` does not exist yet. Lock screen and UAC input therefore do not work. Target: a Session 0 service, an agent in the user session, and a local, authenticated named pipe only. The service never carries the remote peer's raw data directly into a privileged context.

## 15. Implemented security scope

Present in code:

- Ed25519 identity, signatures and equality checks against the QUIC endpoint identity,
- OS keyring plus an in-memory store for tests,
- trust list, revocation and termination of active sessions,
- signed PIN transcript, single-use TTL, lockout after five attempts,
- frame, datagram, chat, clipboard and file size limits,
- sanitizing file names of path components and refusing to write through symlinks,
- WoL MAC format validation.

Not present: Windows service, logon-window service. The sharp profile has a 4:4:4 software encoder; lock screen input exists only within an unlocked user session.
