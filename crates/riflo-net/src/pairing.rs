use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};

use riflo_crypto::{
    DeviceIdentity, DevicePublicKey, PinChallenge, PinVerification, TrustedPeers, unix_time_secs,
};
use riflo_protocol::StreamKind;
use riflo_protocol::pairing::{
    PAIRING_RESPONSE_ACCEPTED, PAIRING_RESPONSE_REJECTED, PairingRequest, decode_pairing_request,
    encode_pairing_request, pairing_message_to_sign,
};

use crate::{NetError, Result, RifloConnection};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PairingPinStatus {
    Disarmed,
    Valid,
    Expired,
    UsedUp,
}

pub struct PairingState {
    challenge: Mutex<Option<PinChallenge>>,
    armed: AtomicBool,
}

impl Default for PairingState {
    fn default() -> Self {
        Self::new()
    }
}

impl PairingState {
    pub fn new() -> Self {
        Self {
            challenge: Mutex::new(None),
            armed: AtomicBool::new(false),
        }
    }

    pub fn arm(&self, ttl_secs: u64) -> Result<String> {
        let challenge = PinChallenge::issue(ttl_secs).map_err(NetError::Crypto)?;
        let digits = std::str::from_utf8(challenge.pin().as_bytes())
            .map_err(|_| NetError::InvalidConfig("pin digits are not utf8".to_string()))?
            .to_owned();
        let mut guard = self
            .challenge
            .lock()
            .map_err(|_| NetError::DispatcherPoisoned)?;
        *guard = Some(challenge);
        self.armed.store(true, Ordering::Release);
        Ok(digits)
    }

    pub fn set_open(&self, open: bool) {
        self.armed.store(open, Ordering::Release);
    }

    pub fn disarm(&self) {
        self.armed.store(false, Ordering::Release);
        if let Ok(mut guard) = self.challenge.lock() {
            *guard = None;
        }
    }

    pub fn is_armed(&self) -> bool {
        self.armed.load(Ordering::Acquire)
    }

    /// PIN yaşam durumu — single-use + TTL yüzünden gösterilen PIN bayatlayabilir;
    /// UI bu sorguyla yeniden arm kararı verir.
    pub fn pin_status(&self) -> PairingPinStatus {
        if !self.is_armed() {
            return PairingPinStatus::Disarmed;
        }
        let Ok(guard) = self.challenge.lock() else {
            return PairingPinStatus::Disarmed;
        };
        let Some(challenge) = guard.as_ref() else {
            return PairingPinStatus::Disarmed;
        };
        if challenge.is_used() {
            return PairingPinStatus::UsedUp;
        }
        let now = riflo_crypto::unix_time_secs().unwrap_or(0);
        if now >= challenge.expires_at_unix_secs() {
            return PairingPinStatus::Expired;
        }
        PairingPinStatus::Valid
    }
}

pub async fn handle_pairing_connection(
    connection: &RifloConnection,
    state: &PairingState,
    trusted: &TrustedPeers,
    host_identity_pub: &[u8; 32],
    host_name: &str,
) -> Result<bool> {
    let (kind, mut send, mut recv) = connection.accept_bi_stream().await?;
    if kind != StreamKind::Pairing {
        return Ok(false);
    }
    let mut scratch = Vec::new();
    let header = crate::read_frame_into(&mut recv, &mut scratch).await?;
    let request = decode_pairing_request(&scratch[..header.payload_len])?;

    let outcome = verify_pairing(&request, state, connection, host_identity_pub, trusted);
    // kabulde client ismiyle trust kaydı — spec: kullanıcı cihaz adını görebilmeli
    if outcome && !request.device_name.is_empty() {
        if let Ok(client_pub) = DevicePublicKey::from_bytes(connection.remote_peer().as_bytes()) {
            let _ = trusted.set_name(&client_pub, &request.device_name);
        }
    }
    let response = if outcome {
        PAIRING_RESPONSE_ACCEPTED
    } else {
        PAIRING_RESPONSE_REJECTED
    };
    // response: status + host ismi trailing — client da host adını kaydedebilsin
    let mut response_payload = vec![response];
    let host_name_bytes = host_name.as_bytes();
    let host_name_len = host_name_bytes.len().min(64);
    if host_name_len > 0 {
        response_payload.push(host_name_len as u8);
        response_payload.extend_from_slice(&host_name_bytes[..host_name_len]);
    }
    crate::write_frame(&mut send, 1, 0, &response_payload).await?;
    let _ = send.finish();
    // shortcut: bağlantı drop edilirse flush edilmemiş yanıt kaybolur; endpoint sürücüsünün
    // paketi göndermesi için kısa bekleme. kalıcı çözüm: connection.closed() benzeri drained sinyali
    tokio::time::sleep(std::time::Duration::from_millis(150)).await;
    Ok(outcome)
}

