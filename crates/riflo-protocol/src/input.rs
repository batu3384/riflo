use bytes::{BufMut, BytesMut};

use crate::ProtocolError;

pub const INPUT_KEY: u8 = 0x01;
pub const INPUT_MOUSE_MOVE: u8 = 0x02;
pub const INPUT_MOUSE_BUTTON: u8 = 0x03;
pub const INPUT_SCROLL: u8 = 0x04;
pub const CURSOR_SHAPE_REF: u8 = 0x41;
pub const CURSOR_BITMAP: u8 = 0x42;
pub const CURSOR_POSITION: u8 = 0x43;

pub const MAX_CURSOR_BITMAP_BYTES: usize = 256 * 256 * 4;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyAction {
    Up,
    Down,
}

impl KeyAction {
    const fn as_u8(self) -> u8 {
        match self {
            Self::Up => 0,
            Self::Down => 1,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MouseButton {
    Left,
    Right,
    Middle,
    X1,
    X2,
}

impl MouseButton {
    const fn as_u8(self) -> u8 {
        match self {
            Self::Left => 0,
            Self::Right => 1,
            Self::Middle => 2,
            Self::X1 => 3,
            Self::X2 => 4,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MouseMoveMode {
    Absolute,
    Relative,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum InputMessage {
    Key {
        usage_id: u32,
        action: KeyAction,
    },
    MouseMove {
        mode: MouseMoveMode,
        x: i32,
        y: i32,
    },
    MouseButton {
        button: MouseButton,
        action: KeyAction,
    },
    /// Birim: satırın 1/10'u (≈1 pt). İstemciler piksel deltasını doğrudan, fare
    /// tekerleğini ×10 gönderir; host'lar piksel hassasiyetinde uygular.
    Scroll {
        dx: i16,
        dy: i16,
    },
    CursorShapeRef {
        hash: u64,
    },
    CursorBitmap {
        hash: u64,
        hotspot_x: i16,
        hotspot_y: i16,
        width: u16,
        height: u16,
        rgba: Vec<u8>,
    },
    CursorPosition {
        x: i32,
        y: i32,
    },
}

impl InputMessage {
    pub const fn message_type(&self) -> u8 {
        match self {
            Self::Key { .. } => INPUT_KEY,
            Self::MouseMove { .. } => INPUT_MOUSE_MOVE,
            Self::MouseButton { .. } => INPUT_MOUSE_BUTTON,
            Self::Scroll { .. } => INPUT_SCROLL,
            Self::CursorShapeRef { .. } => CURSOR_SHAPE_REF,
            Self::CursorBitmap { .. } => CURSOR_BITMAP,
            Self::CursorPosition { .. } => CURSOR_POSITION,
        }
    }
}

/// Unicode metin tuşu: `UNICODE_KEY_FLAG | kod noktası`. HID konumu yerine karakterin
/// kendisi taşınır; host düzenden bağımsız olarak doğrudan karakteri basar (Türkçe
/// ı/ş/ğ, @ { } gibi düzene göre farklı yerdeki semboller).
pub const UNICODE_KEY_FLAG: u32 = 0x8000_0000;

/// Geçerli HID kullanım kimliği ya da geçerli Unicode skaler değer taşıyan metin tuşu.
pub fn is_valid_key_usage(usage_id: u32) -> bool {
    if usage_id & UNICODE_KEY_FLAG != 0 {
        return char::from_u32(usage_id & !UNICODE_KEY_FLAG).is_some_and(|c| !c.is_control());
    }
    usage_id <= 0xff_ff
}

pub fn encode_input_payload(message: &InputMessage) -> Result<Vec<u8>, ProtocolError> {
    let mut out = Vec::new();
    match message {
        InputMessage::Key { usage_id, action } => {
            if !is_valid_key_usage(*usage_id) {
                return Err(ProtocolError::MalformedInputPayload);
            }
            out.put_u32(*usage_id);
            out.put_u8(action.as_u8());
        }
        InputMessage::MouseMove { mode, x, y } => {
            out.put_u8(match mode {
                MouseMoveMode::Absolute => 0,
                MouseMoveMode::Relative => 1,
            });
            out.put_i32(*x);
            out.put_i32(*y);
        }
        InputMessage::MouseButton { button, action } => {
            out.put_u8(button.as_u8());
            out.put_u8(action.as_u8());
        }
        InputMessage::Scroll { dx, dy } => {
            out.put_i16(*dx);
            out.put_i16(*dy);
        }
        InputMessage::CursorShapeRef { hash } => {
            out.put_u64(*hash);
        }
        InputMessage::CursorBitmap {
            hash,
            hotspot_x,
            hotspot_y,
            width,
            height,
            rgba,
        } => {
            let expected = usize::from(*width) * usize::from(*height) * 4;
            if *width == 0
                || *height == 0
                || rgba.len() != expected
                || rgba.len() > MAX_CURSOR_BITMAP_BYTES
            {
                return Err(ProtocolError::MalformedInputPayload);
            }
            out.put_u64(*hash);
            out.put_i16(*hotspot_x);
            out.put_i16(*hotspot_y);
            out.put_u16(*width);
            out.put_u16(*height);
            out.extend_from_slice(rgba);
        }
        InputMessage::CursorPosition { x, y } => {
            out.put_i32(*x);
            out.put_i32(*y);
        }
    }
    Ok(out)
}

pub fn decode_input_message(
    message_type: u8,
    payload: &[u8],
) -> Result<InputMessage, ProtocolError> {
    match message_type {
        INPUT_KEY => {
            if payload.len() != 5 {
                return Err(ProtocolError::MalformedInputPayload);
            }
            let usage_id = u32::from_be_bytes([payload[0], payload[1], payload[2], payload[3]]);
            if !is_valid_key_usage(usage_id) {
                return Err(ProtocolError::MalformedInputPayload);
            }
            let action = match payload[4] {
                0 => KeyAction::Up,
                1 => KeyAction::Down,
                _ => return Err(ProtocolError::MalformedInputPayload),
            };
            Ok(InputMessage::Key { usage_id, action })
        }
        INPUT_MOUSE_MOVE => {
            if payload.len() != 9 {
                return Err(ProtocolError::MalformedInputPayload);
            }
            let mode = match payload[0] {
                0 => MouseMoveMode::Absolute,
                1 => MouseMoveMode::Relative,
                _ => return Err(ProtocolError::MalformedInputPayload),
            };
            Ok(InputMessage::MouseMove {
                mode,
                x: i32::from_be_bytes([payload[1], payload[2], payload[3], payload[4]]),
                y: i32::from_be_bytes([payload[5], payload[6], payload[7], payload[8]]),
            })
        }
        INPUT_MOUSE_BUTTON => {
            if payload.len() != 2 {
                return Err(ProtocolError::MalformedInputPayload);
            }
            let button = match payload[0] {
                0 => MouseButton::Left,
                1 => MouseButton::Right,
                2 => MouseButton::Middle,
                3 => MouseButton::X1,
                4 => MouseButton::X2,
                _ => return Err(ProtocolError::MalformedInputPayload),
            };
            let action = match payload[1] {
                0 => KeyAction::Up,
                1 => KeyAction::Down,
                _ => return Err(ProtocolError::MalformedInputPayload),
            };
            Ok(InputMessage::MouseButton { button, action })
        }
        INPUT_SCROLL => {
            if payload.len() != 4 {
                return Err(ProtocolError::MalformedInputPayload);
            }
            Ok(InputMessage::Scroll {
                dx: i16::from_be_bytes([payload[0], payload[1]]),
                dy: i16::from_be_bytes([payload[2], payload[3]]),
            })
        }
        CURSOR_SHAPE_REF => {
            if payload.len() != 8 {
                return Err(ProtocolError::MalformedInputPayload);
            }
            Ok(InputMessage::CursorShapeRef {
                hash: u64::from_be_bytes(
                    payload
                        .try_into()
                        .map_err(|_| ProtocolError::MalformedInputPayload)?,
                ),
            })
        }
        CURSOR_BITMAP => {
            if payload.len() < 16 {
                return Err(ProtocolError::MalformedInputPayload);
            }
            let hash = u64::from_be_bytes(
                payload[0..8]
                    .try_into()
                    .map_err(|_| ProtocolError::MalformedInputPayload)?,
            );
            let hotspot_x = i16::from_be_bytes([payload[8], payload[9]]);
            let hotspot_y = i16::from_be_bytes([payload[10], payload[11]]);
            let width = u16::from_be_bytes([payload[12], payload[13]]);
            let height = u16::from_be_bytes([payload[14], payload[15]]);
            let rgba = &payload[16..];
            let expected = usize::from(width) * usize::from(height) * 4;
            if width == 0
                || height == 0
                || rgba.len() != expected
                || rgba.len() > MAX_CURSOR_BITMAP_BYTES
            {
                return Err(ProtocolError::MalformedInputPayload);
            }
            Ok(InputMessage::CursorBitmap {
                hash,
                hotspot_x,
                hotspot_y,
                width,
                height,
                rgba: rgba.to_vec(),
            })
        }
        CURSOR_POSITION => {
            if payload.len() != 8 {
                return Err(ProtocolError::MalformedInputPayload);
            }
            Ok(InputMessage::CursorPosition {
                x: i32::from_be_bytes([payload[0], payload[1], payload[2], payload[3]]),
                y: i32::from_be_bytes([payload[4], payload[5], payload[6], payload[7]]),
            })
        }
        other => Err(ProtocolError::InvalidInputMessageType(other)),
    }
}

pub fn encode_input_frame(message: &InputMessage, out: &mut BytesMut) -> Result<(), ProtocolError> {
    let payload = encode_input_payload(message)?;
    crate::encode_frame(message.message_type(), 0, &payload, out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::parse_frame;

    #[test]
    fn key_roundtrip() {
        let message = InputMessage::Key {
            usage_id: 0x28,
            action: KeyAction::Down,
        };
        let payload = encode_input_payload(&message).expect("encode");
        assert_eq!(decode_input_message(INPUT_KEY, &payload), Ok(message));
    }

    #[test]
    fn mouse_roundtrip() {
        for message in [
            InputMessage::MouseMove {
                mode: MouseMoveMode::Absolute,
                x: 1440,
                y: 900,
            },
            InputMessage::MouseMove {
                mode: MouseMoveMode::Relative,
                x: -17,
                y: 42,
            },
            InputMessage::MouseButton {
                button: MouseButton::X2,
                action: KeyAction::Up,
            },
            InputMessage::Scroll { dx: -2, dy: 5 },
        ] {
            let payload = encode_input_payload(&message).expect("encode");
            assert_eq!(
                decode_input_message(message.message_type(), &payload),
                Ok(message)
            );
        }
    }

    #[test]
    fn cursor_bitmap_roundtrip() {
        let rgba = vec![77_u8; 16 * 16 * 4];
        let message = InputMessage::CursorBitmap {
            hash: 0xdead_beef,
            hotspot_x: 2,
            hotspot_y: 3,
            width: 16,
            height: 16,
            rgba,
        };
        let mut frame = BytesMut::new();
        encode_input_frame(&message, &mut frame).expect("encode frame");
        let (parsed_frame, _) = parse_frame(&frame).expect("parse frame");
        let parsed = decode_input_message(parsed_frame.header.message_type, parsed_frame.payload)
            .expect("decode");
        assert_eq!(parsed, message);
    }

    #[test]
    fn cursor_ref_and_position_roundtrip() {
        let reference = InputMessage::CursorShapeRef { hash: 42 };
        let payload = encode_input_payload(&reference).expect("encode");
        assert_eq!(
            decode_input_message(CURSOR_SHAPE_REF, &payload),
            Ok(reference)
        );
        let position = InputMessage::CursorPosition { x: -5, y: 1200 };
        let payload = encode_input_payload(&position).expect("encode");
        assert_eq!(
            decode_input_message(CURSOR_POSITION, &payload),
            Ok(position)
        );
    }

    #[test]
    fn rejects_malformed_payloads() {
        assert!(decode_input_message(INPUT_KEY, &[0, 1]).is_err());
        assert!(decode_input_message(INPUT_MOUSE_BUTTON, &[9, 0]).is_err());
        assert!(decode_input_message(CURSOR_SHAPE_REF, &[0; 4]).is_err());
        assert!(decode_input_message(0x77, &[]).is_err());
    }
}

#[cfg(test)]
mod unicode_key_tests {
    use super::*;

    #[test]
    fn unicode_text_key_roundtrips_and_rejects_garbage() {
        let message = InputMessage::Key { usage_id: UNICODE_KEY_FLAG | 'ş' as u32, action: KeyAction::Down };
        let payload = encode_input_payload(&message).expect("geçerli metin tuşu");
        assert_eq!(decode_input_message(INPUT_KEY, &payload).expect("çözülmeli"), message);
        assert!(!is_valid_key_usage(UNICODE_KEY_FLAG | 0xD800), "eşleniksiz vekil reddedilmeli");
        assert!(!is_valid_key_usage(UNICODE_KEY_FLAG | 0x07), "kontrol karakteri reddedilmeli");
        assert!(!is_valid_key_usage(0x1_0000), "HID aralığı dışı reddedilmeli");
    }
}
