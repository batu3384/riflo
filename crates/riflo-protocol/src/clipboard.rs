use bytes::{BufMut, BytesMut};

use crate::ProtocolError;

pub const CLIPBOARD_TEXT: u8 = 0x01;
pub const CLIPBOARD_IMAGE_PNG: u8 = 0x02;

pub const MAX_CLIPBOARD_TEXT_BYTES: usize = 256 * 1024;
pub const MAX_CLIPBOARD_IMAGE_BYTES: usize = 1024 * 1024 - 8;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ClipboardMessage {
    Text(String),
    ImagePng(Vec<u8>),
}

impl ClipboardMessage {
    pub const fn message_type(&self) -> u8 {
        match self {
            Self::Text(_) => CLIPBOARD_TEXT,
            Self::ImagePng(_) => CLIPBOARD_IMAGE_PNG,
        }
    }

    pub fn content_hash(&self) -> u64 {
        let bytes = match self {
            Self::Text(text) => text.as_bytes(),
            Self::ImagePng(data) => data,
        };
        let mut hash = 0xcbf2_9ce4_8422_2325_u64;
        for &byte in bytes {
            hash ^= u64::from(byte);
            hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
        }
        hash
    }
}

pub fn encode_clipboard_payload(message: &ClipboardMessage) -> Result<Vec<u8>, ProtocolError> {
    let mut out = Vec::new();
    match message {
        ClipboardMessage::Text(text) => {
            let bytes = text.as_bytes();
            if bytes.len() > MAX_CLIPBOARD_TEXT_BYTES {
                return Err(ProtocolError::PayloadTooLarge {
                    len: bytes.len(),
                    max: MAX_CLIPBOARD_TEXT_BYTES,
                });
            }
            out.put_u32(bytes.len() as u32);
            out.extend_from_slice(bytes);
        }
        ClipboardMessage::ImagePng(data) => {
            if data.len() > MAX_CLIPBOARD_IMAGE_BYTES {
                return Err(ProtocolError::PayloadTooLarge {
                    len: data.len(),
                    max: MAX_CLIPBOARD_IMAGE_BYTES,
                });
            }
            out.extend_from_slice(data);
        }
    }
    Ok(out)
}

pub fn decode_clipboard_message(
    message_type: u8,
    payload: &[u8],
) -> Result<ClipboardMessage, ProtocolError> {
    match message_type {
        CLIPBOARD_TEXT => {
            if payload.len() < 4 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let len = u32::from_be_bytes([payload[0], payload[1], payload[2], payload[3]]) as usize;
            if len > MAX_CLIPBOARD_TEXT_BYTES || payload.len() != 4 + len {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let text = std::str::from_utf8(&payload[4..])
                .map_err(|_| ProtocolError::InvalidUtf8)?
                .to_owned();
            Ok(ClipboardMessage::Text(text))
        }
        CLIPBOARD_IMAGE_PNG => {
            if payload.len() > MAX_CLIPBOARD_IMAGE_BYTES {
                return Err(ProtocolError::MalformedControlPayload);
            }
            Ok(ClipboardMessage::ImagePng(payload.to_vec()))
        }
        other => Err(ProtocolError::InvalidInputMessageType(other)),
    }
}

pub fn encode_clipboard_frame(
    message: &ClipboardMessage,
    out: &mut BytesMut,
) -> Result<(), ProtocolError> {
    let payload = encode_clipboard_payload(message)?;
    crate::encode_frame(message.message_type(), 0, &payload, out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::parse_frame;

    #[test]
    fn text_roundtrip() {
        let message = ClipboardMessage::Text("merhaba dünya".to_owned());
        let payload = encode_clipboard_payload(&message).expect("encode");
        assert_eq!(
            decode_clipboard_message(CLIPBOARD_TEXT, &payload),
            Ok(message)
        );
    }

    #[test]
    fn image_roundtrip_and_hash_stable() {
        let data = vec![0x89, 0x50, 0x4e, 0x47, 1, 2, 3];
        let message = ClipboardMessage::ImagePng(data);
        let mut frame = BytesMut::new();
        encode_clipboard_frame(&message, &mut frame).expect("frame");
        let (parsed, _) = parse_frame(&frame).expect("parse");
        let decoded =
            decode_clipboard_message(parsed.header.message_type, parsed.payload).expect("decode");
        assert_eq!(decoded, message);
        assert_eq!(decoded.content_hash(), message.content_hash());
    }

    #[test]
    fn different_content_different_hash() {
        let a = ClipboardMessage::Text("a".to_owned());
        let b = ClipboardMessage::Text("b".to_owned());
        assert_ne!(a.content_hash(), b.content_hash());
    }
}
