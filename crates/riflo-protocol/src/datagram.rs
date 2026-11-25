use bytes::{BufMut, BytesMut};

use crate::{
    Codec, DatagramType, MAX_AUDIO_PAYLOAD, MAX_DATAGRAM_LEN, PROTOCOL_VERSION, ProtocolError,
};

pub const DATAGRAM_COMMON_HEADER_LEN: usize = 4;
pub const PING_HEADER_LEN: usize = 28;
pub const VIDEO_FRAGMENT_HEADER_LEN: usize = 24;
pub const AUDIO_HEADER_LEN: usize = 12;

pub const VIDEO_FLAG_KEYFRAME: u8 = 1 << 0;
pub const VIDEO_FLAG_LAST_FRAGMENT: u8 = 1 << 1;
pub const VIDEO_KNOWN_FLAGS: u8 = VIDEO_FLAG_KEYFRAME | VIDEO_FLAG_LAST_FRAGMENT;
pub const AUDIO_FLAG_DTX: u8 = 1;
pub const AUDIO_KNOWN_FLAGS: u8 = AUDIO_FLAG_DTX;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PingPayload {
    pub nonce: u64,
    pub sender_time_ns: u64,
    pub responder_time_ns: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VideoFragmentRef<'a> {
    pub frame_seq: u32,
    pub fragment_index: u16,
    pub fragment_count: u16,
    pub capture_ts_ns: u64,
    pub codec: Codec,
    pub stream_id: u8,
    pub keyframe: bool,
    pub last_fragment: bool,
    pub payload: &'a [u8],
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AudioFrameRef<'a> {
    pub seq: u32,
    pub timestamp48k: u32,
    pub dtx: bool,
    pub payload: &'a [u8],
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct CommonHeader {
    kind: DatagramType,
    flags: u8,
    header_len: u8,
}

pub fn encode_ping(
    kind: DatagramType,
    ping: PingPayload,
    out: &mut BytesMut,
) -> Result<(), ProtocolError> {
    if !matches!(kind, DatagramType::Ping | DatagramType::Pong) {
        return Err(ProtocolError::UnexpectedDatagramType {
            expected: DatagramType::Ping.as_u8(),
            actual: kind.as_u8(),
        });
    }
    out.clear();
    out.reserve(PING_HEADER_LEN);
    write_common(out, kind, 0, PING_HEADER_LEN as u8);
    out.put_u64(ping.nonce);
    out.put_u64(ping.sender_time_ns);
    out.put_u64(ping.responder_time_ns);
    Ok(())
}

pub fn parse_ping(input: &[u8], expected: DatagramType) -> Result<PingPayload, ProtocolError> {
    let header = parse_common(input)?;
    ensure_type(header, expected)?;
    ensure_header_len(header, PING_HEADER_LEN, input.len())?;
    ensure_len(input, PING_HEADER_LEN)?;
    Ok(PingPayload {
        nonce: read_u64(input, 4),
        sender_time_ns: read_u64(input, 12),
        responder_time_ns: read_u64(input, 20),
    })
}

pub fn encode_video_fragment(
    fragment: VideoFragmentRef<'_>,
    out: &mut BytesMut,
) -> Result<(), ProtocolError> {
    validate_fragment(fragment.fragment_index, fragment.fragment_count)?;
    validate_last_fragment_flag(
        fragment.fragment_index,
        fragment.fragment_count,
        fragment.last_fragment,
    )?;
    if fragment.payload.is_empty()
        || fragment.payload.len() + VIDEO_FRAGMENT_HEADER_LEN > MAX_DATAGRAM_LEN
    {
        return Err(ProtocolError::PayloadTooLarge {
            len: fragment.payload.len() + VIDEO_FRAGMENT_HEADER_LEN,
            max: MAX_DATAGRAM_LEN,
        });
    }

    let mut flags = 0;
    if fragment.keyframe {
        flags |= VIDEO_FLAG_KEYFRAME;
    }
    if fragment.last_fragment {
        flags |= VIDEO_FLAG_LAST_FRAGMENT;
    }

    out.clear();
    out.reserve(VIDEO_FRAGMENT_HEADER_LEN + fragment.payload.len());
    write_common(
        out,
        DatagramType::VideoFragment,
        flags,
        VIDEO_FRAGMENT_HEADER_LEN as u8,
    );
    out.put_u32(fragment.frame_seq);
    out.put_u16(fragment.fragment_index);
    out.put_u16(fragment.fragment_count);
    out.put_u64(fragment.capture_ts_ns);
    out.put_u8(fragment.codec.as_u8());
    out.put_u8(fragment.stream_id);
    out.put_u16(0);
    out.extend_from_slice(fragment.payload);
    Ok(())
}

pub fn parse_video_fragment(input: &[u8]) -> Result<VideoFragmentRef<'_>, ProtocolError> {
    let header = parse_common(input)?;
    ensure_type(header, DatagramType::VideoFragment)?;
    ensure_header_len(header, VIDEO_FRAGMENT_HEADER_LEN, input.len())?;
    ensure_len(input, VIDEO_FRAGMENT_HEADER_LEN)?;
    if header.flags & !VIDEO_KNOWN_FLAGS != 0 {
        return Err(ProtocolError::UnknownFlags(header.flags));
    }
    if read_u16(input, 22) != 0 {
        return Err(ProtocolError::NonZeroReserved);
    }

    let fragment_index = read_u16(input, 8);
    let fragment_count = read_u16(input, 10);
    validate_fragment(fragment_index, fragment_count)?;
    validate_last_fragment_flag(
        fragment_index,
        fragment_count,
        header.flags & VIDEO_FLAG_LAST_FRAGMENT != 0,
    )?;
    let payload = &input[VIDEO_FRAGMENT_HEADER_LEN..];
    if payload.is_empty() {
        return Err(ProtocolError::BufferTooShort {
            needed: VIDEO_FRAGMENT_HEADER_LEN + 1,
            remaining: input.len(),
        });
    }

    Ok(VideoFragmentRef {
        frame_seq: read_u32(input, 4),
        fragment_index,
        fragment_count,
        capture_ts_ns: read_u64(input, 12),
        codec: Codec::try_from(input[20])?,
        stream_id: input[21],
        keyframe: header.flags & VIDEO_FLAG_KEYFRAME != 0,
        last_fragment: header.flags & VIDEO_FLAG_LAST_FRAGMENT != 0,
        payload,
    })
}

