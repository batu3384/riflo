//! Ana pencere uygulaması — macOS Riflo arayüzünün Windows karşılığı.
//! egui tek pencere: cihaz kütüphanesi, eşleştirme, oturumlar, dosya gezgini,
//! bu PC ve ayarlar sekmeleri. Host daemon arka planda aynen çalışır (tray dahil).

#![cfg(windows)]

use std::collections::HashMap;
use std::sync::mpsc as std_mpsc;
use std::sync::Arc;

use eframe::egui;
use riflo_crypto::TrustedPeers;
use riflo_net::{ClientSession, DiscoveredPeer, PeerId};

use crate::l10n::s;

/// macOS RifloTheme birebir karşılığı — koyu lacivert zemin, mavi-cyan marka.
mod theme {
    use eframe::egui;

    pub const ACCENT: egui::Color32 = egui::Color32::from_rgb(46, 168, 255);   // 0.18,0.66,1.0
    pub const CYAN: egui::Color32 = egui::Color32::from_rgb(64, 219, 242);     // 0.25,0.86,0.95
    pub const ONLINE: egui::Color32 = egui::Color32::from_rgb(61, 219, 133);   // 0.24,0.86,0.52
    pub const WARNING: egui::Color32 = egui::Color32::from_rgb(255, 178, 64);
    pub const DANGER: egui::Color32 = egui::Color32::from_rgb(255, 92, 92);
    pub const CARD_RADIUS: f32 = 22.0;

    pub fn apply(ctx: &egui::Context) {
        let mut style = (*ctx.style()).clone();
        style.visuals.dark_mode = true;
        style.visuals.panel_fill = egui::Color32::from_rgb(7, 10, 20);
        style.visuals.window_fill = egui::Color32::from_rgb(13, 20, 38);
        style.visuals.extreme_bg_color = egui::Color32::from_rgb(4, 6, 14);
        style.visuals.widgets.noninteractive.fg_stroke.color = egui::Color32::WHITE;
        style.visuals.widgets.inactive.bg_fill = egui::Color32::from_rgb(24, 34, 58);
        style.visuals.widgets.inactive.weak_bg_fill = egui::Color32::from_rgb(24, 34, 58);
        style.visuals.widgets.hovered.bg_fill = egui::Color32::from_rgb(34, 48, 78);
        style.visuals.widgets.hovered.weak_bg_fill = egui::Color32::from_rgb(34, 48, 78);
        style.visuals.widgets.active.bg_fill = ACCENT;
        style.visuals.selection.bg_fill = ACCENT.gamma_multiply(0.6);
        style.spacing.item_spacing = egui::vec2(10.0, 10.0);
        ctx.set_style(style);
    }

    /// Cihaz kimliğinden deterministic gradyan — macOS DevicePreview monogram
    /// yaklaşımı: her cihazın rengi sabit ve tanınabilir.
    pub fn device_gradient(seed: &str) -> (egui::Color32, egui::Color32) {
        let hash = seed.bytes().fold(0u32, |acc, b| acc.wrapping_mul(31).wrapping_add(b as u32));
        let hue = (hash % 360) as f32 / 360.0;
        let (r1, g1, b1) = hsv(hue, 0.62, 0.34);
        let (r2, g2, b2) = hsv((hue + 0.08) % 1.0, 0.72, 0.16);
        (egui::Color32::from_rgb(r1, g1, b1), egui::Color32::from_rgb(r2, g2, b2))
    }

    fn hsv(h: f32, s: f32, v: f32) -> (u8, u8, u8) {
        let i = (h * 6.0).floor();
        let f = h * 6.0 - i;
        let (p, q, t) = (v * (1.0 - s), v * (1.0 - f * s), v * (1.0 - (1.0 - f) * s));
        let (r, g, b) = match (i as i32).rem_euclid(6) {
            0 => (v, t, p),
            1 => (q, v, p),
            2 => (p, v, t),
            3 => (p, q, v),
            4 => (t, p, v),
            _ => (v, p, q),
        };
        ((r * 255.0) as u8, (g * 255.0) as u8, (b * 255.0) as u8)
    }
}


/// UI'daki asenkron işlerin sonuç kanalı — tokio tarafı bunlara yazar,
/// egui update'te tüketilir.
pub enum UiEvent {
    PeerFound(DiscoveredPeer),
    PeerLost(String),
    SessionStarted { peer: String, session: Arc<ClientSession> },
    SessionFailed { peer: String, error: String },
    PairResult(Result<(), String>),
    ChatMessage { peer: String, text: String },
    DirListing { peer: String, path: String, entries: Vec<riflo_protocol::file_transfer::DirEntry> },
    DirError { peer: String, error: String },
}

