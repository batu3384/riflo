use std::fmt;

use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use zeroize::Zeroizing;

use crate::{CryptoError, Result};

pub const DEVICE_SECRET_KEY_LEN: usize = 32;
pub const DEVICE_PUBLIC_KEY_LEN: usize = 32;

#[derive(Clone)]
pub struct DeviceIdentity {
    signing_key: SigningKey,
}

impl DeviceIdentity {
    pub fn generate() -> Result<Self> {
        let mut seed = Zeroizing::new([0_u8; DEVICE_SECRET_KEY_LEN]);
        getrandom::fill(&mut seed[..])?;
        Ok(Self::from_seed(*seed))
    }

    pub fn from_seed(seed: [u8; DEVICE_SECRET_KEY_LEN]) -> Self {
        Self {
            signing_key: SigningKey::from_bytes(&seed),
        }
    }

    pub fn seed_bytes(&self) -> Zeroizing<[u8; DEVICE_SECRET_KEY_LEN]> {
        Zeroizing::new(self.signing_key.to_bytes())
    }

    pub fn public_key(&self) -> DevicePublicKey {
        DevicePublicKey(self.signing_key.verifying_key())
    }

    pub fn sign(&self, message: &[u8]) -> Signature {
        self.signing_key.sign(message)
    }

    pub fn verify(&self, message: &[u8], signature: &Signature) -> Result<()> {
        self.public_key().verify(message, signature)
    }
}

impl fmt::Debug for DeviceIdentity {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "DeviceIdentity(public={})", self.public_key())
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub struct DevicePublicKey(VerifyingKey);

impl DevicePublicKey {
    pub fn from_bytes(bytes: &[u8; DEVICE_PUBLIC_KEY_LEN]) -> Result<Self> {
        VerifyingKey::from_bytes(bytes)
            .map(Self)
            .map_err(|_| CryptoError::InvalidKeyData)
    }

    pub fn as_bytes(&self) -> &[u8; DEVICE_PUBLIC_KEY_LEN] {
        self.0.as_bytes()
    }

    pub fn as_verifying_key(&self) -> &VerifyingKey {
        &self.0
    }

    pub fn verify(&self, message: &[u8], signature: &Signature) -> Result<()> {
        self.0
            .verify_strict(message, signature)
            .map_err(|_| CryptoError::SignatureVerificationFailed)
    }

    pub fn to_hex(self) -> String {
        encode_hex(self.as_bytes())
    }
}

impl fmt::Display for DevicePublicKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&encode_hex(self.as_bytes()))
    }
}

impl fmt::Debug for DevicePublicKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        fmt::Display::fmt(self, f)
    }
}

fn encode_hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        out.push(HEX[usize::from(byte >> 4)] as char);
        out.push(HEX[usize::from(byte & 0x0f)] as char);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generated_identity_signs_and_verifies() {
        let identity = DeviceIdentity::generate().expect("generate identity");
        let signature = identity.sign(b"riflo");
        identity
            .verify(b"riflo", &signature)
            .expect("verify signature");
        assert!(identity.verify(b"other", &signature).is_err());
    }

    #[test]
    fn seed_roundtrip_preserves_public_key() {
        let identity = DeviceIdentity::generate().expect("generate identity");
        let restored = DeviceIdentity::from_seed(*identity.seed_bytes());
        assert_eq!(identity.public_key(), restored.public_key());
    }

    #[test]
    fn public_key_hex_is_64_chars() {
        let identity = DeviceIdentity::generate().expect("generate identity");
        assert_eq!(identity.public_key().to_hex().len(), 64);
    }
}
