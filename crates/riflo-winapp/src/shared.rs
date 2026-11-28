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
pub static PRIVACY_TOGGLED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
pub static SHOW_WINDOW: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Host tarafi sohbet durumu — host.rs chat callback'i yazar, webui okur.
/// Cevap gondermek icin son aktif host session'i weak ref ile tutulur.
pub struct HostChatState {
    /// (from_me, text) sirasiyla — webui state push'a eklenir
    pub messages: Vec<(bool, String)>,
    /// cevap gonderilecek oturum — son mesaj gelen host session
    pub session: Option<std::sync::Weak<riflo_net::HostSession>>,
    /// okunmamis sayisi badge icin
    pub unread: u32,
}

pub static HOST_CHAT: std::sync::LazyLock<std::sync::Mutex<HostChatState>> =
    std::sync::LazyLock::new(|| {
        std::sync::Mutex::new(HostChatState {
            messages: Vec::new(),
            session: None,
            unread: 0,
        })
    });