struct DeviceEntry {
    peer_id: String,
    name: String,
    platform: String,
    online: bool,
    trusted: bool,
}

struct SessionEntry {
    session: Arc<ClientSession>,
    chat_log: Vec<(bool, String)>, // (benim_mi, metin)
    chat_draft: String,
    monitor_count: u8,
}

#[derive(PartialEq, Clone, Copy)]
enum Modal {
    None,
    Pairing,
    Settings,
    Sessions,
    Files,
}

pub struct RifloApp {
    modal: Modal,
    trusted_keys: std::collections::HashSet<String>,
    devices: HashMap<String, DeviceEntry>,
    sessions: HashMap<String, SessionEntry>,
    events_tx: std_mpsc::Sender<UiEvent>,
    events_rx: std_mpsc::Receiver<UiEvent>,
    rt: tokio::runtime::Handle,
    // eşleştirme formu
    pair_pin: String,
    pair_peer: String,
    pair_status: String,
    qr_payload: Option<(String, String)>, // (pin, payload)
    // dosya gezgini
    files_peer: String,
    files_path: String,
    files_entries: Vec<riflo_protocol::file_transfer::DirEntry>,
    files_status: String,
}

impl RifloApp {
    fn new(rt: tokio::runtime::Handle) -> Self {
        let (tx, rx) = std_mpsc::channel();
        crate::l10n::load();
        // eşleşmiş anahtarlar — LAN keşfiyle gelen kayıtların trusted işareti buradan
        let mut trusted_keys = std::collections::HashSet::new();
        {
            let trusted = TrustedPeers::persistent("riflo-default-trusted");
            trusted.load().ok();
            if let Ok(records) = trusted.records() {
                for record in records {
                    trusted_keys.insert(hex_key(record.public_key.as_bytes()));
                }
            }
        }
        let app = Self {
            modal: Modal::None,
            trusted_keys,
            devices: HashMap::new(),
            sessions: HashMap::new(),
            events_tx: tx.clone(),
            events_rx: rx,
            rt,
            pair_pin: String::new(),
            pair_peer: String::new(),
            pair_status: String::new(),
            qr_payload: None,
            files_peer: String::new(),
            files_path: String::new(),
            files_entries: Vec::new(),
            files_status: String::new(),
        };
        // LAN keşfi — tarayıcı task'i uygulama ömrünce yaşar
        let tx2 = tx.clone();
        app.rt.spawn(async move {
            let Ok(browser) = riflo_net::MdnsBrowser::start() else { return };
            loop {
                match browser.next_event().await {
                    Ok(riflo_net::BrowseEvent::Found(peer)) => {
                        let _ = tx2.send(UiEvent::PeerFound(peer));
                    }
                    Ok(riflo_net::BrowseEvent::Lost(name)) => {
                        let _ = tx2.send(UiEvent::PeerLost(name));
                    }
                    Err(_) => break,
                }
            }
        });
        // eşleşmiş cihazları yükle
        app.load_trusted();
        app
    }

    fn load_trusted(&self) {
        let tx = self.events_tx.clone();
        self.rt.spawn(async move {
            let trusted = TrustedPeers::persistent("riflo-default-trusted");
            trusted.load().ok();
            if let Ok(records) = trusted.records() {
                for record in records {
                    let Ok(peer_id) = riflo_net::PeerId::from_bytes(record.public_key.as_bytes()) else {
                        continue;
                    };
                    let mut peer = DiscoveredPeer::remote(peer_id);
                    peer.device_name = Some(record.metadata.name.clone());
                    let _ = tx.send(UiEvent::PeerFound(peer));
                }
            }
        });
    }

