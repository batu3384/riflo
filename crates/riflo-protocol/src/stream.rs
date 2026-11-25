use bytes::{BufMut, BytesMut};

use crate::{
    MAX_STREAM_FRAME_PAYLOAD, PROTOCOL_VERSION, ProtocolError, STREAM_FRAME_HEADER_LEN,
    STREAM_MAGIC, STREAM_PREAMBLE_LEN, StreamKind,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StreamPreamble {
    pub kind: StreamKind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FrameHeader {
    pub message_type: u8,
    pub flags: u8,
    pub payload_len: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FrameRef<'a> {
    pub header: FrameHeader,
    pub payload: &'a [u8],
}

pub fn encode_preamble(kind: StreamKind, out: &mut [u8; STREAM_PREAMBLE_LEN]) {
    out[..4].copy_from_slice(&STREAM_MAGIC);
    out[4] = PROTOCOL_VERSION;
    out[5] = kind.as_u8();
    out[6] = 0;
    out[7] = 0;
}

pub fn decode_preamble(input: &[u8]) -> Result<StreamPreamble, ProtocolError> {
    if input.len() < STREAM_PREAMBLE_LEN {
        return Err(ProtocolError::BufferTooShort {
            needed: STREAM_PREAMBLE_LEN,
            remaining: input.len(),
        });
    }
    if input[..4] != STREAM_MAGIC {
        return Err(ProtocolError::InvalidStreamMagic);
    }
    if input[4] != PROTOCOL_VERSION {
        return Err(ProtocolError::UnsupportedVersion(input[4]));
    }
    if input[6] != 0 || input[7] != 0 {
        return Err(ProtocolError::NonZeroReserved);
    }
    Ok(StreamPreamble {
        kind: StreamKind::try_from(input[5])?,
    })
}

pub fn encode_frame_header(
    header: FrameHeader,
    out: &mut [u8; STREAM_FRAME_HEADER_LEN],
) -> Result<(), ProtocolError> {
    validate_payload_len(header.payload_len as usize)?;
    out[0] = header.message_type;
    out[1] = header.flags;
    out[2..6].copy_from_slice(&header.payload_len.to_be_bytes());
    Ok(())
}

pub fn decode_frame_header(input: &[u8]) -> Result<FrameHeader, ProtocolError> {
    if input.len() < STREAM_FRAME_HEADER_LEN {
        return Err(ProtocolError::IncompleteFrame {
            needed: STREAM_FRAME_HEADER_LEN,
            available: input.len(),
        });
    }
    let mut len_bytes = [0_u8; 4];
    len_bytes.copy_from_slice(&input[2..6]);
    let payload_len = u32::from_be_bytes(len_bytes);
    validate_payload_len(payload_len as usize)?;
    Ok(FrameHeader {
        message_type: input[0],
        flags: input[1],
        payload_len,
    })
}

pub fn encode_frame(
    message_type: u8,
    flags: u8,
    payload: &[u8],
    out: &mut BytesMut,
) -> Result<(), ProtocolError> {
    validate_payload_len(payload.len())?;
    out.clear();
    out.reserve(STREAM_FRAME_HEADER_LEN + payload.len());
    out.put_u8(message_type);
    out.put_u8(flags);
    out.put_u32(payload.len() as u32);
    out.extend_from_slice(payload);
    Ok(())
}

pub fn parse_frame(input: &[u8]) -> Result<(FrameRef<'_>, usize), ProtocolError> {
    let header = decode_frame_header(input)?;
    let payload_len = header.payload_len as usize;
    let total_len = STREAM_FRAME_HEADER_LEN + payload_len;
    if input.len() < total_len {
        return Err(ProtocolError::IncompleteFrame {
            needed: total_len,
            available: input.len(),
        });
    }
    let payload = &input[STREAM_FRAME_HEADER_LEN..total_len];
    Ok((FrameRef { header, payload }, total_len))
}

fn validate_payload_len(len: usize) -> Result<(), ProtocolError> {
    if len > MAX_STREAM_FRAME_PAYLOAD {
        Err(ProtocolError::PayloadTooLarge {
            len,
            max: MAX_STREAM_FRAME_PAYLOAD,
        })
    } else {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use bytes::BytesMut;

    use super::*;

    #[test]
    fn preamble_roundtrip() {
        let mut encoded = [0_u8; STREAM_PREAMBLE_LEN];
        encode_preamble(StreamKind::Control, &mut encoded);
        assert_eq!(
            decode_preamble(&encoded),
            Ok(StreamPreamble {
                kind: StreamKind::Control
            })
        );
    }

    #[test]
    fn bad_magic_is_rejected() {
        let mut encoded = [0_u8; STREAM_PREAMBLE_LEN];
        encode_preamble(StreamKind::Control, &mut encoded);
        encoded[0] = b'X';
        assert_eq!(
            decode_preamble(&encoded),
            Err(ProtocolError::InvalidStreamMagic)
        );
    }

    #[test]
    fn frame_roundtrip() {
        let payload = b"control";
        let mut out = BytesMut::new();
        encode_frame(0x01, 0, payload, &mut out).expect("encode frame");
        let (frame, consumed) = parse_frame(&out).expect("parse frame");
        assert_eq!(consumed, out.len());
        assert_eq!(frame.header.message_type, 0x01);
        assert_eq!(frame.payload, payload);
    }

    #[test]
    fn incomplete_frame_reports_needed_bytes() {
        let mut out = BytesMut::new();
        encode_frame(0x01, 0, b"abcdef", &mut out).expect("encode frame");
        let truncated = &out[..out.len() - 1];
        assert!(matches!(
            parse_frame(truncated),
            Err(ProtocolError::IncompleteFrame { .. })
        ));
    }
}
