use iroh::endpoint::{RecvStream, SendStream};
use riflo_protocol::{
    FrameHeader, MAX_STREAM_FRAME_PAYLOAD, ProtocolError, STREAM_FRAME_HEADER_LEN,
    decode_frame_header, encode_frame_header,
};

use crate::{NetError, Result};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ReceivedFrameHeader {
    pub message_type: u8,
    pub flags: u8,
    pub payload_len: usize,
}

pub async fn write_frame(
    send: &mut SendStream,
    message_type: u8,
    flags: u8,
    payload: &[u8],
) -> Result<()> {
    if payload.len() > MAX_STREAM_FRAME_PAYLOAD {
        return Err(ProtocolError::PayloadTooLarge {
            len: payload.len(),
            max: MAX_STREAM_FRAME_PAYLOAD,
        }
        .into());
    }
    let header = FrameHeader {
        message_type,
        flags,
        payload_len: payload.len() as u32,
    };
    let mut encoded_header = [0_u8; STREAM_FRAME_HEADER_LEN];
    encode_frame_header(header, &mut encoded_header)?;
    send.write_all(&encoded_header)
        .await
        .map_err(|err| NetError::StreamWrite(err.to_string()))?;
    send.write_all(payload)
        .await
        .map_err(|err| NetError::StreamWrite(err.to_string()))
}

pub async fn write_encoded_frame(send: &mut SendStream, encoded_frame: &[u8]) -> Result<()> {
    send.write_all(encoded_frame)
        .await
        .map_err(|err| NetError::StreamWrite(err.to_string()))
}

pub async fn read_frame_into(
    recv: &mut RecvStream,
    payload_buffer: &mut Vec<u8>,
) -> Result<ReceivedFrameHeader> {
    let mut header_bytes = [0_u8; STREAM_FRAME_HEADER_LEN];
    recv.read_exact(&mut header_bytes)
        .await
        .map_err(|err| NetError::StreamRead(err.to_string()))?;
    let header = decode_frame_header(&header_bytes)?;
    let payload_len = header.payload_len as usize;
    payload_buffer.clear();
    payload_buffer.resize(payload_len, 0);
    recv.read_exact(&mut payload_buffer[..])
        .await
        .map_err(|err| NetError::StreamRead(err.to_string()))?;
    Ok(ReceivedFrameHeader {
        message_type: header.message_type,
        flags: header.flags,
        payload_len,
    })
}
