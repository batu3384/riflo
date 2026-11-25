use thiserror::Error;

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum ProtocolError {
    #[error("unknown control message type: {0:#x}")]
    UnknownControlType(u8),
    #[error("malformed input payload")]
    MalformedInputPayload,
    #[error("invalid input message type: {0:#x}")]
    InvalidInputMessageType(u8),
    #[error("buffer too short: needed {needed} bytes, remaining {remaining} bytes")]
    BufferTooShort { needed: usize, remaining: usize },
    #[error("incomplete frame: needed {needed} bytes, available {available} bytes")]
    IncompleteFrame { needed: usize, available: usize },
    #[error("invalid stream magic")]
    InvalidStreamMagic,
    #[error("unsupported protocol version {0}")]
    UnsupportedVersion(u8),
    #[error("invalid stream kind 0x{0:02x}")]
    InvalidStreamKind(u8),
    #[error("invalid datagram type 0x{0:02x}")]
    InvalidDatagramType(u8),
    #[error("unexpected datagram type 0x{actual:02x}, expected 0x{expected:02x}")]
    UnexpectedDatagramType { expected: u8, actual: u8 },
    #[error("invalid datagram header length {header_len} for datagram length {datagram_len}")]
    InvalidHeaderLength { header_len: u8, datagram_len: usize },
    #[error("payload length {len} exceeds maximum {max}")]
    PayloadTooLarge { len: usize, max: usize },
    #[error("reserved field must be zero")]
    NonZeroReserved,
    #[error("invalid fragment index/count: index {index}, count {count}")]
    InvalidFragment { index: u16, count: u16 },
    #[error("invalid last-fragment flag: index {index}, count {count}, flag {last_fragment}")]
    InvalidLastFragmentFlag {
        index: u16,
        count: u16,
        last_fragment: bool,
    },
    #[error(
        "invalid fragmentation input: payload length {payload_len}, maximum fragment payload {max_payload}"
    )]
    InvalidFragmentation {
        payload_len: usize,
        max_payload: usize,
    },
    #[error("invalid codec value {0}")]
    InvalidCodec(u8),
    #[error("invalid connection path value {0}")]
    InvalidConnectionPath(u8),
    #[error("invalid control message type 0x{0:02x}")]
    InvalidControlMessageType(u8),
    #[error("invalid telemetry mask 0x{0:08x}")]
    InvalidTelemetryMask(u32),
    #[error("invalid telemetry value")]
    InvalidTelemetryValue,
    #[error("invalid UTF-8 payload")]
    InvalidUtf8,
    #[error("device name length {len} exceeds maximum {max}")]
    DeviceNameTooLong { len: usize, max: usize },
    #[error("malformed control payload")]
    MalformedControlPayload,
    #[error("unknown flags set: 0x{0:02x}")]
    UnknownFlags(u8),
}