    fn consume_events(&mut self) {
        while let Ok(event) = self.events_rx.try_recv() {
            match event {
                UiEvent::PeerFound(peer) => {
                    let id = peer.peer_id.to_string();
                    let is_trusted = self.trusted_keys.contains(&id)
                        || peer.direct_addrs.is_empty();
                    let entry = self.devices.entry(id.clone()).or_insert_with(|| DeviceEntry {
                        peer_id: id,
                        name: String::new(),
                        platform: String::new(),
                        online: false,
                        trusted: false,
                    });
                    if let Some(name) = &peer.device_name {
                        entry.name = name.clone();
                    }
                    if let Some(platform) = &peer.platform {
                        entry.platform = platform.clone();
                    }
                    if !peer.direct_addrs.is_empty() {
                        entry.online = true;
                    }
                    if is_trusted {
                        entry.trusted = true;
                    }
                }
                UiEvent::PeerLost(name) => {
                    for device in self.devices.values_mut() {
                        if device.name == name {
                            device.online = false;
                        }
                    }
                }
                UiEvent::SessionStarted { peer, session } => {
                    // gelen sohbetleri UI'a bağla
                    let tx = self.events_tx.clone();
                    let peer_for_cb = peer.clone();
                    session.set_chat_callback(Box::new(move |text| {
                        let _ = tx.send(UiEvent::ChatMessage {
                            peer: peer_for_cb.clone(),
                            text,
                        });
                    }));
                    let count = crate::client::monitor_count_for(&session);
                    self.sessions.insert(peer.clone(), SessionEntry {
                        session,
                        chat_log: Vec::new(),
                        chat_draft: String::new(),
                        monitor_count: count,
                    });
                }
                UiEvent::SessionFailed { peer, error } => {
                    self.pair_status = format!("{peer}: {error}");
                }
                UiEvent::PairResult(result) => {
                    self.pair_status = match result {
                        Ok(()) => s("Eşleşme tamamlandı"),
                        Err(err) => err,
                    };
                    self.load_trusted();
                }
                UiEvent::ChatMessage { peer, text } => {
                    if let Some(entry) = self.sessions.get_mut(&peer) {
                        entry.chat_log.push((false, text));
                    }
                }
                UiEvent::DirListing { peer: _, path, entries } => {
                    self.files_path = path;
                    self.files_entries = entries;
                    self.files_status = String::new();
                }
                UiEvent::DirError { error, .. } => {
                    self.files_status = error;
                }
            }
        }
    }

    fn connect_to(&mut self, peer_id: String) {
        let Ok(peer) = peer_id.parse::<PeerId>() else { return };
        let tx = self.events_tx.clone();
        crate::client::connect_detached(peer, tx);
    }

    fn browse(&self, path: String) {
        let Some(entry) = self.sessions.get(&self.files_peer) else {
            return;
        };
        let conn = entry.session.connection().clone();
        let tx = self.events_tx.clone();
        let peer = self.files_peer.clone();
        self.rt.spawn(async move {
            match riflo_net::request_directory(&conn, &path).await {
                Ok((path, entries)) => {
                    let _ = tx.send(UiEvent::DirListing { peer, path, entries });
                }
                Err(err) => {
                    let _ = tx.send(UiEvent::DirError { peer, error: err.to_string() });
                }
            }
        });
    }

    // ---------- çizim ----------

    /// macOS LibraryView karşılığı — cihaz kartları grid'i.
    fn draw_library(&mut self, ui: &mut egui::Ui) {
        let width = ui.available_width();
        let card_w = 240.0_f32;
        let columns = ((width / (card_w + 22.0)).floor() as usize).max(1);
        let mut connect_peer = None;

        let mut entries: Vec<DeviceEntry> = self.devices.values().map(|d| DeviceEntry {
            peer_id: d.peer_id.clone(),
            name: d.name.clone(),
            platform: d.platform.clone(),
            online: d.online,
            trusted: d.trusted,
        }).collect();
        entries.sort_by(|a, b| b.online.cmp(&a.online).then(a.name.cmp(&b.name)));

        egui::ScrollArea::vertical().show(ui, |ui| {
            ui.add_space(8.0);
            if entries.is_empty() {
                ui.vertical_centered(|ui| {
                    ui.add_space(80.0);
                    ui.label(egui::RichText::new("📡").size(44.0));
                    ui.add_space(10.0);
                    ui.strong(egui::RichText::new(s("Yakında cihaz yok")).size(16.0));
                    ui.label(
                        egui::RichText::new(s("Aynı ağdaki Riflo cihazları burada belirir"))
                            .color(egui::Color32::from_white_alpha(140)),
                    );
                });
            }
            let mut index = 0usize;
            while index < entries.len() {
                ui.horizontal(|ui| {
                    ui.add_space(8.0);
                    for _ in 0..columns {
                        if index >= entries.len() {
                            break;
                        }
                        let device = &entries[index];
                        if draw_device_card(ui, device, self.sessions.contains_key(&device.peer_id)) {
                            connect_peer = Some(device.peer_id.clone());
                        }
                        index += 1;
                    }
                });
                ui.add_space(12.0);
            }
        });
        if let Some(peer) = connect_peer {
            self.connect_to(peer);
        }
    }

