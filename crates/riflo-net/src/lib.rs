#![forbid(unsafe_code)]

mod channels;
mod connection;
mod discovery;
mod dispatch;
mod endpoint;
mod error;
mod peer;
mod trust;
mod wol;

pub use channels::{ReceivedFrameHeader, read_frame_into, write_encoded_frame, write_frame};
pub use connection::RifloConnection;
pub use discovery::{
    MDNS_SERVICE_TYPE, MdnsAdvertiser, MdnsBrowser, MdnsPorts, parse_resolved_service,
};
pub use dispatch::{DatagramDispatcher, DispatchStats};
pub use endpoint::{CONNECTION_CLOSE_AUTH_FAILURE, EndpointConfig, NetworkMode, RifloEndpoint};
pub use error::{NetError, Result};
pub use peer::{DiscoveredPeer, PEER_ID_LEN, PeerId};
pub use trust::TrustPolicy;
pub use wol::{WOL_DEFAULT_PORT, WOL_PACKET_LEN, magic_packet, send_wake_on_lan};
