# Self-Host Relay (independence from n0)

By default Riflo uses iroh's n0 public relay network: traffic is end-to-end
encrypted (the relay cannot see content), but connection metadata passes
through n0 servers and availability depends on n0 staying up. Running your
own relay gives you full independence.

## Relay setup

iroh-relay is installed as a binary or from source:

```
cargo install iroh-relay
iroh-relay --config-path relay.toml
```

`relay.toml` requires a certificate for HTTPS (your own domain + Let's Encrypt
recommended). The relay must listen on a publicly reachable port (443);
3478/udp should also be open for UDP hole-punching (STUN).

Details: https://github.com/n0-computer/iroh — the `iroh-relay` crate.

## Configuring Riflo

Set the `RIFLO_RELAY_URL` environment variable to your relay address on all
devices:

```
RIFLO_RELAY_URL=https://relay.example.com
```

- macOS: `launchctl setenv RIFLO_RELAY_URL https://relay.example.com` (not
  persistent across sessions; use a LaunchAgent plist for persistence) or
  launch the app from a terminal with
  `RIFLO_RELAY_URL=... open dist/Riflo.app`.
- Windows: system environment variables → add `RIFLO_RELAY_URL`, or
  `setx RIFLO_RELAY_URL "https://relay.example.com"` (applies to new sessions).
- iOS: no environment variables — the iOS client stays on the n0 network.
  A self-hosted relay provides full isolation only between desktop devices.

## Limits

- **Both sides must use the same relay.** If one is on n0 and the other on a
  private relay they cannot meet through a relay; it still works fine if a
  direct (hole-punched or LAN) connection succeeds.
- Address discovery (pkarr/DNS) still uses n0 infrastructure — it only
  publishes which relay a peer is on; no traffic passes through it. Full
  independence would also require a pkarr server (out of scope).
- LAN-only mode (`RIFLO_LAN_ONLY=1`) disables relays entirely; it is the
  strongest isolation when internet access is not needed.