fn verify_pairing(
    request: &PairingRequest,
    state: &PairingState,
    connection: &RifloConnection,
    host_identity_pub: &[u8; 32],
    trusted: &TrustedPeers,
) -> bool {
    let guard = match state.challenge.lock() {
        Ok(guard) => guard,
        Err(_) => return false,
    };
    let Some(challenge) = guard.as_ref() else {
        return false;
    };
    let Ok(client_pub) = DevicePublicKey::from_bytes(connection.remote_peer().as_bytes()) else {
        return false;
    };
    let message = pairing_message_to_sign(
        challenge.pin().as_bytes(),
        host_identity_pub,
        client_pub.as_bytes(),
        &request.nonce,
    );
    let signature = ed25519_dalek::Signature::from_bytes(&request.signature);
    if client_pub.verify(&message, &signature).is_err() {
        return false;
    }
    let now = match unix_time_secs() {
        Ok(now) => now,
        Err(_) => return false,
    };
    let candidate = match riflo_crypto::PairingPin::from_digits(
        std::str::from_utf8(challenge.pin().as_bytes()).unwrap_or("000000"),
    ) {
        Ok(pin) => pin,
        Err(_) => return false,
    };
    if challenge.verify(&candidate, now) != PinVerification::Accepted {
        return false;
    }
    trusted.trust(client_pub).is_ok()
}

/// Pairing sonucu — kabul durumu + host'un ilan ettiği cihaz adı (varsa).
pub struct PairingOutcome {
    pub accepted: bool,
    pub host_name: String,
}

pub async fn client_pair(
    connection: &RifloConnection,
    identity: &DeviceIdentity,
    pin_digits: &str,
    device_name: &str,
) -> Result<PairingOutcome> {
    let (mut send, mut recv) = connection.open_bi_stream(StreamKind::Pairing).await?;
    let mut nonce = [0_u8; 16];
    if getrandom::fill(&mut nonce).is_err() {
        return Err(NetError::InvalidConfig("rng unavailable".to_string()));
    }
    let Ok(host_pub) = DevicePublicKey::from_bytes(connection.remote_peer().as_bytes()) else {
        return Err(NetError::InvalidPeerId("invalid remote key".to_string()));
    };
    let message = pairing_message_to_sign(
        pin_digits.as_bytes(),
        host_pub.as_bytes(),
        identity.public_key().as_bytes(),
        &nonce,
    );
    let signature = identity.sign(&message);
    let request = PairingRequest {
        nonce,
        signature: signature.to_bytes(),
        device_name: device_name.to_owned(),
    };
    let mut payload = bytes::BytesMut::new();
    encode_pairing_request(&request, &mut payload);
    crate::write_frame(&mut send, 1, 0, &payload).await?;
    let mut scratch = Vec::new();
    // trusted peer'dan gelen pair bağlantısı host'ta doğrudan session kanalına düşer —
    // pairing stream hiç işlenmez ve yanıt gelmez; timeout olmadan bu bekleme sonsuzdur
    let header = tokio::time::timeout(
        std::time::Duration::from_secs(5),
        crate::read_frame_into(&mut recv, &mut scratch),
    )
    .await
    .map_err(|_| NetError::Timeout)??;
    let body = &scratch[..header.payload_len];
    let accepted = body.first() == Some(&PAIRING_RESPONSE_ACCEPTED);
    // trailing host ismi — response: status byte + name_len + utf8 (eski host 1 byte gönderir)
    let mut host_name = String::new();
    if body.len() > 2 {
        let name_len = body[1] as usize;
        if body.len() >= 2 + name_len
            && let Ok(text) = std::str::from_utf8(&body[2..2 + name_len])
        {
            host_name = text.to_owned();
        }
    }
    Ok(PairingOutcome { accepted, host_name })
}
