# Riflo Binary Protocol Specification

Status: v1 draft / phase 1 implementation reference  
Protocol version: `1`  
ALPN: `riflo/1`

## 1. General Rules

- Multi-byte integers are written **big-endian**.
- All fixed headers are read as byte sequences without alignment requirements.
- Length fields only specify the payload byte count.
- Unknown mandatory fields, invalid versions or out-of-bounds lengths are connection/stream errors.
- Datagrams are integrity-protected by QUIC; no additional MAC is carried at the application level.
- QUIC datagrams are unreliable; video/audio recovery logic therefore relies on sequence fields.
- On reliable streams the first 8 bytes are the stream preamble. Messages after the preamble are length-prefixed frames.

## 2. QUIC Channel Map

### 2.1 Datagram types

| Type | Value | Reliability | Purpose |
|---|---:|---|---|
| `Audio` | `0x01` | unreliable | Opus audio frame |
| `VideoFragment` | `0x02` | unreliable | MTU-safe video NAL/access-unit fragment |
| `Ping` | `0x7e` | unreliable | RTT and path liveness measurement |
| `Pong` | `0x7f` | unreliable | Ping reply |

### 2.2 Reliable stream types

| Type | Value | Direction | Priority |
|---|---:|---|---:|
| `Input` | `0x10` | bidirectional | highest |
| `Control` | `0x11` | bidirectional | high |
| `Clipboard` | `0x12` | bidirectional | normal |
| `FileTransfer` | `0x13` | bidirectional | low |

The QUIC stream ID does not carry the application type. The first message of every stream is the preamble below.

### 2.3 mDNS discovery record

LAN discovery uses the `_riflo._udp.local.` service. TXT fields:

| Key | Requirement | Content |
|---|---|---|
| `v` | required | discovery format version; `1` for v1 |
| `id` | required | Ed25519 `EndpointId` text representation |
| `name` | optional | user-visible device name, at most 64 bytes UTF-8 |
| `p4` | conditional | IPv4 QUIC UDP port |
| `p6` | conditional | IPv6 QUIC UDP port |

`p4` and `p6` are separate because dual-stack endpoints may open their IPv4 and IPv6 sockets on different ephemeral ports. If both fields are absent the receiver uses the port in the SRV record for both families. If at least one field is present, only the port for that family is valid; the address family without a known port is not used. The SRV port is written as the primary port, preferring the IPv4 port.

`id` is the authoritative identity source; `name` is display-only and treated as unverified.

## 3. Stream Preamble

Length: 8 bytes

```text
0                   1                   2                   3
0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                         'R' 'F' 'L' 'O'                       |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|    version    |  stream kind  |           reserved            |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```

- `magic`: ASCII `RFLO` (`0x52 0x46 0x4c 0x4f`)
- `version`: `0x01`
- `stream kind`: one of the values in section 2.2
- `reserved`: `0x0000`; the receiver rejects non-zero values

The preamble is written only once, when the stream opens.

## 4. Reliable Stream Frame Envelope

After the preamble every message carries a 6-byte header + payload.

```text
0                   1                   2
0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|  message type |     flags     |          payload length        |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
| payload ...                                                     |
```

- `payload length`: maximum `1 MiB` (`0x0010_0000`)
- `flags`: message-type specific; undefined bits must be zero
- no fragmentation at the stream level; large file data is split into separate chunk messages

## 5. Control Messages

`message type` values for the `Control` stream:

| Message | Value | Payload |
|---|---:|---|
| `Hello` | `0x01` | protocol version, capability bitset, device name |
| `Capabilities` | `0x02` | codec/monitor/input capabilities |
| `MonitorList` | `0x03` | active monitor list |
| `SelectMonitor` | `0x04` | selected monitor id |
| `QualityProfile` | `0x05` | requested quality/FPS/bitrate profile |
| `Telemetry` | `0x06` | real measured telemetry |
| `RequestKeyframe` | `0x07` | decoder recovery request |
| `Disconnect` | `0x08` | normal session shutdown |
| `ProtocolError` | `0x7f` | typed protocol error |