pub fn encode_audio_frame(
    frame: AudioFrameRef<'_>,
    out: &mut BytesMut,
) -> Result<(), ProtocolError> {
    if frame.payload.is_empty() || frame.payload.len() > MAX_AUDIO_PAYLOAD {
        return Err(ProtocolError::PayloadTooLarge {
            len: frame.payload.len(),
            max: MAX_AUDIO_PAYLOAD,
        });
    }
    let flags = if frame.dtx { AUDIO_FLAG_DTX } else { 0 };
    out.clear();
    out.reserve(AUDIO_HEADER_LEN + frame.payload.len());
    write_common(out, DatagramType::Audio, flags, AUDIO_HEADER_LEN as u8);
    out.put_u32(frame.seq);
    out.put_u32(frame.timestamp48k);
    out.extend_from_slice(frame.payload);
    Ok(())
}

pub fn parse_audio_frame(input: &[u8]) -> Result<AudioFrameRef<'_>, ProtocolError> {
    let header = parse_common(input)?;
    ensure_type(header, DatagramType::Audio)?;
    ensure_header_len(header, AUDIO_HEADER_LEN, input.len())?;
    ensure_len(input, AUDIO_HEADER_LEN)?;
    if header.flags & !AUDIO_KNOWN_FLAGS != 0 {
        return Err(ProtocolError::UnknownFlags(header.flags));
    }
    let payload = &input[AUDIO_HEADER_LEN..];
    if payload.is_empty() || payload.len() > MAX_AUDIO_PAYLOAD {
        return Err(ProtocolError::PayloadTooLarge {
            len: payload.len(),
            max: MAX_AUDIO_PAYLOAD,
        });
    }
    Ok(AudioFrameRef {
        seq: read_u32(input, 4),
        timestamp48k: read_u32(input, 8),
        dtx: header.flags & AUDIO_FLAG_DTX != 0,
        payload,
    })
}

