use bytes::{Buf, BufMut, BytesMut};

use crate::ProtocolError;

pub const FILE_MSG_OFFER: u8 = 0x01;
pub const FILE_MSG_ACCEPT: u8 = 0x02;
pub const FILE_MSG_REJECT: u8 = 0x03;
pub const FILE_MSG_CHUNK: u8 = 0x04;
pub const FILE_MSG_DONE: u8 = 0x05;
pub const FILE_MSG_CANCEL: u8 = 0x06;

pub const FILE_NAME_MAX_LEN: usize = 512;
pub const FILE_CHUNK_MAX_PAYLOAD: usize = 256 * 1024;
pub const FILE_HASH_LEN: usize = 32;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FileTransferMessage {
    Offer {
        transfer_id: u32,
        name: String,
        size: u64,
    },
    Accept {
        transfer_id: u32,
        resume_offset: u64,
    },
    Reject {
        transfer_id: u32,
    },
    Chunk {
        transfer_id: u32,
        offset: u64,
        data: Vec<u8>,
    },
    Done {
        transfer_id: u32,
        sha256: [u8; FILE_HASH_LEN],
    },
    Cancel {
        transfer_id: u32,
    },
}

impl FileTransferMessage {
    pub const fn message_type(&self) -> u8 {
        match self {
            Self::Offer { .. } => FILE_MSG_OFFER,
            Self::Accept { .. } => FILE_MSG_ACCEPT,
            Self::Reject { .. } => FILE_MSG_REJECT,
            Self::Chunk { .. } => FILE_MSG_CHUNK,
            Self::Done { .. } => FILE_MSG_DONE,
            Self::Cancel { .. } => FILE_MSG_CANCEL,
        }
    }
}

pub fn encode_file_message(
    message: &FileTransferMessage,
    out: &mut BytesMut,
) -> Result<(), ProtocolError> {
    match message {
        FileTransferMessage::Offer {
            transfer_id,
            name,
            size,
        } => {
            let name_bytes = name.as_bytes();
            if name_bytes.len() > FILE_NAME_MAX_LEN {
                return Err(ProtocolError::PayloadTooLarge {
                    len: name_bytes.len(),
                    max: FILE_NAME_MAX_LEN,
                });
            }
            out.put_u32(*transfer_id);
            out.put_u16(name_bytes.len() as u16);
            out.extend_from_slice(name_bytes);
            out.put_u64(*size);
        }
        FileTransferMessage::Accept {
            transfer_id,
            resume_offset,
        } => {
            out.put_u32(*transfer_id);
            out.put_u64(*resume_offset);
        }
        FileTransferMessage::Reject { transfer_id }
        | FileTransferMessage::Cancel { transfer_id } => {
            out.put_u32(*transfer_id);
        }
        FileTransferMessage::Chunk {
            transfer_id,
            offset,
            data,
        } => {
            if data.len() > FILE_CHUNK_MAX_PAYLOAD {
                return Err(ProtocolError::PayloadTooLarge {
                    len: data.len(),
                    max: FILE_CHUNK_MAX_PAYLOAD,
                });
            }
            out.put_u32(*transfer_id);
            out.put_u64(*offset);
            out.extend_from_slice(data);
        }
        FileTransferMessage::Done {
            transfer_id,
            sha256,
        } => {
            out.put_u32(*transfer_id);
            out.extend_from_slice(sha256);
        }
    }
    Ok(())
}

pub fn decode_file_message(
    message_type: u8,
    payload: &[u8],
) -> Result<FileTransferMessage, ProtocolError> {
    let mut buf = payload;
    match message_type {
        FILE_MSG_OFFER => {
            if buf.len() < 14 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let transfer_id = buf.get_u32();
            let name_len = buf.get_u16() as usize;
            if name_len == 0 || name_len > FILE_NAME_MAX_LEN || buf.len() < name_len + 8 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let name_bytes = buf.copy_to_bytes(name_len);
            let name = String::from_utf8(name_bytes.to_vec())
                .map_err(|_| ProtocolError::MalformedControlPayload)?;
            let size = buf.get_u64();
            Ok(FileTransferMessage::Offer {
                transfer_id,
                name,
                size,
            })
        }
        FILE_MSG_ACCEPT => {
            if buf.len() != 12 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            Ok(FileTransferMessage::Accept {
                transfer_id: buf.get_u32(),
                resume_offset: buf.get_u64(),
            })
        }
        FILE_MSG_REJECT => {
            if buf.len() != 4 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            Ok(FileTransferMessage::Reject {
                transfer_id: buf.get_u32(),
            })
        }
        FILE_MSG_CANCEL => {
            if buf.len() != 4 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            Ok(FileTransferMessage::Cancel {
                transfer_id: buf.get_u32(),
            })
        }
        FILE_MSG_CHUNK => {
            if buf.len() < 12 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let transfer_id = buf.get_u32();
            let offset = buf.get_u64();
            let data = buf.to_vec();
            Ok(FileTransferMessage::Chunk {
                transfer_id,
                offset,
                data,
            })
        }
        FILE_MSG_DONE => {
            if buf.len() != 4 + FILE_HASH_LEN {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let transfer_id = buf.get_u32();
            let mut sha256 = [0_u8; FILE_HASH_LEN];
            sha256.copy_from_slice(&buf[..FILE_HASH_LEN]);
            Ok(FileTransferMessage::Done {
                transfer_id,
                sha256,
            })
        }
        other => Err(ProtocolError::UnknownControlType(other)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn roundtrip(message: FileTransferMessage) {
        let mut buf = BytesMut::new();
        encode_file_message(&message, &mut buf).expect("encode");
        let decoded = decode_file_message(message.message_type(), &buf).expect("decode");
        assert_eq!(decoded, message);
    }

    #[test]
    fn offer_roundtrip() {
        roundtrip(FileTransferMessage::Offer {
            transfer_id: 7,
            name: "video.mp4".to_string(),
            size: 1_500_000,
        });
    }

    #[test]
    fn all_variants_roundtrip() {
        roundtrip(FileTransferMessage::Accept {
            transfer_id: 1,
            resume_offset: 4096,
        });
        roundtrip(FileTransferMessage::Reject { transfer_id: 2 });
        roundtrip(FileTransferMessage::Cancel { transfer_id: 3 });
        roundtrip(FileTransferMessage::Chunk {
            transfer_id: 4,
            offset: 1024,
            data: vec![0xAB; 512],
        });
        roundtrip(FileTransferMessage::Done {
            transfer_id: 5,
            sha256: [7; 32],
        });
    }

    #[test]
    fn rejects_malformed() {
        assert!(decode_file_message(FILE_MSG_OFFER, &[0; 3]).is_err());
        assert!(decode_file_message(FILE_MSG_ACCEPT, &[0; 6]).is_err());
        assert!(decode_file_message(0x7F, &[0; 4]).is_err());
        // boş isim reddedilir
        let mut buf = BytesMut::new();
        buf.put_u32(1_u32);
        buf.put_u16(0_u16);
        buf.put_u64(10_u64);
        assert!(decode_file_message(FILE_MSG_OFFER, &buf).is_err());
    }

    #[test]
    fn rejects_oversized_name() {
        let long_name = "a".repeat(FILE_NAME_MAX_LEN + 1);
        let mut buf = BytesMut::new();
        let result = encode_file_message(
            &FileTransferMessage::Offer {
                transfer_id: 1,
                name: long_name,
                size: 1,
            },
            &mut buf,
        );
        assert!(result.is_err());
    }
}
