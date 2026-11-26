use bytes::{BufMut, BytesMut};

use crate::{
    Codec, ConnectionPath, MAX_DEVICE_NAME_LEN, PROTOCOL_VERSION, ProtocolError, encode_frame,
};

pub const CONTROL_HELLO: u8 = 0x01;
pub const CONTROL_CAPABILITIES: u8 = 0x02;
pub const CONTROL_MONITOR_LIST: u8 = 0x03;
pub const CONTROL_SELECT_MONITOR: u8 = 0x04;
pub const CONTROL_QUALITY_PROFILE: u8 = 0x05;
pub const CONTROL_TELEMETRY: u8 = 0x06;
pub const CONTROL_REQUEST_KEYFRAME: u8 = 0x07;
pub const CONTROL_DISCONNECT: u8 = 0x08;
pub const CONTROL_CHAT: u8 = 0x09;
pub const CONTROL_PROTOCOL_ERROR: u8 = 0x7f;

pub const CAP_HEVC_DECODE: u64 = 1 << 0;
pub const CAP_HEVC_ENCODE: u64 = 1 << 1;
pub const CAP_AV1_DECODE: u64 = 1 << 2;
pub const CAP_AV1_ENCODE: u64 = 1 << 3;
pub const CAP_H264_DECODE: u64 = 1 << 4;
pub const CAP_H264_ENCODE: u64 = 1 << 5;
pub const CAP_HOST: u64 = 1 << 6;
pub const CAP_CLIENT: u64 = 1 << 7;
pub const CAP_CURSOR_CACHE: u64 = 1 << 8;
pub const CAP_OPUS_AUDIO: u64 = 1 << 9;
pub const CAP_CLIPBOARD: u64 = 1 << 10;
pub const CAP_FILE_TRANSFER: u64 = 1 << 11;
pub const CAP_KNOWN_MASK: u64 = (1 << 12) - 1;

const TELEMETRY_KNOWN_MASK: u32 = 0x7f;
const MAX_ERROR_MESSAGE_LEN: usize = 512;
/// Sohbet mesajı üst sınırı — control stream paylaşımlı, dev mesajlar telemetriyi tıkamasın.
pub const MAX_CHAT_MESSAGE_LEN: usize = 2048;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ControlMessage {
    Hello {
        capabilities: u64,
        device_name: String,
    },
    Capabilities {
        capabilities: u64,
        max_fps: u16,
        max_width: u32,
        max_height: u32,
    },
    MonitorList {
        monitors: Vec<MonitorInfo>,
    },
    SelectMonitor {
        monitor_id: u8,
    },
    QualityProfile {
        profile: Quality,
    },
    Telemetry(TelemetrySnapshot),
    RequestKeyframe {
        stream_id: u8,
    },
    Chat {
        text: String,
    },
    Disconnect {
        reason_code: u16,
    },
    ProtocolError {
        error_code: u16,
        message: String,
    },
}

impl ControlMessage {
    pub const fn message_type(&self) -> u8 {
        match self {
            Self::Hello { .. } => CONTROL_HELLO,
            Self::Capabilities { .. } => CONTROL_CAPABILITIES,
            Self::MonitorList { .. } => CONTROL_MONITOR_LIST,
            Self::SelectMonitor { .. } => CONTROL_SELECT_MONITOR,
            Self::QualityProfile { .. } => CONTROL_QUALITY_PROFILE,
            Self::Telemetry(_) => CONTROL_TELEMETRY,
            Self::RequestKeyframe { .. } => CONTROL_REQUEST_KEYFRAME,
            Self::Chat { .. } => CONTROL_CHAT,
            Self::Disconnect { .. } => CONTROL_DISCONNECT,
            Self::ProtocolError { .. } => CONTROL_PROTOCOL_ERROR,
        }
    }
}

pub const MAX_MONITORS: usize = 8;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MonitorInfo {
    pub monitor_id: u8,
    pub width: u32,
    pub height: u32,
    pub refresh_mhz: u32,
    pub scale_x100: u16,
    pub position_x: i32,
    pub position_y: i32,
    pub primary: bool,
}

impl MonitorInfo {
    pub const WIRE_LEN: usize = 24;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Quality {
    Fluent,
    Balanced,
    Sharp,
}

impl Quality {
    pub const fn as_u8(self) -> u8 {
        match self {
            Self::Fluent => 0,
            Self::Balanced => 1,
            Self::Sharp => 2,
        }
    }
}

impl TryFrom<u8> for Quality {
    type Error = ProtocolError;

