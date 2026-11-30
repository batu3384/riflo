use riflo_core::CoreError;
use riflo_crypto::CryptoError;
use riflo_protocol::ProtocolError;
use thiserror::Error;

use crate::PeerId;

#[derive(Debug, Error)]
pub enum NetError {
    #[error(transparent)]
    Protocol(#[from] ProtocolError),
    #[error(transparent)]
    Crypto(#[from] CryptoError),
    #[error(transparent)]
    Core(#[from] CoreError),
    #[error("endpoint closed")]
    EndpointClosed,
    #[error("peer {0} is not trusted")]
    UntrustedPeer(PeerId),
    #[error("invalid peer id: {0}")]
    InvalidPeerId(String),
    #[error("invalid discovered peer: {0}")]
    InvalidDiscoveredPeer(&'static str),
    #[error("discovered peer has no direct addresses")]
    MissingDirectAddresses,
    #[error("endpoint bind failed: {0}")]
    EndpointBind(String),
    #[error("connect failed: {0}")]
    Connect(String),
    #[error("accept failed: {0}")]
    Accept(String),
    #[error("stream open failed: {0}")]
    StreamOpen(String),
    #[error("stream read failed: {0}")]
    StreamRead(String),
    #[error("stream write failed: {0}")]
    StreamWrite(String),
    #[error("datagram send failed: {0}")]
    DatagramSend(String),
    #[error("datagram receive failed: {0}")]
    DatagramReceive(String),
    #[error("mDNS error: {0}")]
    Mdns(String),
    #[error("audio pipeline: {0}")]
    Audio(String),
    #[error("invalid configuration: {0}")]
    InvalidConfig(String),
    #[error("datagram dispatcher lock poisoned")]
    DispatcherPoisoned,
    #[error("operation timed out")]
    Timeout,
    #[error("host rejected session: untrusted")]
    HostRejectedUntrusted,
    #[error("host approval not granted")]
    HostApprovalNotGranted,
    #[error("session acknowledgement timed out — host hello not received")]
    SessionAckTimeout,
    #[error("connection closed before session ack: {0}")]
    ClosedBeforeAck(String),
    #[error("connect attempt superseded by a newer attempt — do not retry")]
    ConnectSuperseded,
    #[error("peer {0} already has a live session — shutdown before replacing")]
    AlreadyConnected(PeerId),
    #[error("invalid WoL MAC address length: {0}")]
    InvalidMacLength(usize),
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
}

pub type Result<T> = std::result::Result<T, NetError>;
