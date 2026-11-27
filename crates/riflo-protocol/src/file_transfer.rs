use bytes::{Buf, BufMut, BytesMut};

use crate::ProtocolError;

pub const FILE_MSG_OFFER: u8 = 0x01;
pub const FILE_MSG_ACCEPT: u8 = 0x02;
pub const FILE_MSG_REJECT: u8 = 0x03;
pub const FILE_MSG_CHUNK: u8 = 0x04;
pub const FILE_MSG_DONE: u8 = 0x05;
pub const FILE_MSG_CANCEL: u8 = 0x06;
pub const FILE_MSG_LIST: u8 = 0x07;
pub const FILE_MSG_LISTING: u8 = 0x08;
pub const FILE_MSG_PLACE: u8 = 0x09;
pub const FILE_MSG_PULL: u8 = 0x0A;
pub const FILE_MSG_PULL_RESULT: u8 = 0x0B;

pub const FILE_NAME_MAX_LEN: usize = 512;
pub const FILE_PATH_MAX_LEN: usize = 1024;
pub const FILE_LIST_MAX_ENTRIES: usize = 400;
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
    List {
        request_id: u32,
        path: String,
    },
    Listing {
        request_id: u32,
        status: u8,
        path: String,
        entries: Vec<DirEntry>,
    },
    /// Seçilen klasöre yükleme. Alıcı sormadan `directory` içine yazar.
    Place {
        transfer_id: u32,
        directory: String,
        name: String,
        size: u64,
    },
    Pull {
        request_id: u32,
        path: String,
    },
    PullResult {
        request_id: u32,
        status: u8,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DirEntry {
    pub name: String,
    pub is_dir: bool,
    pub size: u64,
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
            Self::List { .. } => FILE_MSG_LIST,
            Self::Listing { .. } => FILE_MSG_LISTING,
            Self::Place { .. } => FILE_MSG_PLACE,
            Self::Pull { .. } => FILE_MSG_PULL,
            Self::PullResult { .. } => FILE_MSG_PULL_RESULT,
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
        FileTransferMessage::List { request_id, path } => {
            put_text(out, *request_id, path, FILE_PATH_MAX_LEN)?;
        }
        FileTransferMessage::Pull { request_id, path } => {
            put_text(out, *request_id, path, FILE_PATH_MAX_LEN)?;
        }
        FileTransferMessage::PullResult {
            request_id,
            status,
        } => {
            out.put_u32(*request_id);
            out.put_u8(*status);
        }
        FileTransferMessage::Place {
            transfer_id,
            directory,
            name,
            size,
        } => {
            let dir = directory.as_bytes();
            let file = name.as_bytes();
            if dir.len() > FILE_PATH_MAX_LEN || file.is_empty() || file.len() > FILE_NAME_MAX_LEN {
                return Err(ProtocolError::PayloadTooLarge {
                    len: dir.len().max(file.len()),
                    max: FILE_PATH_MAX_LEN,
                });
            }
            out.put_u32(*transfer_id);
            out.put_u16(dir.len() as u16);
            out.extend_from_slice(dir);
            out.put_u16(file.len() as u16);
            out.extend_from_slice(file);
            out.put_u64(*size);
        }
        FileTransferMessage::Listing {
            request_id,
            status,
            path,
            entries,
        } => {
            let path_bytes = path.as_bytes();
            if path_bytes.len() > FILE_PATH_MAX_LEN {
                return Err(ProtocolError::PayloadTooLarge {
                    len: path_bytes.len(),
                    max: FILE_PATH_MAX_LEN,
                });
            }
            let kept: Vec<&DirEntry> = entries
                .iter()
                .filter(|entry| {
                    let len = entry.name.as_bytes().len();
                    !entry.name.is_empty() && len <= 255
                })
                .take(FILE_LIST_MAX_ENTRIES)
                .collect();
            out.put_u32(*request_id);
            out.put_u8(*status);
            out.put_u16(path_bytes.len() as u16);
            out.extend_from_slice(path_bytes);
            out.put_u16(kept.len() as u16);
            for entry in kept {
                let name = entry.name.as_bytes();
                out.put_u8(u8::from(entry.is_dir));
                out.put_u64(entry.size);
                out.put_u16(name.len() as u16);
                out.extend_from_slice(name);
            }
        }
    }
    Ok(())
}