pub fn datagram_type(input: &[u8]) -> Result<DatagramType, ProtocolError> {
    Ok(parse_common(input)?.kind)
}

pub fn fragment_count(payload_len: usize, max_payload: usize) -> Result<u16, ProtocolError> {
    if payload_len == 0 || max_payload == 0 {
        return Err(ProtocolError::InvalidFragmentation {
            payload_len,
            max_payload,
        });
    }
    let count = payload_len.div_ceil(max_payload);
    u16::try_from(count).map_err(|_| ProtocolError::InvalidFragmentation {
        payload_len,
        max_payload,
    })
}

fn write_common(out: &mut BytesMut, kind: DatagramType, flags: u8, header_len: u8) {
    out.put_u8(PROTOCOL_VERSION);
    out.put_u8(kind.as_u8());
    out.put_u8(flags);
    out.put_u8(header_len);
}

fn parse_common(input: &[u8]) -> Result<CommonHeader, ProtocolError> {
    ensure_len(input, DATAGRAM_COMMON_HEADER_LEN)?;
    if input.len() > MAX_DATAGRAM_LEN {
        return Err(ProtocolError::PayloadTooLarge {
            len: input.len(),
            max: MAX_DATAGRAM_LEN,
        });
    }
    if input[0] != PROTOCOL_VERSION {
        return Err(ProtocolError::UnsupportedVersion(input[0]));
    }
    let kind = DatagramType::try_from(input[1])?;
    let header_len = input[3];
    if usize::from(header_len) < DATAGRAM_COMMON_HEADER_LEN || usize::from(header_len) > input.len()
    {
        return Err(ProtocolError::InvalidHeaderLength {
            header_len,
            datagram_len: input.len(),
        });
    }
    Ok(CommonHeader {
        kind,
        flags: input[2],
        header_len,
    })
}

fn ensure_type(header: CommonHeader, expected: DatagramType) -> Result<(), ProtocolError> {
    if header.kind == expected {
        Ok(())
    } else {
        Err(ProtocolError::UnexpectedDatagramType {
            expected: expected.as_u8(),
            actual: header.kind.as_u8(),
        })
    }
}

fn ensure_header_len(
    header: CommonHeader,
    expected: usize,
    datagram_len: usize,
) -> Result<(), ProtocolError> {
    if usize::from(header.header_len) == expected {
        Ok(())
    } else {
        Err(ProtocolError::InvalidHeaderLength {
            header_len: header.header_len,
            datagram_len,
        })
    }
}

fn validate_fragment(index: u16, count: u16) -> Result<(), ProtocolError> {
    if count == 0 || index >= count {
        Err(ProtocolError::InvalidFragment { index, count })
    } else {
        Ok(())
    }
}

fn validate_last_fragment_flag(
    index: u16,
    count: u16,
    last_fragment: bool,
) -> Result<(), ProtocolError> {
    if last_fragment == (index + 1 == count) {
        Ok(())
    } else {
        Err(ProtocolError::InvalidLastFragmentFlag {
            index,
            count,
            last_fragment,
        })
    }
}

fn ensure_len(input: &[u8], needed: usize) -> Result<(), ProtocolError> {
    if input.len() < needed {
        Err(ProtocolError::BufferTooShort {
            needed,
            remaining: input.len(),
        })
    } else {
        Ok(())
    }
}

