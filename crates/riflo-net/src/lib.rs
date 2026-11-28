#![deny(unsafe_code)]

mod audio;
mod channels;
mod connect;
mod connection;
mod control_plane;
mod discovery;
mod dispatch;
mod endpoint;
mod error;
mod file_transfer;
mod media;
mod pairing;
mod peer;
mod session;
mod telemetry;
mod trust;
mod wol;

pub use audio::{AudioPcmCallback, AudioPlayer, AudioSender};
pub use channels::{ReceivedFrameHeader, read_frame_into, write_encoded_frame, write_frame};
pub use connect::{ClientConnector, ConnectedSession};
pub use connection::{ProbeOutcome, RifloConnection, monotonic_time_ns};
pub use control_plane::{
    EncoderControl, NoopEncoderControl, recv_control_message, send_control_message,
};
pub use discovery::{
    BrowseEvent, MDNS_SERVICE_TYPE, MdnsAdvertiser, MdnsBrowser, MdnsPorts, parse_resolved_service,
};
pub use dispatch::{DatagramDispatcher, DispatchStats};
pub use endpoint::{CONNECTION_CLOSE_AUTH_FAILURE, EndpointConfig, NetworkMode, RifloEndpoint};
pub use error::{NetError, Result};
pub use file_transfer::{
    DEFAULT_RATE_LIMIT_BYTES_PER_SEC, IncomingOffer, OfferCallback, RecvProgressCallback, ProgressCallback,
    ReceiveOutcome, TransferOutcome, file_accept_loop, receive_file, request_directory, request_pull,
    sanitize_file_name, send_file, send_file_into,
};
pub use media::{MediaReceiver, MediaSender};
pub use pairing::{PairingState, client_pair, handle_pairing_connection, handle_pairing_stream, PairingPinStatus};
pub use peer::{DiscoveredPeer, PEER_ID_LEN, PeerId};
pub use session::{
    ClientMediaPipeline, ClientSession, ClipboardCallback, FrameCallback, HostSession,
    InputCallback, MonitorListCallback,
};
pub use telemetry::{
    TelemetryReporter, apply_control_message, apply_telemetry, apply_telemetry_capped,
    quality_caps, report_once,
};
pub use trust::TrustPolicy;
pub use wol::{WOL_DEFAULT_PORT, WOL_PACKET_LEN, magic_packet, send_wake_on_lan};
