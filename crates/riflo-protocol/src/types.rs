use crate::ProtocolError;

pub const PROTOCOL_VERSION: u8 = 1;
pub const ALPN: &[u8] = b"riflo/1";
pub const STREAM_MAGIC: [u8; 4] = *b"RFLO";
pub const STREAM_PREAMBLE_LEN: usize = 8;
pub const STREAM_FRAME_HEADER_LEN: usize = 6;
pub const MAX_STREAM_FRAME_PAYLOAD: usize = 1024 * 1024;
pub const MAX_DEVICE_NAME_LEN: usize = 64;
pub const MAX_DATAGRAM_LEN: usize = 64 * 1024;
pub const DEFAULT_VIDEO_FRAGMENT_PAYLOAD: usize = 1100;
pub const MAX_AUDIO_PAYLOAD: usize = 4 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum StreamKind {
    Input = 0x10,
    Control = 0x11,
    Clipboard = 0x12,
    FileTransfer = 0x13,
    Pairing = 0x14,
}

impl StreamKind {
    pub const fn as_u8(self) -> u8 {
        self as u8
    }
}

impl TryFrom<u8> for StreamKind {
    type Error = ProtocolError;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            0x10 => Ok(Self::Input),
            0x11 => Ok(Self::Control),
            0x12 => Ok(Self::Clipboard),
            0x13 => Ok(Self::FileTransfer),
            0x14 => Ok(Self::Pairing),
            other => Err(ProtocolError::InvalidStreamKind(other)),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum DatagramType {
    Audio = 0x01,
    VideoFragment = 0x02,
    Ping = 0x7e,
    Pong = 0x7f,
}

impl DatagramType {
    pub const fn as_u8(self) -> u8 {
        self as u8
    }
}

impl TryFrom<u8> for DatagramType {
    type Error = ProtocolError;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            0x01 => Ok(Self::Audio),
            0x02 => Ok(Self::VideoFragment),
            0x7e => Ok(Self::Ping),
            0x7f => Ok(Self::Pong),
            other => Err(ProtocolError::InvalidDatagramType(other)),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum Codec {
    Hevc = 1,
    Av1 = 2,
    H264 = 3,
}

impl Codec {
    pub const fn as_u8(self) -> u8 {
        self as u8
    }
}

impl TryFrom<u8> for Codec {
    type Error = ProtocolError;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            1 => Ok(Self::Hevc),
            2 => Ok(Self::Av1),
            3 => Ok(Self::H264),
            other => Err(ProtocolError::InvalidCodec(other)),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum ConnectionPath {
    Lan = 1,
    P2p = 2,
    Relay = 3,
}

impl ConnectionPath {
    pub const fn as_u8(self) -> u8 {
        self as u8
    }
}

impl TryFrom<u8> for ConnectionPath {
    type Error = ProtocolError;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            1 => Ok(Self::Lan),
            2 => Ok(Self::P2p),
            3 => Ok(Self::Relay),
            other => Err(ProtocolError::InvalidConnectionPath(other)),
        }
    }
}
