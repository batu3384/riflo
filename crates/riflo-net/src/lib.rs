#![deny(unsafe_code)]

/// stderr kapalıyken bile paniklemeyen crate-içi teşhis logu.
/// `eprintln!` write hatasında panic eder; burada hata bilinçli olarak yutulur.
macro_rules! write_log_line {
    ($writer:expr, $($arg:tt)*) => {{
        use std::io::Write as _;
        let _ = ::std::writeln!($writer, $($arg)*);
    }};
}
pub(crate) use write_log_line;

macro_rules! log_line {
    ($($arg:tt)*) => {{
        $crate::write_log_line!(::std::io::stderr().lock(), $($arg)*);
    }};
}
pub(crate) use log_line;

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
pub use connection::{CLOSE_CODE_APPROVAL_REQUIRED, ProbeOutcome, RifloConnection, monotonic_time_ns};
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

#[cfg(test)]
mod tests {
    use std::io::{Error, ErrorKind, Write};

    struct ClosedStderr;

    impl Write for ClosedStderr {
        fn write(&mut self, _buf: &[u8]) -> std::io::Result<usize> {
            Err(Error::new(ErrorKind::BrokenPipe, "simulated closed stderr"))
        }

        fn flush(&mut self) -> std::io::Result<()> {
            Err(Error::new(ErrorKind::BrokenPipe, "simulated closed stderr"))
        }
    }

    #[test]
    fn log_line_write_errors_are_ignored() {
        crate::log_line!("riflo-net: log regression test");

        // stderr fd'sini process içinde gerçekten kapatmak test process'indeki tüm
        // thread'leri etkiler ve Windows/Unix'te taşınabilir değil; BrokenPipe writer
        // kapalı stderr'in ürettiği aynı `Write::Err` dalını test eder.
        crate::write_log_line!(ClosedStderr, "riflo-net: kapalı stderr {}", 1);

        let host_name = "harness";
        let host_caps = 0x1f;
        let mut output = Vec::new();
        crate::write_log_line!(
            &mut output,
            "riflo-net: host oturum onayı alındı — {host_name} (caps {host_caps:#x})"
        );
        assert_eq!(
            String::from_utf8(output).expect("utf8"),
            "riflo-net: host oturum onayı alındı — harness (caps 0x1f)\n"
        );
    }
}