### 5.1 `Hello` payload

```text
+---------------+-------------------------------+-------------------------------+
| version (u8)  | capabilities (u64)            | name_len (u8) | name UTF-8 ... |
+---------------+-------------------------------+-------------------------------+
```

Fixed part is 10 bytes: `version(1) + capabilities(8) + name_len(1)`.

Capability bits:

| Bit | Meaning |
|---:|---|
| 0 | HEVC hardware decode |
| 1 | HEVC hardware encode |
| 2 | AV1 hardware decode |
| 3 | AV1 hardware encode |
| 4 | H.264 hardware decode |
| 5 | H.264 hardware encode |
| 6 | can host the system |
| 7 | can be a client to the system |
| 8 | hardware cursor bitmap cache support |
| 9 | Opus audio |
| 10 | clipboard sync |
| 11 | file transfer |
| 12-63 | reserved, zero |

### 5.2 `Telemetry` payload

Telemetry is sent only with actually measured fields. A field without a `valid_mask` bit is absent from the payload.

```text
+-------------------------------+----------------------------------------------+
| valid_mask (u32)              | consecutive optional fields ...                |
+-------------------------------+----------------------------------------------+
```

| Bit | Field | Type | Unit |
|---:|---|---|---|
| 0 | `rtt` | u32 | microseconds |
| 1 | `jitter` | u32 | microseconds |
| 2 | `loss_permille` | u16 | loss per mille |
| 3 | `fps_x100` | u16 | FPS × 100 |
| 4 | `bitrate` | u32 | bits/second |
| 5 | `path` | u8 | 0=N/A, 1=LAN, 2=P2P, 3=Relay |
| 6 | `codec` | u8 | 0=N/A, 1=HEVC, 2=AV1, 3=H.264 |

The order follows the bit numbers. If the receiver sees an unknown bit it rejects the message; a version upgrade is required.

## 6. Datagram Common Header

All unreliable datagrams start with a 4-byte common header.

```text
0       1       2       3
+-------+-------+-------+-------+
| ver=1 | type  | flags | hdrlen|
+-------+-------+-------+-------+
```

- `hdrlen`: total byte count up to the start of the payload; includes the common header
- the receiver rejects `hdrlen < 4` or `hdrlen > datagram_len`
- if type-specific fields are extended in the future, `hdrlen` is increased accordingly

## 7. `Ping` ve `Pong`

`hdrlen = 20`

```text
+-------+-------+-------+-------+-------------------------------+
| ver=1 | type  | flags | 20    | nonce (u64)                   |
+-------------------------------+-------------------------------+
| sender_time_ns (u64)          |
+-------------------------------+
```

- `nonce`: does not have to be unpredictable; it is only for matching
- `sender_time_ns`: the sender's monotonic/nanosecond timestamp
- `Pong` echoes the `Ping` fields back unchanged
- RTT is measured only on the nonce owner's side, when the pong arrives

## 8. `VideoFragment`

Phase 1 fixed header: `hdrlen = 24`

```text
0       1       2       3
+-------+-------+-------+-------+-------------------------------+
| ver=1 | 0x02  | flags | 24    | frame_seq (u32)               |
+-------------------------------+-------------------------------+
| frag_idx (u16)| frag_cnt(u16) | capture_ts_ns (u64)           |
+-------------------------------+-------------------------------+
| codec (u8)    | stream_id(u8) | reserved (u16)| payload ...   |
+-------------------------------+-------------------------------+
```

Total type-specific fields: 20 bytes; with the common 4 bytes `hdrlen = 24`.

- `frame_seq`: increases monotonically within the sender session
- `frag_idx`: zero-based
- `frag_cnt`: at least 1; `frag_idx < frag_cnt` is mandatory
- `capture_ts_ns`: the real timestamp from the encoder/capture source
- `codec`: `1=HEVC`, `2=AV1`, `3=H264`
- `stream_id`: multi-monitor/video stream separation
- `flags` bit 0: contains keyframe/access-unit start
- `flags` bit 1: last fragment of the frame; however the receiver does not treat this as the sole source of truth — `frag_idx + 1 == frag_cnt` is also verified
- `reserved`: zero

