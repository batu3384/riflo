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
enum Tab {
    Devices,
    Sessions,
    Files,
    ThisPc,
    Settings,
}

pub struct RifloApp {
    tab: Tab,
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
            tab: Tab::Devices,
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

    fn draw_devices(&mut self, ui: &mut egui::Ui) {
        ui.heading(s("Cihazlar"));
        ui.separator();
        let mut connect_peer = None;
        let mut entries: Vec<&DeviceEntry> = self.devices.values().collect();
        entries.sort_by_key(|e| e.name.clone());
        if entries.is_empty() {
            ui.label(s("Ağda cihaz aranıyor…"));
        }
        egui::ScrollArea::vertical().show(ui, |ui| {
            for device in entries {
                ui.group(|ui| {
                    ui.horizontal(|ui| {
                        let dot = if device.online { "●" } else { "○" };
                        let color = if device.online {
                            egui::Color32::from_rgb(80, 200, 120)
                        } else {
                            egui::Color32::GRAY
                        };
                        ui.colored_label(color, dot);
                        ui.vertical(|ui| {
                            ui.strong(if device.name.is_empty() {
                                s("İsimsiz cihaz")
                            } else {
                                device.name.clone()
                            });
                            let mut meta = Vec::new();
                            if !device.platform.is_empty() {
                                meta.push(device.platform.clone());
                            }
                            if device.trusted {
                                meta.push(s("Eşleşmiş"));
                            }
                            meta.push(device.peer_id.chars().take(8).collect());
                            ui.small(meta.join(" · "));
                        });
                        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                            if ui.button(s("Bağlan")).clicked() {
                                connect_peer = Some(device.peer_id.clone());
                            }
                        });
                    });
                });
            }
        });
        ui.separator();
        // eşleştirme bölümü
        ui.collapsing(s("Yeni cihaz eşleştir"), |ui| {
            ui.horizontal(|ui| {
                ui.label("PIN:");
                ui.add(egui::TextEdit::singleline(&mut self.pair_pin).desired_width(80.0));
                ui.label(s("Peer id (opsiyonel):"));
                ui.add(egui::TextEdit::singleline(&mut self.pair_peer).desired_width(200.0));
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
            });
            if !self.pair_status.is_empty() {
                ui.small(self.pair_status.clone());
            }
        });
        // bu cihazın QR'ı
        ui.collapsing(s("Bu PC'yi eşleştir (QR)"), |ui| {
            if ui.button(s("Kod üret")).clicked() {
                if let Some(state) = crate::host::HOST_STATE.get() {
                    let pin = state.pairing.arm(120).unwrap_or_else(|_| "------".into());
                    let ip = lan_ipv4().unwrap_or_else(|| "0.0.0.0".into());
                    let payload = format!(
                        "riflo://pair?v=1&id={}&pin={}&ip={}&port={}",
                        state.self_peer_id, pin, ip, state.self_udp_port
                    );
                    self.qr_payload = Some((pin, payload));
                }
            }
            if let Some((pin, payload)) = &self.qr_payload {
                ui.horizontal(|ui| {
                    ui.strong(pin);
                    ui.label(s("— 2 dakika geçerli"));
                });
                draw_qr(ui, payload);
            }
        });
        if let Some(peer) = connect_peer {
            self.connect_to(peer);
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

    fn draw_this_pc(&mut self, ui: &mut egui::Ui) {
        ui.heading(s("Bu PC"));
        ui.separator();
        let Some(state) = crate::host::HOST_STATE.get() else {
            ui.label(s("Daemon henüz hazır değil"));
            return;
        };
        let count = state.active_session_count();
        if count == 0 {
            ui.label(s("Kontrol eden yok"));
        } else {
            ui.colored_label(
                egui::Color32::from_rgb(220, 160, 60),
                crate::l10n::f("⚠ {count} cihaz bu PC'yi kontrol ediyor", count),
            );
            if ui.button(s("Tüm bağlantıları kes")).clicked() {
                state.terminate_all_sessions();
            }
        }
        ui.separator();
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
    }

    fn draw_settings(&mut self, ui: &mut egui::Ui) {
        ui.heading(s("Ayarlar"));
        ui.separator();
        ui.horizontal(|ui| {
            ui.label(s("Dil:"));
            let mut en = crate::l10n::is_en();
            if ui.radio_value(&mut en, false, "Türkçe").clicked() {
                crate::l10n::persist(0);
            }
            if ui.radio_value(&mut en, true, "English").clicked() {
                crate::l10n::persist(1);
            }
        });
        let mut autostart = crate::autostart::is_enabled();
        if ui.checkbox(&mut autostart, s("Windows ile başlat")).changed() {
            crate::autostart::set_enabled(autostart);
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
        egui::TopBottomPanel::top("tabs").show(ctx, |ui| {
            ui.horizontal(|ui| {
                for (tab, label) in [
                    (Tab::Devices, "Cihazlar"),
                    (Tab::Sessions, "Oturumlar"),
                    (Tab::Files, "Dosyalar"),
                    (Tab::ThisPc, "Bu PC"),
                    (Tab::Settings, "Ayarlar"),
                ] {
                    ui.selectable_value(&mut self.tab, tab, s(label));
                }
            });
        });
        egui::CentralPanel::default().show(ctx, |ui| match self.tab {
            Tab::Devices => self.draw_devices(ui),
            Tab::Sessions => self.draw_sessions(ui),
            Tab::Files => self.draw_files(ui),
            Tab::ThisPc => self.draw_this_pc(ui),
            Tab::Settings => self.draw_settings(ui),
        });
        ctx.request_repaint_after(std::time::Duration::from_secs(1));
    }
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
