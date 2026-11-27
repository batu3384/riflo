use bytes::BytesMut;
use iroh::endpoint::{RecvStream, SendStream};
use riflo_protocol::{ControlMessage, decode_control_message, encode_control_frame};

use crate::{NetError, Result, read_frame_into};

pub async fn send_control_message(send: &mut SendStream, message: &ControlMessage) -> Result<()> {
    let mut wire = BytesMut::new();
    encode_control_frame(message, &mut wire)?;
    crate::write_encoded_frame(send, &wire).await
}

pub async fn recv_control_message(
    recv: &mut RecvStream,
    scratch: &mut Vec<u8>,
) -> Result<ControlMessage> {
    let header = read_frame_into(recv, scratch).await?;
    decode_control_message(header.message_type, &scratch[..header.payload_len])
        .map_err(|err| NetError::StreamRead(err.to_string()))
}

pub trait EncoderControl: Send + Sync {
    fn set_target_bitrate(&self, bitrate: u32);
    fn set_target_fps(&self, fps: u16);
    fn request_keyframe(&self);
    /// 0 akıcı, 1 dengeli, 2 keskin. Varsayılan yok sayar.
    fn set_quality(&self, _profile: u8) {}
}

pub struct NoopEncoderControl;

impl EncoderControl for NoopEncoderControl {
    fn set_target_bitrate(&self, _bitrate: u32) {}
    fn set_target_fps(&self, _fps: u16) {}
    fn request_keyframe(&self) {}
}