The maximum datagram size is determined by path MTU discovery. When the MTU is unknown the conservative target for video payloads is 1100 bytes; this leaves header and protection margins within a 1200-byte QUIC/UDP budget.

## 9. `Audio`

`hdrlen = 12`

```text
+-------+-------+-------+-------+-------------------------------+
| ver=1 | 0x01  | flags | 12    | seq (u32)                     |
+-------------------------------+-------------------------------+
| timestamp48k (u32)            | Opus payload ...              |
+-------------------------------+-------------------------------+
```

- `seq`: increases monotonically for 20 ms audio frames
- `timestamp48k`: 48 kHz sample time
- `flags` bit 0: DTX/discontinuous transmission mark
- the payload carries exactly one Opus packet

## 10. Input Message Family

Input stream messages are carried as stream frame payloads; all multi-byte fields are big-endian.

| Message | Value | Payload layout |
|---|---:|---|
| `Key` | `0x01` | `usage_id u32` (USB HID usage id, at most `0xffff`) + `action u8` (0=up, 1=down) — 5 bytes |
| `MouseMove` | `0x02` | `mode u8` (0=absolute virtual desktop pixel, 1=relative delta) + `x i32` + `y i32` — 9 bytes |
| `MouseButton` | `0x03` | `button u8` (0=left, 1=right, 2=middle, 3=x1, 4=x2) + `action u8` — 2 bytes |
| `Scroll` | `0x04` | `dx i16` + `dy i16` (1/120 wheel units) — 4 bytes |
| `CursorShapeRef` | `0x41` | `hash u64` — 8 bytes, refers to the cached bitmap |
| `CursorBitmap` | `0x42` | `hash u64` + `hotspot_x i16` + `hotspot_y i16` + `width u16` + `height u16` + `rgba[ width*height*4 ]` |
| `CursorPosition` | `0x43` | `x i32` + `y i32` — 8 bayt |

`CursorBitmap` and `CursorShapeRef` travel host → client, the rest client → host (`CursorPosition` host → client). Modifier keys do not travel as separate messages; Ctrl/Shift/Alt/Cmd are ordinary `Key` events with their own USB HID usage ids. Cursor bitmap size is at most 256×256 RGBA; payloads other than `width*height*4` are rejected.

The input stream is opened bidirectionally by the client. Keyboard/mouse events travel client → host; cursor bitmap/hash and coordinate updates travel host → client. Because the stream is reliable, lost movements are compensated; high-frequency movements may be merged with an 8 ms coalescing window. Key press/release events are never dropped.

## 10.1 Clipboard

Text is `0x01`, single-part PNG is `0x02`. PNGs whose payload exceeds `1 MiB − 8` bytes travel as `0x03` chunks: `index u8`, `count u8`, `total u32`, data. Total image at most 16 MiB. The receiver reassembles the chunks and delivers them as a single PNG. Older endpoints ignore `0x03`; small PNGs stay as `0x02`.

## 11. Security Limits

- Maximum stream frame: `1 MiB`
- Maximum device name: `64 bytes UTF-8`
- Maximum video datagram: path MTU result; never accepted above `64 KiB`
- Maximum audio payload: `4 KiB`
- Every parsed length is bounds-checked first, then read
- Unknown `stream kind`, `datagram type`, mandatory reserved fields or codec values are rejected

## 12. Version Compatibility

- The `version` field is the major protocol version.
- Within the same major version only optional control fields may be added.
- If datagram type-specific fixed fields are extended, `hdrlen` grows; older receivers may skip the extra bytes inside the unknown `hdrlen` but cannot apply mandatory behavior they cannot interpret.
- For incompatible changes the ALPN becomes `riflo/2`.