    /// Eşleştirme modal'i — iki yön tek sheet'te (macOS PairingSheet).
    fn draw_pairing(&mut self, ui: &mut egui::Ui) {
        ui.strong(s("Bu PC'yi eşleştir"));
        ui.label(
            egui::RichText::new(s("Karşı cihaz bu kodu ya da QR'ı kullanır — 2 dakika geçerli"))
                .small()
                .color(egui::Color32::from_white_alpha(140)),
        );
        if ui.button(s("Kod üret")).clicked() {
            if let Some(state) = crate::host::HOST_STATE.get() {
                // tray ile aynı PIN cache — iki yerden üretim ezmesin
                let pin = {
                    let mut cache = state.pin_cache.lock().unwrap();
                    let fresh = cache
                        .as_ref()
                        .map(|(_, at)| at.elapsed() < std::time::Duration::from_secs(105))
                        .unwrap_or(false);
                    if fresh {
                        cache.as_ref().unwrap().0.clone()
                    } else {
                        let pin = state.pairing.arm(120).unwrap_or_else(|_| "------".into());
                        *cache = Some((pin.clone(), std::time::Instant::now()));
                        pin
                    }
                };
                let ip = lan_ipv4().unwrap_or_else(|| "0.0.0.0".into());
                let payload = format!(
                    "riflo://pair?v=1&id={}&pin={}&ip={}&port={}",
                    state.self_peer_id, pin, ip, state.self_udp_port
                );
                self.qr_payload = Some((pin, payload));
            }
        }
        if let Some((pin, payload)) = &self.qr_payload {
            ui.strong(egui::RichText::new(pin).size(24.0).color(theme::ACCENT));
            draw_qr(ui, payload);
        }
        ui.separator();
        ui.strong(s("Başka cihaza bağlan"));
        ui.horizontal(|ui| {
            ui.label("PIN:");
            ui.add(egui::TextEdit::singleline(&mut self.pair_pin).desired_width(90.0));
            ui.label(s("Peer id (opsiyonel):"));
            ui.add(egui::TextEdit::singleline(&mut self.pair_peer).desired_width(220.0));
        });
        if ui.button(s("Eşleştir")).clicked() {
            let pin = self.pair_pin.trim().to_string();
            let peer = self.pair_peer.trim().to_string();
            if pin.len() == 6 {
                let tx = self.events_tx.clone();
                std::thread::spawn(move || {
                    let result = crate::client::pair_and_save(
                        if peer.is_empty() { None } else { Some(peer.as_str()) },
                        &pin,
                    );
                    let _ = tx.send(UiEvent::PairResult(result));
                });
                self.pair_status = s("Eşleştiriliyor…");
            } else {
                self.pair_status = s("6 haneli kod gerekli");
            }
        }
        if !self.pair_status.is_empty() {
            ui.small(self.pair_status.clone());
        }
    }

