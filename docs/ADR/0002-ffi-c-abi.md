# ADR 0002: FFI bridge as a plain C ABI (instead of UniFFI)

## Decision

The `riflo-ffi` layer exposes only a hand-written, auditable C ABI instead of
UniFFI-generated bindings. Control/state calls travel through opaque handles
and value-type structs; high-frequency media data travels through raw
pointer+length callbacks.

## Rationale

- The original specification proposed a UniFFI + zero-copy C ABI hybrid.
  UniFFI's value is binding-generation ergonomics, but Riflo's FFI surface is
  narrow (session lifecycle, discovery, telemetry, frame/input callbacks) and
  every platform needs thin hand-written wrappers anyway.
- UniFFI async/runtime integration adds complexity and version lock-in with
  tokio; the generated bindings cannot be audited and are hard to debug.
- A hand-written C ABI is fully auditable, presents a minimal attack surface
  and fits the zero-copy requirement naturally (raw pointers are passed to
  callbacks, nothing is copied).
- Zero dependency delta: the uniffi proc-macro chain inflates build time and
  the supply-chain surface.

## Consequences

- Thin wrappers on the Swift/C# side are written by hand (the UI layer is
  native on every platform anyway).
- The ABI contract is kept as the single source of truth in
  `riflo-ffi/include/riflo.h`.