fn read_u16(input: &[u8], offset: usize) -> u16 {
    let mut bytes = [0_u8; 2];
    bytes.copy_from_slice(&input[offset..offset + 2]);
    u16::from_be_bytes(bytes)
}

fn read_u32(input: &[u8], offset: usize) -> u32 {
    let mut bytes = [0_u8; 4];
    bytes.copy_from_slice(&input[offset..offset + 4]);
    u32::from_be_bytes(bytes)
}

fn read_u64(input: &[u8], offset: usize) -> u64 {
    let mut bytes = [0_u8; 8];
    bytes.copy_from_slice(&input[offset..offset + 8]);
    u64::from_be_bytes(bytes)
}

#[cfg(test)]
mod tests {
    use bytes::BytesMut;

    use super::*;

    #[test]
    fn ping_roundtrip() {
        let ping = PingPayload {
            nonce: 42,
            sender_time_ns: 123_456,
            responder_time_ns: 0,
        };
        let mut out = BytesMut::new();
        encode_ping(DatagramType::Ping, ping, &mut out).expect("encode ping");
        assert_eq!(out.len(), PING_HEADER_LEN);
        assert_eq!(parse_ping(&out, DatagramType::Ping), Ok(ping));
    }

    #[test]
    fn video_fragment_roundtrip_zero_copy() {
        let payload = [7_u8; 111];
        let fragment = VideoFragmentRef {
            frame_seq: 9,
            fragment_index: 0,
            fragment_count: 1,
            capture_ts_ns: 99,
            codec: Codec::Hevc,
            stream_id: 2,
            keyframe: true,
            last_fragment: true,
            payload: &payload,
        };
        let mut out = BytesMut::new();
        encode_video_fragment(fragment, &mut out).expect("encode video fragment");
        let parsed = parse_video_fragment(&out).expect("parse video fragment");
        assert_eq!(parsed, fragment);
    }

    #[test]
    fn invalid_fragment_count_is_rejected() {
        let payload = [1_u8];
        let fragment = VideoFragmentRef {
            frame_seq: 1,
            fragment_index: 1,
            fragment_count: 1,
            capture_ts_ns: 0,
            codec: Codec::H264,
            stream_id: 0,
            keyframe: false,
            last_fragment: true,
            payload: &payload,
        };
        let mut out = BytesMut::new();
        assert!(matches!(
            encode_video_fragment(fragment, &mut out),
            Err(ProtocolError::InvalidFragment { .. })
        ));
    }

    #[test]
    fn inconsistent_last_fragment_flag_is_rejected() {
        let payload = [1_u8];
        let fragment = VideoFragmentRef {
            frame_seq: 1,
            fragment_index: 0,
            fragment_count: 2,
            capture_ts_ns: 0,
            codec: Codec::Hevc,
            stream_id: 0,
            keyframe: false,
            last_fragment: true,
            payload: &payload,
        };
        let mut out = BytesMut::new();
        assert!(matches!(
            encode_video_fragment(fragment, &mut out),
            Err(ProtocolError::InvalidLastFragmentFlag { .. })
        ));
    }

    #[test]
    fn audio_roundtrip() {
        let payload = [3_u8; 20];
        let frame = AudioFrameRef {
            seq: 1,
            timestamp48k: 960,
            dtx: true,
            payload: &payload,
        };
        let mut out = BytesMut::new();
        encode_audio_frame(frame, &mut out).expect("encode audio");
        assert_eq!(parse_audio_frame(&out), Ok(frame));
    }

    #[test]
    fn fragment_count_math() {
        assert_eq!(fragment_count(1, 1100), Ok(1));
        assert_eq!(fragment_count(1100, 1100), Ok(1));
        assert_eq!(fragment_count(1101, 1100), Ok(2));
        assert!(fragment_count(0, 1100).is_err());
    }
}
