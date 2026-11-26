use bytes::{BufMut, BytesMut};

use crate::{MAX_STREAM_FRAME_PAYLOAD, ProtocolError};

pub const CLIPBOARD_TEXT: u8 = 0x01;
pub const CLIPBOARD_IMAGE_PNG: u8 = 0x02;
/// Büyük PNG, tek stream çerçevesine sığmayan parçalar halinde gider.
pub const CLIPBOARD_IMAGE_PART: u8 = 0x03;

pub const MAX_CLIPBOARD_TEXT_BYTES: usize = 256 * 1024;
/// Tek `0x02` çerçevesinin yük tavanı. Daha büyük görseller `0x03` parça olur.
pub const MAX_CLIPBOARD_IMAGE_BYTES: usize = 1024 * 1024 - 8;
pub const MAX_CLIPBOARD_IMAGE_TOTAL: usize = 16 * 1024 * 1024;
const IMAGE_PART_HEADER: usize = 6;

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

/// Metin ve küçük PNG tek çerçeve kalır. Büyük PNG `0x03` parçalarına bölünür.
pub fn encode_clipboard_frames(message: &ClipboardMessage) -> Result<Vec<BytesMut>, ProtocolError> {
    match message {
        ClipboardMessage::ImagePng(data) if data.len() > MAX_CLIPBOARD_IMAGE_BYTES => {
            encode_image_parts(data)
        }
        _ => {
            let mut frame = BytesMut::new();
            encode_clipboard_frame(message, &mut frame)?;
            Ok(vec![frame])
        }
    }
}

fn encode_image_parts(data: &[u8]) -> Result<Vec<BytesMut>, ProtocolError> {
    if data.len() > MAX_CLIPBOARD_IMAGE_TOTAL {
        return Err(ProtocolError::PayloadTooLarge {
            len: data.len(),
            max: MAX_CLIPBOARD_IMAGE_TOTAL,
        });
    }
    let chunk = MAX_STREAM_FRAME_PAYLOAD - IMAGE_PART_HEADER;
    let count = data.len().div_ceil(chunk);
    if count == 0 || count > u8::MAX as usize {
        return Err(ProtocolError::MalformedControlPayload);
    }
    let mut frames = Vec::with_capacity(count);
    for (index, piece) in data.chunks(chunk).enumerate() {
        let mut payload = Vec::with_capacity(IMAGE_PART_HEADER + piece.len());
        payload.push(index as u8);
        payload.push(count as u8);
        payload.extend_from_slice(&(data.len() as u32).to_be_bytes());
        payload.extend_from_slice(piece);
        let mut frame = BytesMut::new();
        crate::encode_frame(CLIPBOARD_IMAGE_PART, 0, &payload, &mut frame)?;
        frames.push(frame);
    }
    Ok(frames)
}

/// Clipboard stream'inde tek mesajları geçirir, `0x03` parçalarını bir PNG'de toplar.
#[derive(Debug, Default)]
pub struct ClipboardAssembler {
    count: u8,
    total: usize,
    parts: Vec<Option<Vec<u8>>>,
    filled: usize,
}

impl ClipboardAssembler {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn push(
        &mut self,
        message_type: u8,
        payload: &[u8],
    ) -> Result<Option<ClipboardMessage>, ProtocolError> {
        if message_type != CLIPBOARD_IMAGE_PART {
            self.reset();
            return decode_clipboard_message(message_type, payload).map(Some);
        }
        if payload.len() < IMAGE_PART_HEADER {
            self.reset();
            return Err(ProtocolError::MalformedControlPayload);
        }
        let index = payload[0];
        let count = payload[1];
        let total = u32::from_be_bytes([payload[2], payload[3], payload[4], payload[5]]) as usize;
        let data = &payload[IMAGE_PART_HEADER..];
        if count == 0
            || index >= count
            || total == 0
            || total > MAX_CLIPBOARD_IMAGE_TOTAL
            || data.is_empty()
        {
            self.reset();
            return Err(ProtocolError::MalformedControlPayload);
        }
        if self.filled == 0 {
            self.count = count;
            self.total = total;
            self.parts = vec![None; count as usize];
        } else if self.count != count || self.total != total {
            self.reset();
            return Err(ProtocolError::MalformedControlPayload);
        }
        if self.parts[index as usize].is_some() {
            self.reset();
            return Err(ProtocolError::MalformedControlPayload);
        }
        self.parts[index as usize] = Some(data.to_vec());
        self.filled += 1;
        if self.filled < usize::from(self.count) {
            return Ok(None);
        }
        let mut image = Vec::with_capacity(self.total);
        for part in &self.parts {
            let Some(part) = part else {
                self.reset();
                return Err(ProtocolError::MalformedControlPayload);
            };
            image.extend_from_slice(part);
        }
        self.reset();
        if image.len() != total {
            return Err(ProtocolError::MalformedControlPayload);
        }
        Ok(Some(ClipboardMessage::ImagePng(image)))
    }

    fn reset(&mut self) {
        *self = Self::default();
    }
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
    fn image_larger_than_one_frame_reassembles() {
        let data = vec![9_u8; MAX_CLIPBOARD_IMAGE_BYTES + 64];
        let message = ClipboardMessage::ImagePng(data.clone());
        let frames = encode_clipboard_frames(&message).expect("large png frames");
        assert!(
            frames.len() > 1,
            "image must span more than one stream frame"
        );
        let mut assembler = ClipboardAssembler::new();
        let mut done = None;
        for frame in &frames {
            let (parsed, _) = parse_frame(frame).expect("parse part");
            assert!(parsed.payload.len() <= crate::MAX_STREAM_FRAME_PAYLOAD);
            if let Some(message) = assembler
                .push(parsed.header.message_type, parsed.payload)
                .expect("push part")
            {
                done = Some(message);
            }
        }
        assert_eq!(done, Some(ClipboardMessage::ImagePng(data)));
    }

    #[test]
    fn image_above_sixteen_mebibytes_is_rejected() {
        let data = vec![1_u8; MAX_CLIPBOARD_IMAGE_TOTAL + 1];
        let message = ClipboardMessage::ImagePng(data);
        assert!(encode_clipboard_frames(&message).is_err());
    }

    #[test]
    fn different_content_different_hash() {
        let a = ClipboardMessage::Text("a".to_owned());
        let b = ClipboardMessage::Text("b".to_owned());
        assert_ne!(a.content_hash(), b.content_hash());
    }
}
