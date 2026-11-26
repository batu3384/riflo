use std::{
    fmt,
    sync::atomic::{AtomicBool, AtomicU8, Ordering},
    time::{SystemTime, UNIX_EPOCH},
};

use subtle::ConstantTimeEq;

use crate::{CryptoError, Result};

const PIN_DIGITS: usize = 6;
const PIN_SPACE: u64 = 1_000_000;
const PIN_REJECTION_LIMIT: u32 = (((1_u64 << 32) / PIN_SPACE) * PIN_SPACE) as u32;
const PIN_MAX_FAILED_ATTEMPTS: u8 = 5;

#[derive(Clone, Copy, PartialEq, Eq)]
pub struct PairingPin([u8; PIN_DIGITS]);

impl PairingPin {
    pub fn generate() -> Result<Self> {
        let value = rejection_sampled_u32(PIN_REJECTION_LIMIT)? % PIN_SPACE as u32;
        let mut digits = [b'0'; PIN_DIGITS];
        let mut remainder = value;
        for index in (0..PIN_DIGITS).rev() {
            digits[index] = b'0' + (remainder % 10) as u8;
            remainder /= 10;
        }
        Ok(Self(digits))
    }

    pub fn from_digits(input: &str) -> Result<Self> {
        let bytes = input.as_bytes();
        if bytes.len() != PIN_DIGITS || !bytes.iter().all(u8::is_ascii_digit) {
            return Err(CryptoError::InvalidPinFormat);
        }
        let mut digits = [0_u8; PIN_DIGITS];
        digits.copy_from_slice(bytes);
        Ok(Self(digits))
    }

    pub fn as_bytes(&self) -> &[u8; PIN_DIGITS] {
        &self.0
    }

    pub fn constant_time_eq(&self, other: &Self) -> bool {
        self.0.ct_eq(&other.0).into()
    }
}

impl fmt::Display for PairingPin {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        for digit in self.0 {
            write!(f, "{}", digit as char)?;
        }
        Ok(())
    }
}

impl fmt::Debug for PairingPin {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "PairingPin(***)")
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PinVerification {
    Accepted,
    Rejected,
    Expired,
    AlreadyUsed,
    TooManyAttempts,
}

#[derive(Debug)]
pub struct PinChallenge {
    pin: PairingPin,
    expires_at_unix_secs: u64,
    used: AtomicBool,
    failed_attempts: AtomicU8,
}

impl PinChallenge {
    pub fn issue(ttl_secs: u64) -> Result<Self> {
        if ttl_secs == 0 {
            return Err(CryptoError::InvalidPinLifetime);
        }
        let now = unix_time_secs()?;
        let expires_at_unix_secs = now
            .checked_add(ttl_secs)
            .ok_or(CryptoError::InvalidPinLifetime)?;
        Ok(Self {
            pin: PairingPin::generate()?,
            expires_at_unix_secs,
            used: AtomicBool::new(false),
            failed_attempts: AtomicU8::new(0),
        })
    }

    pub fn pin(&self) -> &PairingPin {
        &self.pin
    }

    /// PIN ilk başarılı doğrulamada tüketilir — UI katmanı bayat PIN'i
    /// göstermeye devam etmemeli; bu sorguyla tazelenme kararı verilir.
    pub fn is_used(&self) -> bool {
        self.used.load(Ordering::Acquire)
    }

    pub const fn expires_at_unix_secs(&self) -> u64 {
        self.expires_at_unix_secs
    }

    /// İmza tutmayan eşleştirme denemesi. Beşinci kayıttan sonraki çağrı kilitler.
    pub fn note_failure(&self, now_unix_secs: u64) -> PinVerification {
        if now_unix_secs >= self.expires_at_unix_secs {
            return PinVerification::Expired;
        }
        if self.used.load(Ordering::Acquire) {
            return PinVerification::AlreadyUsed;
        }
        if self.is_exhausted() {
            return PinVerification::TooManyAttempts;
        }
        self.record_failed_attempt();
        PinVerification::Rejected
    }

    pub fn is_exhausted(&self) -> bool {
        self.failed_attempts.load(Ordering::Acquire) >= PIN_MAX_FAILED_ATTEMPTS
    }