    fn draw_sessions(&mut self, ui: &mut egui::Ui) {
        ui.heading(s("Oturumlar"));
        ui.separator();
        if self.sessions.is_empty() {
            ui.label(s("Aktif oturum yok — cihaz listesinden bağlanın"));
            return;
        }
        let mut quality_change = None;
        let mut monitor_select = None;
        let mut chat_send = None;
        let mut disconnect = None;
        for (peer, entry) in self.sessions.iter_mut() {
            entry.monitor_count = crate::client::monitor_count_for(&entry.session);
            ui.group(|ui| {
                ui.horizontal(|ui| {
                    ui.strong(peer.chars().take(12).collect::<String>());
                    if ui.button(s("Kes")).clicked() {
                        disconnect = Some(peer.clone());
                    }
                    egui::ComboBox::from_id_salt(format!("q{peer}"))
                        .selected_text(s("Kalite"))
                        .show_ui(ui, |ui| {
                            for (label, q) in [
                                ("Akıcı", riflo_protocol::Quality::Fluent),
                                ("Dengeli", riflo_protocol::Quality::Balanced),
                                ("Keskin", riflo_protocol::Quality::Sharp),
                            ] {
                                if ui.selectable_label(false, s(label)).clicked() {
                                    quality_change = Some((entry.session.clone(), q));
                                }
                            }
                        });
                    if entry.monitor_count > 0 {
                        for index in 0..entry.monitor_count {
                            if ui.button(format!("🖥{}", index + 1)).clicked() {
                                monitor_select = Some((entry.session.clone(), index));
                            }
                        }
                    }
                });
                // sohbet
                ui.separator();
                egui::ScrollArea::vertical().max_height(120.0).show(ui, |ui| {
                    for (mine, text) in &entry.chat_log {
                        let who = if *mine { s("ben") } else { s("uzaktan") };
                        ui.label(format!("{who}: {text}"));
                    }
                });
                ui.horizontal(|ui| {
                    let response = ui.add(
                        egui::TextEdit::singleline(&mut entry.chat_draft).desired_width(300.0),
                    );
                    if (ui.button(s("Gönder")).clicked()
                        || (response.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter))))
                        && !entry.chat_draft.trim().is_empty()
                    {
                        let text = entry.chat_draft.trim().to_string();
                        entry.chat_log.push((true, text.clone()));
                        chat_send = Some((entry.session.clone(), text));
                        entry.chat_draft.clear();
                    }
                });
            });
        }
        if let Some((session, q)) = quality_change {
            let rt = self.rt.clone();
            rt.spawn(async move {
                let _ = session.send_quality_profile(q).await;
            });
        }
        if let Some((session, index)) = monitor_select {
            let rt = self.rt.clone();
            rt.spawn(async move {
                let _ = session.select_monitor(index).await;
            });
        }
        if let Some((session, text)) = chat_send {
            let rt = self.rt.clone();
            rt.spawn(async move {
                let _ = session.send_chat(text).await;
            });
        }
        if let Some(peer) = disconnect {
            if let Some(entry) = self.sessions.remove(&peer) {
                // shutdown(self) tüketir — başka referanslar yaşayabilir (video
                // penceresi); Arc'i sızdırmak yerine kapanışı bağlantı üzerinden tetikle
                entry.session.connection().close(0, b"user disconnected");
            }
        }
    }

    fn draw_files(&mut self, ui: &mut egui::Ui) {
        ui.heading(s("Dosyalar"));
        ui.separator();
        // oturum seçici
        let peers: Vec<String> = self.sessions.keys().cloned().collect();
        if peers.is_empty() {
            ui.label(s("Dosya gezgini için önce bir cihaza bağlanın"));
            return;
        }
        ui.horizontal(|ui| {
            ui.label(s("Cihaz:"));
            for peer in &peers {
                let short: String = peer.chars().take(8).collect();
                if ui.selectable_label(self.files_peer == *peer, short).clicked() {
                    self.files_peer = peer.clone();
                    self.browse(String::new());
                }
            }
        });
        if self.files_peer.is_empty() {
            self.files_peer = peers[0].clone();
            self.browse(String::new());
            return;
        }
        ui.horizontal(|ui| {
            ui.label(s("Yol:"));
            if ui
                .add(egui::TextEdit::singleline(&mut self.files_path).desired_width(320.0))
                .lost_focus()
                && ui.input(|i| i.key_pressed(egui::Key::Enter))
            {
                let path = self.files_path.clone();
                self.browse(path);
            }
            if ui.button("↻").clicked() {
                let path = self.files_path.clone();
                self.browse(path);
            }
        });
        if !self.files_status.is_empty() {
            ui.colored_label(egui::Color32::from_rgb(220, 100, 100), self.files_status.clone());
        }
        let mut navigate = None;
        let mut download = None;
        egui::ScrollArea::vertical().show(ui, |ui| {
            egui::Grid::new("filesgrid").striped(true).show(ui, |ui| {
                for entry in &self.files_entries {
                    if entry.is_dir {
                        if ui.link(format!("📁 {}", entry.name)).clicked() {
                            let base = self.files_path.trim_end_matches(&['/', '\\'][..]);
                            navigate = Some(format!("{base}/{}", entry.name));
                        }
                        ui.label("");
                        ui.label("");
                    } else {
                        ui.label(format!("📄 {}", entry.name));
                        ui.label(format_size(entry.size));
                        if ui.button(s("İndir")).clicked() {
                            download = Some(entry.name.clone());
                        }
                    }
                    ui.end_row();
                }
            });
        });
        if let Some(path) = navigate {
            self.browse(path);
        }
        if let Some(name) = download {
            // pull akışı: istek + gelen offer'ı Downloads'a otomatik kabul
            if let Some(entry) = self.sessions.get(&self.files_peer) {
                let conn = entry.session.connection().clone();
                let base = self.files_path.trim_end_matches(&['/', '\\'][..]).to_string();
                let remote = format!("{base}/{name}");
                self.files_status = s("İndiriliyor…");
                self.rt.spawn(async move {
                    let dest_dir = std::env::var_os("USERPROFILE")
                        .map(std::path::PathBuf::from)
                        .map(|p| p.join("Downloads"))
                        .unwrap_or_else(|| std::path::PathBuf::from("."));
                    let name2 = std::path::Path::new(&remote)
                        .file_name()
                        .map(|n| n.to_string_lossy().to_string())
                        .unwrap_or_else(|| "indirilen".into());
                    let dest = dest_dir.join(&name2);
                    let dest_offer = dest.clone();
                    let accept_conn = conn.clone();
                    let accept = tokio::spawn(async move {
                        let offer: riflo_net::OfferCallback = Arc::new(move |incoming| {
                            let target = dest_offer.clone();
                            tokio::spawn(async move {
                                incoming.accept(target).await;
                            });
                        });
                        let progress: riflo_net::RecvProgressCallback = Arc::new(|_, _, _, _| {});
                        riflo_net::file_accept_loop(accept_conn, offer, progress).await;
                    });
                    let _ = riflo_net::request_pull(&conn, &remote).await;
                    tokio::time::sleep(std::time::Duration::from_secs(4)).await;
                    accept.abort();
                });
            }
        }
    }

    fn draw_settings(&mut self, ui: &mut egui::Ui) {
        // macOS SettingsView: dil + genel + bu Mac bölümleri tek sheet'te
        ui.strong(s("Dil"));
        ui.horizontal(|ui| {
            let mut en = crate::l10n::is_en();
            if ui.radio_value(&mut en, false, "Türkçe").clicked() {
                crate::l10n::persist(0);
            }
            if ui.radio_value(&mut en, true, "English").clicked() {
                crate::l10n::persist(1);
            }
        });
        ui.separator();
        ui.strong(s("Genel"));
        let mut autostart = crate::autostart::is_enabled();
        if ui.checkbox(&mut autostart, s("Windows ile başlat")).changed() {
            crate::autostart::set_enabled(autostart);
        }
        ui.separator();
        ui.strong(s("Bu PC"));
        let Some(state) = crate::host::HOST_STATE.get() else {
            ui.label(s("Daemon henüz hazır değil"));
            return;
        };
        use std::sync::atomic::Ordering;
        let mut access = state.remote_access.load(Ordering::Relaxed);
        if ui.checkbox(&mut access, s("Uzaktan erişim")).changed() {
            state.remote_access.store(access, Ordering::Relaxed);
        }
        let mut approval = state.require_approval.load(Ordering::Relaxed);
        if ui.checkbox(&mut approval, s("Her bağlantıda onay iste")).changed() {
            state.require_approval.store(approval, Ordering::Relaxed);
        }
        let mut privacy = state.privacy_shield.load(Ordering::Relaxed);
        if ui.checkbox(&mut privacy, s("Bağlantı sırasında ekranı karart")).changed() {
            state.privacy_shield.store(privacy, Ordering::Relaxed);
        }
        let count = state.active_session_count();
        if count > 0 {
            ui.separator();
            ui.colored_label(
                theme::WARNING,
                crate::l10n::f("⚠ {count} cihaz bu PC'yi kontrol ediyor", count),
            );
            if ui.button(s("Tüm bağlantıları kes")).clicked() {
                state.terminate_all_sessions();
            }
        }
    }
}

