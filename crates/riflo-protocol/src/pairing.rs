use bytes::{BufMut, BytesMut};

use crate::ProtocolError;

pub const PAIRING_REQUEST_LEN: usize = 1 + 16 + 64;
pub const PAIRING_RESPONSE_LEN: usize = 1;
pub const PAIRING_DOMAIN: &[u8] = b"riflo-pair-v1";
pub const PAIRING_RESPONSE_ACCEPTED: u8 = 1;
pub const PAIRING_RESPONSE_REJECTED: u8 = 0;

/// İsim wire'da opsiyonel trailing — eski istemciler 81 byte exact gönderir.
pub const PAIRING_MAX_NAME_LEN: usize = 64;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PairingRequest {
    pub nonce: [u8; 16],
    pub signature: [u8; 64],
    /// SECURITY.md §6: kullanıcı trusted listesinde cihaz adı görebilmeli.
    pub device_name: String,
}

pub fn pairing_message_to_sign(
    pin_digits: &[u8],
    host_pubkey: &[u8; 32],
    client_pubkey: &[u8; 32],
    nonce: &[u8; 16],
) -> Vec<u8> {
    let mut message = Vec::with_capacity(PAIRING_DOMAIN.len() + pin_digits.len() + 32 + 32 + 16);
    message.extend_from_slice(PAIRING_DOMAIN);
    message.extend_from_slice(pin_digits);
    message.extend_from_slice(host_pubkey);
    message.extend_from_slice(client_pubkey);
    message.extend_from_slice(nonce);
    message
}

pub fn encode_pairing_request(request: &PairingRequest, out: &mut BytesMut) {
    out.put_u8(1);
    out.extend_from_slice(&request.nonce);
    out.extend_from_slice(&request.signature);
    let name_bytes = request.device_name.as_bytes();
    let name_len = name_bytes.len().min(PAIRING_MAX_NAME_LEN);
    if name_len > 0 {
        out.put_u8(name_len as u8);
        out.extend_from_slice(&name_bytes[..name_len]);
    }
}

pub fn decode_pairing_request(input: &[u8]) -> Result<PairingRequest, ProtocolError> {
    if input.len() < PAIRING_REQUEST_LEN || input[0] != 1 {
        return Err(ProtocolError::MalformedControlPayload);
    }
    let mut nonce = [0_u8; 16];
    let mut signature = [0_u8; 64];
    nonce.copy_from_slice(&input[1..17]);
    signature.copy_from_slice(&input[17..81]);
    // trailing isim — len byte + utf8; bozuksa isim boş kalır, pairing etkilenmez
    let mut device_name = String::new();
    if input.len() > PAIRING_REQUEST_LEN {
        let name_len = input[PAIRING_REQUEST_LEN] as usize;
        let start = PAIRING_REQUEST_LEN + 1;
        if name_len > 0
            && name_len <= PAIRING_MAX_NAME_LEN
            && input.len() >= start + name_len
            && let Ok(text) = std::str::from_utf8(&input[start..start + name_len])
        {
            device_name = text.to_owned();
        }
    }
    Ok(PairingRequest {
        nonce,
        signature,
        device_name,
    })
}