    pub fn verify(&self, candidate: &PairingPin, now_unix_secs: u64) -> PinVerification {
        if now_unix_secs >= self.expires_at_unix_secs {
            return PinVerification::Expired;
        }
        if self.used.load(Ordering::Acquire) {
            return PinVerification::AlreadyUsed;
        }
        if self.failed_attempts.load(Ordering::Acquire) >= PIN_MAX_FAILED_ATTEMPTS {
            return PinVerification::TooManyAttempts;
        }
        if !self.pin.constant_time_eq(candidate) {
            self.record_failed_attempt();
            return PinVerification::Rejected;
        }
        match self
            .used
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
        {
            Ok(_) => PinVerification::Accepted,
            Err(_) => PinVerification::AlreadyUsed,
        }
    }

    fn record_failed_attempt(&self) {
        let mut current = self.failed_attempts.load(Ordering::Acquire);
        while current < PIN_MAX_FAILED_ATTEMPTS {
            match self.failed_attempts.compare_exchange_weak(
                current,
                current + 1,
                Ordering::AcqRel,
                Ordering::Acquire,
            ) {
                Ok(_) => return,
                Err(actual) => current = actual,
            }
        }
    }
}

pub fn unix_time_secs() -> Result<u64> {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_secs())
        .map_err(|_| CryptoError::SystemTimeBeforeUnixEpoch)
}

fn rejection_sampled_u32(limit: u32) -> Result<u32> {
    loop {
        let mut bytes = [0_u8; 4];
        getrandom::fill(&mut bytes)?;
        let value = u32::from_be_bytes(bytes);
        if value < limit {
            return Ok(value);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generated_pin_is_six_digits() {
        let pin = PairingPin::generate().expect("generate PIN");
        let text = pin.to_string();
        assert_eq!(text.len(), 6);
        assert!(text.bytes().all(|byte| byte.is_ascii_digit()));
        assert_eq!(PairingPin::from_digits(&text).expect("parse PIN"), pin);
    }

    #[test]
    fn invalid_pin_format_is_rejected() {
        assert!(PairingPin::from_digits("12345").is_err());
        assert!(PairingPin::from_digits("12345a").is_err());
    }

    #[test]
    fn challenge_accepts_once_and_rejects_wrong_pin() {
        let challenge = PinChallenge::issue(60).expect("issue challenge");
        let now = unix_time_secs().expect("unix time");
        let wrong = PairingPin::from_digits("000000").expect("wrong pin format");
        if !challenge.pin().constant_time_eq(&wrong) {
            assert_eq!(challenge.verify(&wrong, now), PinVerification::Rejected);
        }
        assert_eq!(
            challenge.verify(challenge.pin(), now),
            PinVerification::Accepted
        );
        assert_eq!(
            challenge.verify(challenge.pin(), now),
            PinVerification::AlreadyUsed
        );
    }

    #[test]
    fn repeated_wrong_attempts_exhaust_challenge() {
        let challenge = PinChallenge::issue(60).expect("issue challenge");
        let now = unix_time_secs().expect("unix time");
        let wrong_text = if challenge.pin().to_string() == "000000" {
            "000001"
        } else {
            "000000"
        };
        let wrong = PairingPin::from_digits(wrong_text).expect("wrong pin format");
        for _ in 0..5 {
            assert_eq!(challenge.verify(&wrong, now), PinVerification::Rejected);
        }
        assert_eq!(
            challenge.verify(challenge.pin(), now),
            PinVerification::TooManyAttempts
        );
    }

    #[test]
    fn five_external_failures_lock_the_correct_pin() {
        let challenge = PinChallenge::issue(60).expect("issue challenge");
        let now = unix_time_secs().expect("unix time");
        for _ in 0..5 {
            assert_eq!(challenge.note_failure(now), PinVerification::Rejected);
        }
        assert_eq!(
            challenge.verify(challenge.pin(), now),
            PinVerification::TooManyAttempts
        );
        assert!(challenge.is_exhausted());
    }

    #[test]
    fn expired_challenge_is_rejected() {
        let challenge = PinChallenge::issue(1).expect("issue challenge");
        assert_eq!(
            challenge.verify(challenge.pin(), challenge.expires_at_unix_secs()),
            PinVerification::Expired
        );
    }
}