/// Tray menüsünden pencereyi geri açma sinyali — tray thread'i yazar, egui okur.
pub static SHOW_WINDOW: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

impl eframe::App for RifloApp {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.consume_events();
        // kapanma isteğini gizlemeye çevir — daemon process'te yaşamaya devam eder
        if ctx.input(|i| i.viewport().close_requested()) {
            ctx.send_viewport_cmd(egui::ViewportCommand::CancelClose);
            ctx.send_viewport_cmd(egui::ViewportCommand::Visible(false));
        }
        if SHOW_WINDOW.swap(false, std::sync::atomic::Ordering::Relaxed) {
            ctx.send_viewport_cmd(egui::ViewportCommand::Visible(true));
            ctx.send_viewport_cmd(egui::ViewportCommand::Focus);
        }
        theme::apply(ctx);
        // macOS MainWindow karşılığı: üst bar + cihaz kartları grid'i;
        // eşleştirme/ayarlar/oturumlar/dosyalar modal sheet olarak açılır
        egui::TopBottomPanel::top("brandbar").show(ctx, |ui| {
            ui.add_space(6.0);
            ui.horizontal(|ui| {
                ui.strong(egui::RichText::new("Riflo").size(20.0).color(egui::Color32::WHITE));
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    if ui.button(s("Ayarlar")).clicked() {
                        self.modal = Modal::Settings;
                    }
                    if ui.button(s("Eşleştir")).clicked() {
                        self.modal = Modal::Pairing;
                    }
                    if !self.sessions.is_empty() {
                        if ui
                            .button(egui::RichText::new(s("Oturumlar")).color(theme::ACCENT))
                            .clicked()
                        {
                            self.modal = Modal::Sessions;
                        }
                        if ui.button(s("Dosyalar")).clicked() {
                            self.modal = Modal::Files;
                        }
                    }
                });
            });
            ui.add_space(6.0);
        });
        egui::CentralPanel::default().show(ctx, |ui| self.draw_library(ui));

        // modal sheet'ler — macOS'taki sunum modeliyle aynı
        if self.modal != Modal::None {
            let title = match self.modal {
                Modal::Pairing => s("Cihaz eşleştir"),
                Modal::Settings => s("Ayarlar"),
                Modal::Sessions => s("Oturumlar"),
                Modal::Files => s("Dosyalar"),
                Modal::None => String::new(),
            };
            let mut open = true;
            egui::Window::new(title)
                .open(&mut open)
                .collapsible(false)
                .default_size([560.0, 440.0])
                .show(ctx, |ui| match self.modal {
                    Modal::Pairing => self.draw_pairing(ui),
                    Modal::Settings => self.draw_settings(ui),
                    Modal::Sessions => self.draw_sessions(ui),
                    Modal::Files => self.draw_files(ui),
                    Modal::None => {}
                });
            if !open {
                self.modal = Modal::None;
            }
        }
        ctx.request_repaint_after(std::time::Duration::from_secs(1));
    }
}