fn put_text(out: &mut BytesMut, id: u32, text: &str, max: usize) -> Result<(), ProtocolError> {
    let bytes = text.as_bytes();
    if bytes.len() > max {
        return Err(ProtocolError::PayloadTooLarge {
            len: bytes.len(),
            max,
        });
    }
    out.put_u32(id);
    out.put_u16(bytes.len() as u16);
    out.extend_from_slice(bytes);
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
        FILE_MSG_LIST => decode_text(buf, FILE_PATH_MAX_LEN).map(|(request_id, path)| {
            FileTransferMessage::List { request_id, path }
        }),
        FILE_MSG_PULL => decode_text(buf, FILE_PATH_MAX_LEN).map(|(request_id, path)| {
            FileTransferMessage::Pull { request_id, path }
        }),
        FILE_MSG_PULL_RESULT => {
            if buf.len() != 5 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            Ok(FileTransferMessage::PullResult {
                request_id: buf.get_u32(),
                status: buf.get_u8(),
            })
        }
        FILE_MSG_PLACE => {
            if buf.len() < 8 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let transfer_id = buf.get_u32();
            let directory = take_text(&mut buf, FILE_PATH_MAX_LEN)?;
            let name = take_text(&mut buf, FILE_NAME_MAX_LEN)?;
            if buf.len() < 8 || name.is_empty() {
                return Err(ProtocolError::MalformedControlPayload);
            }
            Ok(FileTransferMessage::Place {
                transfer_id,
                directory,
                name,
                size: buf.get_u64(),
            })
        }
        FILE_MSG_LISTING => {
            if buf.len() < 9 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let request_id = buf.get_u32();
            let status = buf.get_u8();
            let path = take_text(&mut buf, FILE_PATH_MAX_LEN)?;
            if buf.len() < 2 {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let count = buf.get_u16() as usize;
            if count > FILE_LIST_MAX_ENTRIES {
                return Err(ProtocolError::MalformedControlPayload);
            }
            let mut entries = Vec::with_capacity(count);
            for _ in 0..count {
                if buf.len() < 11 {
                    return Err(ProtocolError::MalformedControlPayload);
                }
                let is_dir = buf.get_u8() == 1;
                let size = buf.get_u64();
                let name = take_text(&mut buf, 255)?;
                if name.is_empty() {
                    return Err(ProtocolError::MalformedControlPayload);
                }
                entries.push(DirEntry { name, is_dir, size });
            }
            Ok(FileTransferMessage::Listing {
                request_id,
                status,
                path,
                entries,
            })
        }
        other => Err(ProtocolError::UnknownControlType(other)),
    }
}

fn decode_text(mut buf: &[u8], max: usize) -> Result<(u32, String), ProtocolError> {
    if buf.len() < 6 {
        return Err(ProtocolError::MalformedControlPayload);
    }
    let id = buf.get_u32();
    let text = take_text(&mut buf, max)?;
    Ok((id, text))
}

fn take_text(buf: &mut &[u8], max: usize) -> Result<String, ProtocolError> {
    if buf.len() < 2 {
        return Err(ProtocolError::MalformedControlPayload);
    }
    let len = buf.get_u16() as usize;
    if len > max || buf.len() < len {
        return Err(ProtocolError::MalformedControlPayload);
    }
    let bytes = buf.copy_to_bytes(len);
    String::from_utf8(bytes.to_vec()).map_err(|_| ProtocolError::MalformedControlPayload)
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
        roundtrip(FileTransferMessage::List {
            request_id: 9,
            path: "/Users/riflo/Desktop".to_string(),
        });
        roundtrip(FileTransferMessage::Listing {
            request_id: 9,
            status: 0,
            path: "/Users/riflo/Desktop".to_string(),
            entries: vec![DirEntry {
                name: "notlar".to_string(),
                is_dir: true,
                size: 0,
            }],
        });
        roundtrip(FileTransferMessage::Place {
            transfer_id: 3,
            directory: "/Users/riflo/Desktop".to_string(),
            name: "rapor.pdf".to_string(),
            size: 42,
        });
        roundtrip(FileTransferMessage::Pull {
            request_id: 4,
            path: "/Users/riflo/Desktop/rapor.pdf".to_string(),
        });
        roundtrip(FileTransferMessage::PullResult {
            request_id: 4,
            status: 0,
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
