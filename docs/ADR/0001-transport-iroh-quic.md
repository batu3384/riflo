# ADR 0001: iroh for the QUIC transport layer

Status: Accepted  
Date: 2026-11-25

## Context

Riflo requires direct LAN connections, NAT traversal, encrypted relays as a
fallback, and multiplexing of QUIC datagrams and reliable streams. `quinn`
provides low-level QUIC, but hole-punching, relay coordination and address
discovery are left to the application. `iroh` ships QUIC, relay and NAT
traversal components ready-made around an Ed25519 endpoint identity.

## Decision

`riflo-net` uses `iroh 1.4.x` as its transport. Riflo advertises its own
`_riflo._udp.local.` mDNS service and builds direct `EndpointAddr` values on
LAN. In WAN scenarios the iroh relay/hole-punching machinery is used.

## Consequences

Positive:

- The Ed25519 identity binds directly into the QUIC/TLS connection.
- QUIC datagram and stream APIs are usable on a single connection.
- NAT traversal and relay behavior do not need to be developed in-house.
- Connection migration is supported by iroh/QUIC.

Risks and limits:

- iroh API changes are isolated inside `riflo-net`; upper layers do not
  depend on iroh types directly.
- Relay metadata privacy is not zero: content stays encrypted, but traffic
  volume and endpoint metadata are visible to the relay.
- The LAN mDNS service name is kept Riflo-specific; there is no dependency
  on the generic iroh discovery format.

## Alternatives

- **quinn:** fewer dependencies and more direct QUIC control, but the cost
  and security risk of implementing NAT traversal/relay in-house is high.
- **TCP/TLS:** reliable streams are simple, but datagram latency, head-of-line
  blocking and NAT traversal goals cannot be met.
- **WebRTC:** strong for media transport, but harder to integrate with native
  UI and zero-copy platform pipelines, and adds protocol overhead for the
  input/clipboard/file channels.