/// Tek cihaz kartı — macOS DeviceCard görsel dili.
/// true dönerse kullanıcı bağlanmak istedi.
fn draw_device_card(ui: &mut egui::Ui, device: &DeviceEntry, active: bool) -> bool {
    let card_w = 240.0_f32;
    let card_h = card_w * 10.0 / 16.0; // macOS previewAspect 16:10
    let (rect, response) = ui.allocate_exact_size(
        egui::vec2(card_w, card_h),
        egui::Sense::click(),
    );
    let hovering = response.hovered();
    let painter = ui.painter();

    let (top, bottom) = theme::device_gradient(&device.peer_id);
    let dimmed = !device.online;
    let (top, bottom) = if dimmed {
        (top.gamma_multiply(0.4), bottom.gamma_multiply(0.4))
    } else {
        (top, bottom)
    };
    painter.rect_filled(rect, theme::CARD_RADIUS, bottom);
    {
        use egui::epaint::{Mesh, Vertex, WHITE_UV};
        let mut mesh = Mesh::default();
        let half = egui::Rect::from_min_max(rect.min, egui::pos2(rect.max.x, rect.center().y));
        for (pos, color) in [
            (half.left_top(), top),
            (half.right_top(), top),
            (half.right_bottom(), bottom),
            (half.left_bottom(), bottom),
        ] {
            mesh.vertices.push(Vertex { pos, uv: WHITE_UV, color });
        }
        mesh.add_triangle(0, 1, 2);
        mesh.add_triangle(0, 2, 3);
        painter.add(egui::Shape::mesh(mesh));
    }
    painter.rect_filled(
        egui::Rect::from_min_max(
            egui::pos2(rect.min.x, rect.max.y - 58.0),
            rect.max,
        ),
        theme::CARD_RADIUS,
        egui::Color32::from_black_alpha(150),
    );

    let mono = device.name.chars().next().unwrap_or('?').to_uppercase().to_string();
    painter.text(
        rect.center() - egui::vec2(0.0, 14.0),
        egui::Align2::CENTER_CENTER,
        mono,
        egui::FontId::proportional(52.0),
        egui::Color32::from_white_alpha(if dimmed { 60 } else { 110 }),
    );

    let badge_center = rect.min + egui::vec2(28.0, 26.0);
    painter.circle_filled(badge_center, 15.0, egui::Color32::from_white_alpha(36));
    let symbol = match device.platform.as_str() {
        p if p.contains("macos") => "",
        p if p.contains("windows") => "⊞",
        p if p.contains("ios") => "",
        _ => "?",
    };
    painter.text(
        badge_center,
        egui::Align2::CENTER_CENTER,
        symbol,
        egui::FontId::proportional(15.0),
        egui::Color32::WHITE,
    );

    if active || device.online {
        let (label, tint) = if active {
            (s("Etkin"), theme::ACCENT)
        } else {
            (s("Çevrimiçi"), theme::ONLINE)
        };
        let chip_pos = egui::pos2(rect.max.x - 74.0, rect.min.y + 10.0);
        let chip_rect = egui::Rect::from_min_size(chip_pos, egui::vec2(64.0, 22.0));
        painter.rect_filled(chip_rect, 11.0, egui::Color32::from_black_alpha(120));
        painter.circle_filled(chip_rect.min + egui::vec2(11.0, 11.0), 3.5, tint);
        painter.text(
            chip_rect.min + egui::vec2(20.0, 11.0),
            egui::Align2::LEFT_CENTER,
            label,
            egui::FontId::proportional(11.0),
            egui::Color32::WHITE,
        );
    }

    let name = if device.name.is_empty() { s("İsimsiz cihaz") } else { device.name.clone() };
    painter.text(
        egui::pos2(rect.min.x + 14.0, rect.max.y - 40.0),
        egui::Align2::LEFT_CENTER,
        name,
        egui::FontId::proportional(16.0),
        egui::Color32::WHITE,
    );
    let status = if active {
        s("Bağlı")
    } else if device.online {
        if device.trusted { s("Çevrimiçi · Eşleşmiş") } else { s("Çevrimiçi") }
    } else if device.trusted {
        s("Çevrimdışı")
    } else {
        s("Yakında")
    };
    painter.text(
        egui::pos2(rect.min.x + 14.0, rect.max.y - 20.0),
        egui::Align2::LEFT_CENTER,
        status,
        egui::FontId::proportional(12.0),
        egui::Color32::from_white_alpha(180),
    );

    if hovering {
        let play_center = egui::pos2(rect.max.x - 30.0, rect.max.y - 30.0);
        painter.circle_filled(play_center, 17.0, theme::ACCENT.gamma_multiply(0.85));
        painter.text(
            play_center,
            egui::Align2::CENTER_CENTER,
            "▶",
            egui::FontId::proportional(14.0),
            egui::Color32::WHITE,
        );
    }

    let stroke_color = if hovering {
        theme::ACCENT
    } else {
        egui::Color32::from_white_alpha(23)
    };
    painter.rect_stroke(
        rect,
        theme::CARD_RADIUS,
        egui::Stroke::new(if hovering { 1.5 } else { 1.0 }, stroke_color),
        egui::StrokeKind::Outside,
    );
    response.clicked()
}