    fn try_from(value: u8) -> Result<Self, ProtocolError> {
        match value {
            0 => Ok(Self::Fluent),
            1 => Ok(Self::Balanced),
            2 => Ok(Self::Sharp),
            _ => Err(ProtocolError::MalformedControlPayload),
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct TelemetrySnapshot {
    pub rtt_us: Option<u32>,
    pub jitter_us: Option<u32>,
    pub loss_permille: Option<u16>,
    pub fps_x100: Option<u16>,
    pub bitrate_bps: Option<u32>,
    pub path: Option<ConnectionPath>,
    pub codec: Option<Codec>,
}

pub fn encode_control_frame(
    message: &ControlMessage,
    out: &mut BytesMut,
) -> Result<(), ProtocolError> {
    let payload = encode_control_payload(message)?;
    encode_frame(message.message_type(), 0, &payload, out)
}

pub fn encode_control_payload(message: &ControlMessage) -> Result<Vec<u8>, ProtocolError> {
    let mut out = Vec::new();
    match message {
        ControlMessage::Hello {
            capabilities,
            device_name,
        } => {
            if capabilities & !CAP_KNOWN_MASK != 0 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let name = device_name.as_bytes();
            if name.len() > MAX_DEVICE_NAME_LEN {
                return Err(ProtocolError::DeviceNameTooLong {
                    len: name.len(),
                    max: MAX_DEVICE_NAME_LEN,
                });
            }
            out.put_u8(PROTOCOL_VERSION);
            out.put_u64(*capabilities);
            out.put_u8(name.len() as u8);
            out.extend_from_slice(name);
        }
        ControlMessage::Capabilities {
            capabilities,
            max_fps,
            max_width,
            max_height,
        } => {
            if capabilities & !CAP_KNOWN_MASK != 0 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            out.put_u64(*capabilities);
            out.put_u16(*max_fps);
            out.put_u32(*max_width);
            out.put_u32(*max_height);
        }
        ControlMessage::MonitorList { monitors } => {
            if monitors.is_empty() || monitors.len() > MAX_MONITORS {
                return Err(ProtocolError::MalformedControlPayload);
            }
            out.put_u8(monitors.len() as u8);
            for monitor in monitors {
                out.put_u8(monitor.monitor_id);
                out.put_u32(monitor.width);
                out.put_u32(monitor.height);
                out.put_u32(monitor.refresh_mhz);
                out.put_u16(monitor.scale_x100);
                out.put_i32(monitor.position_x);
                out.put_i32(monitor.position_y);
                out.put_u8(u8::from(monitor.primary));
            }
        }
        ControlMessage::SelectMonitor { monitor_id } => out.put_u8(*monitor_id),
        ControlMessage::QualityProfile { profile } => out.put_u8(profile.as_u8()),
        ControlMessage::Telemetry(snapshot) => encode_telemetry(snapshot, &mut out)?,
        ControlMessage::RequestKeyframe { stream_id } => out.put_u8(*stream_id),
        ControlMessage::Chat { text } => {
            let bytes = text.as_bytes();
            if bytes.len() > MAX_CHAT_MESSAGE_LEN {
                return Err(ProtocolError::MalformedControlPayload);
            }
            out.put_u16(bytes.len() as u16);
            out.extend_from_slice(bytes);
        }
        ControlMessage::Disconnect { reason_code } => out.put_u16(*reason_code),
        ControlMessage::ProtocolError {
            error_code,
            message,
        } => {
            let message = message.as_bytes();
            if message.len() > MAX_ERROR_MESSAGE_LEN {
                return Err(ProtocolError::PayloadTooLarge {
                    len: message.len(),
                    max: MAX_ERROR_MESSAGE_LEN,
                });
            }
            out.put_u16(*error_code);
            out.put_u16(message.len() as u16);
            out.extend_from_slice(message);
        }
    }
    Ok(out)
}

pub fn decode_control_message(
    message_type: u8,
    payload: &[u8],
) -> Result<ControlMessage, ProtocolError> {
    match message_type {
        CONTROL_HELLO => decode_hello(payload),
        CONTROL_CAPABILITIES => {
            if payload.len() != 18 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let mut cursor = Cursor::new(payload);
            let mut capability_bytes = [0_u8; 8];
            capability_bytes.copy_from_slice(cursor.take(8)?);
            let capabilities = u64::from_be_bytes(capability_bytes);
            if capabilities & !CAP_KNOWN_MASK != 0 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            Ok(ControlMessage::Capabilities {
                capabilities,
                max_fps: cursor.u16()?,
                max_width: cursor.u32()?,
                max_height: cursor.u32()?,
            })
        }
        CONTROL_MONITOR_LIST => decode_monitor_list(payload),
        CONTROL_SELECT_MONITOR => {
            if payload.len() != 1 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            Ok(ControlMessage::SelectMonitor {
                monitor_id: payload[0],
            })
        }
        CONTROL_QUALITY_PROFILE => {
            if payload.len() != 1 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            Ok(ControlMessage::QualityProfile {
                profile: Quality::try_from(payload[0])?,
            })
        }
        CONTROL_TELEMETRY => Ok(ControlMessage::Telemetry(decode_telemetry(payload)?)),
        CONTROL_REQUEST_KEYFRAME => {
            if payload.len() != 1 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            Ok(ControlMessage::RequestKeyframe {
                stream_id: payload[0],
            })
        }
        CONTROL_DISCONNECT => {
            if payload.len() != 2 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let mut bytes = [0_u8; 2];
            bytes.copy_from_slice(payload);
            Ok(ControlMessage::Disconnect {
                reason_code: u16::from_be_bytes(bytes),
            })
        }
        CONTROL_CHAT => {
            let mut cursor = Cursor::new(payload);
            let len = usize::from(cursor.u16()?);
            if len > MAX_CHAT_MESSAGE_LEN {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let bytes = cursor.take(len)?;
            let text = std::str::from_utf8(bytes)
                .map_err(|_| ProtocolError::MalformedControlPayload)?
                .to_string();
            Ok(ControlMessage::Chat { text })
        }
        CONTROL_PROTOCOL_ERROR => decode_protocol_error(payload),
        other => Err(ProtocolError::InvalidControlMessageType(other)),
    }
}

fn decode_monitor_list(payload: &[u8]) -> Result<ControlMessage, ProtocolError> {
    if payload.is_empty() {
        return Err(ProtocolError::MalformedControlPayload);
    }
    let count = usize::from(payload[0]);
    if count == 0 || count > MAX_MONITORS || payload.len() != 1 + count * MonitorInfo::WIRE_LEN {
        return Err(ProtocolError::MalformedControlPayload);
    }
    let mut monitors = Vec::with_capacity(count);
    for index in 0..count {
        let base = 1 + index * MonitorInfo::WIRE_LEN;
        let chunk = &payload[base..base + MonitorInfo::WIRE_LEN];
        let primary = chunk[23];
        if primary > 1 {
            return Err(ProtocolError::MalformedControlPayload);
        }
        monitors.push(MonitorInfo {
            monitor_id: chunk[0],
            width: u32::from_be_bytes([chunk[1], chunk[2], chunk[3], chunk[4]]),
            height: u32::from_be_bytes([chunk[5], chunk[6], chunk[7], chunk[8]]),
            refresh_mhz: u32::from_be_bytes([chunk[9], chunk[10], chunk[11], chunk[12]]),
            scale_x100: u16::from_be_bytes([chunk[13], chunk[14]]),
            position_x: i32::from_be_bytes([chunk[15], chunk[16], chunk[17], chunk[18]]),
            position_y: i32::from_be_bytes([chunk[19], chunk[20], chunk[21], chunk[22]]),
            primary: primary == 1,
        });
    }
    Ok(ControlMessage::MonitorList { monitors })
}

fn decode_hello(payload: &[u8]) -> Result<ControlMessage, ProtocolError> {
    if payload.len() < 10 {
        return Err(ProtocolError::MalformedControlPayload);
    }
    if payload[0] != PROTOCOL_VERSION {
        return Err(ProtocolError::UnsupportedVersion(payload[0]));
    }
    let mut capability_bytes = [0_u8; 8];
    capability_bytes.copy_from_slice(&payload[1..9]);
    let capabilities = u64::from_be_bytes(capability_bytes);
    if capabilities & !CAP_KNOWN_MASK != 0 {
        return Err(ProtocolError::MalformedControlPayload);
    }
    let name_len = usize::from(payload[9]);
    if name_len > MAX_DEVICE_NAME_LEN || payload.len() != 10 + name_len {
        return Err(ProtocolError::MalformedControlPayload);
    }
    let device_name = std::str::from_utf8(&payload[10..])
        .map_err(|_| ProtocolError::InvalidUtf8)?
        .to_owned();
    Ok(ControlMessage::Hello {
        capabilities,
        device_name,
    })
}

fn encode_telemetry(snapshot: &TelemetrySnapshot, out: &mut Vec<u8>) -> Result<(), ProtocolError> {
    if snapshot.loss_permille.is_some_and(|loss| loss > 1000) {
        return Err(ProtocolError::InvalidTelemetryValue);
    }
    let mut mask = 0_u32;
    if snapshot.rtt_us.is_some() {
        mask |= 1;
    }
    if snapshot.jitter_us.is_some() {
        mask |= 1 << 1;
    }
    if snapshot.loss_permille.is_some() {
        mask |= 1 << 2;
    }
    if snapshot.fps_x100.is_some() {
        mask |= 1 << 3;
    }
    if snapshot.bitrate_bps.is_some() {
        mask |= 1 << 4;
    }
    if snapshot.path.is_some() {
        mask |= 1 << 5;
    }
    if snapshot.codec.is_some() {
        mask |= 1 << 6;
    }

    out.put_u32(mask);
    if let Some(value) = snapshot.rtt_us {
        out.put_u32(value);
    }
    if let Some(value) = snapshot.jitter_us {
        out.put_u32(value);
    }
    if let Some(value) = snapshot.loss_permille {
        out.put_u16(value);
    }
    if let Some(value) = snapshot.fps_x100 {
        out.put_u16(value);
    }
    if let Some(value) = snapshot.bitrate_bps {
        out.put_u32(value);
    }
    if let Some(value) = snapshot.path {
        out.put_u8(value.as_u8());
    }
    if let Some(value) = snapshot.codec {
        out.put_u8(value.as_u8());
    }
    Ok(())
}

fn decode_telemetry(payload: &[u8]) -> Result<TelemetrySnapshot, ProtocolError> {
    let mut cursor = Cursor::new(payload);
    let mask = cursor.u32()?;
    if mask & !TELEMETRY_KNOWN_MASK != 0 {
        return Err(ProtocolError::InvalidTelemetryMask(mask));
    }
    let snapshot = TelemetrySnapshot {
        rtt_us: if mask & 1 != 0 {
            Some(cursor.u32()?)
        } else {
            None
        },
        jitter_us: if mask & (1 << 1) != 0 {
            Some(cursor.u32()?)
        } else {
            None
        },
        loss_permille: if mask & (1 << 2) != 0 {
            Some(cursor.u16()?)
        } else {
            None
        },
        fps_x100: if mask & (1 << 3) != 0 {
            Some(cursor.u16()?)
        } else {
            None
        },
        bitrate_bps: if mask & (1 << 4) != 0 {
            Some(cursor.u32()?)
        } else {
            None
        },
        path: if mask & (1 << 5) != 0 {
            Some(ConnectionPath::try_from(cursor.u8()?)?)
        } else {
            None
        },
        codec: if mask & (1 << 6) != 0 {
            Some(Codec::try_from(cursor.u8()?)?)
        } else {
            None
        },
    };
    if cursor.remaining() != 0 {
        return Err(ProtocolError::MalformedControlPayload);
    }
    if snapshot.loss_permille.is_some_and(|loss| loss > 1000) {
        return Err(ProtocolError::InvalidTelemetryValue);
    }
    Ok(snapshot)
}

fn decode_protocol_error(payload: &[u8]) -> Result<ControlMessage, ProtocolError> {
    if payload.len() < 4 {
        return Err(ProtocolError::MalformedControlPayload);
    }
    let mut cursor = Cursor::new(payload);
    let error_code = cursor.u16()?;
    let message_len = usize::from(cursor.u16()?);
    if message_len > MAX_ERROR_MESSAGE_LEN || cursor.remaining() != message_len {
        return Err(ProtocolError::MalformedControlPayload);
    }
    let message = std::str::from_utf8(cursor.take(message_len)?)
        .map_err(|_| ProtocolError::InvalidUtf8)?
        .to_owned();
    Ok(ControlMessage::ProtocolError {
        error_code,
        message,
    })
}

struct Cursor<'a> {
    input: &'a [u8],
    position: usize,
}

impl<'a> Cursor<'a> {
    const fn new(input: &'a [u8]) -> Self {
        Self { input, position: 0 }
    }

    fn remaining(&self) -> usize {
        self.input.len().saturating_sub(self.position)
    }

    fn take(&mut self, len: usize) -> Result<&'a [u8], ProtocolError> {
        if self.remaining() < len {
            return Err(ProtocolError::MalformedControlPayload);
        }
        let start = self.position;
        self.position += len;
        Ok(&self.input[start..self.position])
    }

    fn u8(&mut self) -> Result<u8, ProtocolError> {
        Ok(self.take(1)?[0])
    }

    fn u16(&mut self) -> Result<u16, ProtocolError> {
        let mut bytes = [0_u8; 2];
        bytes.copy_from_slice(self.take(2)?);
        Ok(u16::from_be_bytes(bytes))
    }

    fn u32(&mut self) -> Result<u32, ProtocolError> {
        let mut bytes = [0_u8; 4];
        bytes.copy_from_slice(self.take(4)?);
        Ok(u32::from_be_bytes(bytes))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::parse_frame;

    #[test]
    fn hello_roundtrip() {
        let message = ControlMessage::Hello {
            capabilities: CAP_HEVC_DECODE | CAP_HOST | CAP_CURSOR_CACHE,
            device_name: "Riflo Mac".to_owned(),
        };
        let mut frame = BytesMut::new();
        encode_control_frame(&message, &mut frame).expect("encode control frame");
        let (parsed_frame, _) = parse_frame(&frame).expect("parse frame");
        let parsed = decode_control_message(parsed_frame.header.message_type, parsed_frame.payload)
            .expect("decode control message");
        assert_eq!(parsed, message);
    }

    #[test]
    fn telemetry_roundtrip_with_only_measured_fields() {
        let snapshot = TelemetrySnapshot {
            rtt_us: Some(4_200),
            loss_permille: Some(2),
            path: Some(ConnectionPath::Lan),
            codec: Some(Codec::Hevc),
            ..TelemetrySnapshot::default()
        };
        let message = ControlMessage::Telemetry(snapshot.clone());
        let payload = encode_control_payload(&message).expect("encode telemetry");
        assert_eq!(
            decode_control_message(CONTROL_TELEMETRY, &payload),
            Ok(message)
        );
    }

    #[test]
    fn telemetry_rejects_unknown_mask_bits() {
        let payload = [0, 0, 0, 0x80];
        assert_eq!(
            decode_control_message(CONTROL_TELEMETRY, &payload),
            Err(ProtocolError::InvalidTelemetryMask(0x80))
        );
    }

    #[test]
    fn capabilities_roundtrip() {
        let message = ControlMessage::Capabilities {
            capabilities: CAP_HEVC_ENCODE | CAP_HOST,
            max_fps: 120,
            max_width: 5120,
            max_height: 2880,
        };
        let payload = encode_control_payload(&message).expect("encode");
        assert_eq!(
            decode_control_message(CONTROL_CAPABILITIES, &payload),
            Ok(message)
        );
    }

    #[test]
    fn monitor_list_roundtrip() {
        let monitors = vec![
            MonitorInfo {
                monitor_id: 0,
                width: 2560,
                height: 1440,
                refresh_mhz: 120_000,
                scale_x100: 200,
                position_x: 0,
                position_y: 0,
                primary: true,
            },
            MonitorInfo {
                monitor_id: 1,
                width: 1920,
                height: 1080,
                refresh_mhz: 60_000,
                scale_x100: 100,
                position_x: 2560,
                position_y: 200,
                primary: false,
            },
        ];
        let message = ControlMessage::MonitorList { monitors };
        let payload = encode_control_payload(&message).expect("encode");
        assert_eq!(
            decode_control_message(CONTROL_MONITOR_LIST, &payload),
            Ok(message)
        );
    }

    #[test]
    fn select_monitor_and_quality_roundtrip() {
        let select = ControlMessage::SelectMonitor { monitor_id: 3 };
        let payload = encode_control_payload(&select).expect("encode");
        assert_eq!(
            decode_control_message(CONTROL_SELECT_MONITOR, &payload),
            Ok(select)
        );
        let quality = ControlMessage::QualityProfile {
            profile: Quality::Sharp,
        };
        let payload = encode_control_payload(&quality).expect("encode");
        assert_eq!(
            decode_control_message(CONTROL_QUALITY_PROFILE, &payload),
            Ok(quality)
        );
        assert!(decode_control_message(CONTROL_QUALITY_PROFILE, &[9]).is_err());
    }

    #[test]
    fn monitor_list_rejects_truncated_payload() {
        let payload = [2_u8, 0, 0];
        assert!(decode_control_message(CONTROL_MONITOR_LIST, &payload).is_err());
    }

    #[test]
    fn reserved_capability_bits_are_rejected() {
        let message = ControlMessage::Hello {
            capabilities: CAP_KNOWN_MASK + 1,
            device_name: "bad".to_owned(),
        };
        assert!(encode_control_payload(&message).is_err());
    }
}
