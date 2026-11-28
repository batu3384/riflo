//! webui/host/client arasında paylaşılan küçük ortak parçalar.
//! (Eski app.rs'nin egui arayüzü kaldırıldı; bu modül onun egui-olmayan kalıntısı.)

use std::sync::Arc;

use riflo_net::DiscoveredPeer;
use riflo_net::ClientSession;

pub fn uilog(message: &str) {
    use std::io::Write;
    let path = std::env::var("LOCALAPPDATA")
        .map(|d| format!("{d}\\riflo-ui.log"))
        .unwrap_or_else(|_| "riflo-ui.log".into());
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
        let _ = writeln!(f, "{}", message);
    }
}

/// Async pipeline'lardan UI/event-loop tarafına taşınan olaylar.
pub enum UiEvent {
    PeerFound(DiscoveredPeer),
    PeerLost(String),
    SessionStarted {
        peer: String,
        session: Arc<ClientSession>,
        frame_slot: crate::frameslot::SharedFrameSlot,
        input_tx: tokio::sync::mpsc::UnboundedSender<riflo_protocol::InputMessage>,
    },
    SessionFailed { peer: String, error: String },
    PairResult(Result<(), String>),
    ChatMessage { peer: String, text: String },
    /// uzak imleç konumu — wire normalize 0-65535 (her iki eksen)
    CursorMove { x: u16, y: u16 },
    DirListing { peer: String, path: String, entries: Vec<riflo_protocol::file_transfer::DirEntry> },
    DirError { peer: String, error: String },
}

/// Tray menüsünden "pencereyi göster" isteği — event loop kontrol edip öne getirir.
pub static SHOW_WINDOW: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