/// QR'ı egui painter ile çizer — texture taşımaya gerek yok.
fn draw_qr(ui: &mut egui::Ui, payload: &str) {
    let Ok(code) = qrcode::QrCode::new(payload.as_bytes()) else { return };
    let width = code.width();
    let size = 180.0;
    let module = size / width as f32;
    let (rect, _) = ui.allocate_exact_size(
        egui::vec2(size + 16.0, size + 16.0),
        egui::Sense::hover(),
    );
    let painter = ui.painter();
    painter.rect_filled(rect, 4.0, egui::Color32::WHITE);
    for y in 0..width {
        for x in 0..width {
            if code[(x, y)] == qrcode::types::Color::Dark {
                let min = egui::pos2(
                    rect.min.x + 8.0 + x as f32 * module,
                    rect.min.y + 8.0 + y as f32 * module,
                );
                painter.rect_filled(
                    egui::Rect::from_min_size(min, egui::vec2(module, module)),
                    0.0,
                    egui::Color32::BLACK,
                );
            }
        }
    }
}

fn hex_key(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn lan_ipv4() -> Option<String> {
    use std::net::UdpSocket;
    let socket = UdpSocket::bind("0.0.0.0:0").ok()?;
    socket.connect("192.168.1.1:80").ok()?;
    Some(socket.local_addr().ok()?.ip().to_string())
}

fn format_size(size: u64) -> String {
    if size >= 1 << 30 {
        format!("{:.1} GB", size as f64 / (1u64 << 30) as f64)
    } else if size >= 1 << 20 {
        format!("{:.1} MB", size as f64 / (1u64 << 20) as f64)
    } else if size >= 1 << 10 {
        format!("{:.1} KB", size as f64 / (1u64 << 10) as f64)
    } else {
        format!("{size} B")
    }
}

/// Ana pencereyi başlatır — host daemon arka thread'de aynen yaşar.
pub fn run() {
    // host daemon + tray: ayrı thread — mevcut davranış birebir korunur
    std::thread::spawn(crate::host::run);
    // UI async işleri için küçük tokio runtime
    let runtime = tokio::runtime::Runtime::new().expect("ui runtime");
    let handle = runtime.handle().clone();
    std::thread::spawn(move || {
        runtime.block_on(std::future::pending::<()>());
    });

    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_inner_size([900.0, 620.0])
            .with_min_inner_size([720.0, 480.0])
            .with_title("Riflo"),
        ..Default::default()
    };
    let _ = eframe::run_native(
        "Riflo",
        options,
        Box::new(move |_cc| Ok(Box::new(RifloApp::new(handle.clone())))),
    );
}
