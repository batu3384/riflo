//! Ana pencere — macOS Riflo uygulamasının birebir Windows karşılığı.
//! Yapı, ölçüler, renkler ve metinler apps/apple altındaki SwiftUI kaynağından
//! kopyalanmıştır: sol sidebar (Cihazlar / Bu PC / Ayarlar), içerikte mesh
//! gradyan zemin, cam kartlar, cihaz önizlemeli kart grid'i.
//! Host daemon arka planda aynen çalışır (tray dahil).

#![cfg(windows)]

use std::collections::HashMap;
use std::sync::mpsc as std_mpsc;
use std::sync::Arc;

use eframe::egui;
use riflo_crypto::TrustedPeers;
use riflo_net::{ClientSession, DiscoveredPeer, PeerId};

use crate::l10n::s;

// ==================== tasarım token'ları (Theme.swift birebir) ====================

pub const ACCENT: egui::Color32 = egui::Color32::from_rgb(46, 168, 255);   // 0.18,0.66,1.0
pub const CYAN: egui::Color32 = egui::Color32::from_rgb(64, 219, 242);     // 0.25,0.86,0.95
pub const ONLINE: egui::Color32 = egui::Color32::from_rgb(61, 219, 133);   // 0.24,0.86,0.52
pub const WARNING: egui::Color32 = egui::Color32::from_rgb(255, 178, 64);  // 1.0,0.70,0.25
pub const DANGER: egui::Color32 = egui::Color32::from_rgb(255, 92, 92);    // 1.0,0.36,0.36
pub const CARD_RADIUS: f32 = 22.0;
pub const SIDEBAR_BG: egui::Color32 = egui::Color32::from_rgb(18, 23, 31); // 0.07,0.09,0.12
pub fn secondary() -> egui::Color32 { egui::Color32::from_rgba_unmultiplied(255, 255, 255, 153) }
pub fn tertiary() -> egui::Color32 { egui::Color32::from_rgba_unmultiplied(255, 255, 255, 97) }

fn white_alpha(a: u8) -> egui::Color32 { egui::Color32::from_white_alpha(a) }

/// Riflo.hue(for:) birebir — kimlik unicode skalerleriyle aynı hash.
fn device_hue(id: &str) -> f32 {
    let sum = id.chars().fold(0u32, |acc, c| {
        (acc.wrapping_mul(31).wrapping_add(c as u32)) & 0xFFFF
    });
    0.50 + (sum % 1000) as f32 / 1000.0 * 0.32
}

fn hsb(h: f32, sat: f32, bri: f32) -> egui::Color32 {
    let i = (h * 6.0).floor();
    let f = h * 6.0 - i;
    let (p, q, t) = (bri * (1.0 - sat), bri * (1.0 - f * sat), bri * (1.0 - (1.0 - f) * sat));
    let (r, g, b) = match (i as i32).rem_euclid(6) {
        0 => (bri, t, p),
        1 => (q, bri, p),
        2 => (p, bri, t),
        3 => (p, q, bri),
        4 => (t, p, bri),
        _ => (bri, p, q),
    };
    egui::Color32::from_rgb((r * 255.0) as u8, (g * 255.0) as u8, (b * 255.0) as u8)
}

/// Cam yüzey rengi — glassEffect(.regular) koyu zeminde ≈ beyaz %9-13.
/// Metni piksel genişliğine göre kırp — sığmıyorsa "…" ile bitir (macOS truncation).
fn ellipsize(p: &egui::Painter, text: &str, font: egui::FontId, max_w: f32) -> String {
    if p.layout_no_wrap(text.to_string(), font.clone(), egui::Color32::WHITE).size().x <= max_w {
        return text.to_string();
    }
    let total = text.chars().count();
    let (mut lo, mut hi) = (0usize, total);
    while lo < hi {
        let mid = (lo + hi + 1) / 2;
        let cand: String = text.chars().take(mid).collect();
        let w = p.layout_no_wrap(format!("{cand}\u{2026}"), font.clone(), egui::Color32::WHITE).size().x;
        if w <= max_w { lo = mid; } else { hi = mid - 1; }
    }
    format!("{}\u{2026}", text.chars().take(lo).collect::<String>())
}

fn glass_fill() -> egui::Color32 { white_alpha(20) }
fn glass_fill_strong() -> egui::Color32 { white_alpha(30) }

fn lerp_color(a: egui::Color32, b: egui::Color32, t: f32) -> egui::Color32 {
    let l = |x: u8, y: u8| (x as f32 + (y as f32 - x as f32) * t) as u8;
    egui::Color32::from_rgba_unmultiplied(l(a.r(), b.r()), l(a.g(), b.g()), l(a.b(), b.b()), l(a.a(), b.a()))
}

// ==================== fontlar ====================

/// Global egui stili — widget'ların default görünümünü Riflo estetiğine çeker.
/// TextEdit, radio, butonlar buradan beslenir.
fn configure_style(ctx: &egui::Context) {
    ctx.style_mut(|style| {
        use egui::{CornerRadius, Stroke};
        // etkileşim renkleri — accent seçim/hover
        style.visuals.selection.bg_fill = ACCENT;
        style.visuals.selection.stroke = Stroke::new(1.0, egui::Color32::WHITE);
        style.visuals.hyperlink_color = ACCENT;
        // widget köşeleri — macOS sürekli köşe eğrilerine yakın yumuşaklık
        style.visuals.widgets.noninteractive.corner_radius = CornerRadius::same(8);
        style.visuals.widgets.inactive.corner_radius = CornerRadius::same(8);
        style.visuals.widgets.hovered.corner_radius = CornerRadius::same(8);
        style.visuals.widgets.active.corner_radius = CornerRadius::same(8);
        style.visuals.widgets.open.corner_radius = CornerRadius::same(8);
        // input alanları — cam yüzeyle uyumlu koyu zemin
        style.visuals.widgets.inactive.bg_fill = egui::Color32::from_white_alpha(16);
        style.visuals.widgets.inactive.weak_bg_fill = egui::Color32::from_white_alpha(16);
        style.visuals.widgets.hovered.bg_fill = egui::Color32::from_white_alpha(24);
        style.visuals.widgets.hovered.weak_bg_fill = egui::Color32::from_white_alpha(24);
        style.visuals.widgets.active.bg_fill = egui::Color32::from_white_alpha(30);
        style.visuals.widgets.active.weak_bg_fill = egui::Color32::from_white_alpha(30);
        style.visuals.extreme_bg_color = egui::Color32::from_black_alpha(80);
        // metin imleci ve odak
        style.visuals.text_cursor.stroke = Stroke::new(2.0, ACCENT);
        style.visuals.widgets.hovered.bg_stroke = Stroke::new(1.0, white_alpha(60));
        style.visuals.widgets.inactive.bg_stroke = Stroke::new(1.0, white_alpha(24));
        // spacing — macOS ferahlığı
        style.spacing.item_spacing = egui::vec2(8.0, 6.0);
        style.spacing.text_edit_width = 200.0;
    });
}

fn install_fonts(ctx: &egui::Context) {
    // Inter — SF Pro'nun özgür karşılığı (SIL OFL). Gömülü: sistem fontuna
    // bağımlılık yok, her makinede birebir aynı tipografi.
    let mut fonts = egui::FontDefinitions::default();
    fonts.font_data.insert(
        "inter".into(),
        Arc::new(egui::FontData::from_static(include_bytes!("../assets/Inter-Regular.ttf"))),
    );
    fonts.font_data.insert(
        "inter-medium".into(),
        Arc::new(egui::FontData::from_static(include_bytes!("../assets/Inter-Medium.ttf"))),
    );
    fonts.font_data.insert(
        "inter-semibold".into(),
        Arc::new(egui::FontData::from_static(include_bytes!("../assets/Inter-SemiBold.ttf"))),
    );
    fonts.font_data.insert(
        "inter-bold".into(),
        Arc::new(egui::FontData::from_static(include_bytes!("../assets/Inter-Bold.ttf"))),
    );
    // fallback zincirleri — aileler her zaman egui default'a düşer, panic imkansız
    let defaults = fonts.families[&egui::FontFamily::Proportional].clone();
    let mut chain = |head: &[&str]| -> Vec<String> {
        let mut v: Vec<String> = head.iter().map(|x| x.to_string()).collect();
        v.extend(defaults.iter().cloned());
        v
    };
    fonts.families.insert(egui::FontFamily::Proportional, chain(&["inter"]));
    fonts.families.insert(egui::FontFamily::Name("medium".into()), chain(&["inter-medium", "inter"]));
    fonts.families.insert(egui::FontFamily::Name("semibold".into()), chain(&["inter-semibold", "inter-medium", "inter"]));
    fonts.families.insert(egui::FontFamily::Name("bold".into()), chain(&["inter-bold", "inter-semibold", "inter"]));
    ctx.set_fonts(fonts);
}

fn bold(size: f32) -> egui::FontId { egui::FontId::new(size, egui::FontFamily::Name("bold".into())) }
fn semi(size: f32) -> egui::FontId { egui::FontId::new(size, egui::FontFamily::Name("semibold".into())) }
fn med(size: f32) -> egui::FontId { egui::FontId::new(size, egui::FontFamily::Name("medium".into())) }
fn text(size: f32) -> egui::FontId { egui::FontId::proportional(size) }

// ==================== vektör ikonlar (SF Symbol karşılıkları) ====================

// ---------- lucide ikon sistemi ----------
// Lucide (ISC) stroke ikonları — SF Symbol estetiğinin özgür karşılığı.
// Beyaz rasterize edilmiş PNG'ler gömülü; çizerken tint uygulanır.
mod licons {
    use eframe::egui;
    use std::collections::HashMap;
    use std::sync::{Mutex, OnceLock};

    static PNGS: &[(&str, &[u8])] = &[
        ("monitor", include_bytes!("../assets/icons/monitor.png")),
        ("laptop", include_bytes!("../assets/icons/laptop.png")),
        ("smartphone", include_bytes!("../assets/icons/smartphone.png")),
        ("settings", include_bytes!("../assets/icons/settings.png")),
        ("globe", include_bytes!("../assets/icons/globe.png")),
        ("chevron-right", include_bytes!("../assets/icons/chevron-right.png")),
        ("radar", include_bytes!("../assets/icons/radar.png")),
        ("qr-code", include_bytes!("../assets/icons/qr-code.png")),
        ("copy", include_bytes!("../assets/icons/copy.png")),
        ("folder", include_bytes!("../assets/icons/folder.png")),
        ("x", include_bytes!("../assets/icons/x.png")),
        ("layout-grid", include_bytes!("../assets/icons/layout-grid.png")),
        ("play", include_bytes!("../assets/icons/play.png")),
        ("circle-plus", include_bytes!("../assets/icons/circle-plus.png")),
    ];

    fn decode(bytes: &[u8]) -> egui::ColorImage {
        let decoder = png::Decoder::new(bytes);
        let mut reader = decoder.read_info().expect("png decode");
        let mut buf = vec![0u8; reader.output_buffer_size()];
        let info = reader.next_frame(&mut buf).expect("png frame");
        egui::ColorImage::from_rgba_unmultiplied(
            [info.width as usize, info.height as usize],
            &buf[..info.buffer_size()],
        )
    }

    fn texture(ctx: &egui::Context, name: &str) -> Option<egui::TextureId> {
        // TextureHandle reference-counted — drop edilirse doku manager'dan silinir.
        // Bu yüzden handle'ın kendisi cache'te tutulur, yalnızca id değil.
        static CACHE: OnceLock<Mutex<HashMap<String, egui::TextureHandle>>> = OnceLock::new();
        let cache = CACHE.get_or_init(|| Mutex::new(HashMap::new()));
        let mut cache = cache.lock().ok()?;
        if let Some(handle) = cache.get(name) {
            return Some(handle.id());
        }
        let bytes = PNGS.iter().find(|(n, _)| *n == name)?.1;
        let img = decode(bytes);
        let tex = ctx.load_texture(format!("licon-{name}"), img, egui::TextureOptions::LINEAR);
        let id = tex.id();
        cache.insert(name.to_string(), tex);
        Some(id)
    }

    /// İkonu merkezde `size` logical px kareye tint rengiyle çizer.
    pub fn paint(painter: &egui::Painter, name: &str, center: egui::Pos2, size: f32, tint: egui::Color32) {
        let Some(id) = texture(painter.ctx(), name) else { return };
        let rect = egui::Rect::from_center_size(center, egui::vec2(size, size));
        painter.image(id, rect, egui::Rect::from_min_max(egui::pos2(0.0, 0.0), egui::pos2(1.0, 1.0)), tint);
    }

    /// creation callback'te tüm ikonları önceden yükle — paint sırasında
    /// load_texture egui'de güvenilir çalışmıyor (doku GPU'ya çıkmıyor)
    pub fn preload(ctx: &egui::Context) {
        for (name, _) in PNGS {
            let _ = texture(ctx, name);
        }
    }

    /// platform adına göre ikon adı
    pub fn for_platform(platform: &str) -> &'static str {
        match platform {
            "ios" => "smartphone",
            "macos" => "laptop",
            _ => "monitor",
        }
    }
}

mod icon {
    use eframe::egui;

    fn stroke(color: egui::Color32, width: f32) -> egui::Stroke {
        egui::Stroke::new(width, color)
    }

    /// masaüstü monitör — windows/mac masaüstü cihazlar
    pub fn monitor(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32, w: f32) {
        let (w2, h2) = (r * 0.95, r * 0.66);
        let rect = egui::Rect::from_center_size(c - egui::vec2(0.0, r * 0.12), egui::vec2(w2 * 2.0, h2 * 2.0));
        p.rect_stroke(rect, r * 0.18, stroke(color, w), egui::StrokeKind::Inside);
        // ayak
        let base_y = rect.max.y;
        p.line_segment([egui::pos2(c.x, base_y), egui::pos2(c.x, base_y + r * 0.3)], stroke(color, w));
        p.line_segment([
            egui::pos2(c.x - r * 0.42, base_y + r * 0.46),
            egui::pos2(c.x + r * 0.42, base_y + r * 0.46),
        ], stroke(color, w));
    }

    /// laptop — mac taşınabilir
    pub fn laptop(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32, w: f32) {
        let rect = egui::Rect::from_center_size(c - egui::vec2(0.0, r * 0.22), egui::vec2(r * 1.5, r * 0.95));
        p.rect_stroke(rect, r * 0.14, stroke(color, w), egui::StrokeKind::Inside);
        let y = rect.max.y + r * 0.22;
        p.line_segment([egui::pos2(c.x - r * 1.05, y), egui::pos2(c.x + r * 1.05, y)], stroke(color, w));
    }

    /// telefon
    pub fn phone(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32, w: f32) {
        let rect = egui::Rect::from_center_size(c, egui::vec2(r * 1.0, r * 1.9));
        p.rect_stroke(rect, r * 0.24, stroke(color, w), egui::StrokeKind::Inside);
        p.line_segment([
            egui::pos2(c.x - r * 0.2, rect.max.y - r * 0.3),
            egui::pos2(c.x + r * 0.2, rect.max.y - r * 0.3),
        ], stroke(color, w));
    }

    /// dişli — basitleştirilmiş: daire + 8 diş
    pub fn gear(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32, w: f32) {
        p.circle_stroke(c, r * 0.62, stroke(color, w));
        p.circle_stroke(c, r * 0.24, stroke(color, w));
        for i in 0..8 {
            let a = i as f32 * std::f32::consts::TAU / 8.0;
            let (dx, dy) = (a.cos(), a.sin());
            p.line_segment([
                c + egui::vec2(dx * r * 0.62, dy * r * 0.62),
                c + egui::vec2(dx * r * 0.88, dy * r * 0.88),
            ], stroke(color, w));
        }
    }

    /// rectangle.on.rectangle — cihazlar nav simgesi: iki üst üste kare
    pub fn devices(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32, w: f32) {
        let back = egui::Rect::from_center_size(c + egui::vec2(r * 0.22, -r * 0.22), egui::vec2(r * 1.15, r * 1.15));
        let front = egui::Rect::from_center_size(c - egui::vec2(r * 0.22, -r * -0.22), egui::vec2(r * 1.15, r * 1.15));
        p.rect_stroke(back, r * 0.2, stroke(color, w), egui::StrokeKind::Inside);
        // ön kare dolu zeminle — arkadakiyle bütünleşmesin
        p.rect_filled(front, r * 0.2, egui::Color32::from_rgb(18, 23, 31));
        p.rect_stroke(front, r * 0.2, stroke(color, w), egui::StrokeKind::Inside);
    }

    /// pc/macmini — yatay kule bloğu
    pub fn macmini(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32, w: f32) {
        let rect = egui::Rect::from_center_size(c, egui::vec2(r * 1.7, r * 0.85));
        p.rect_stroke(rect, r * 0.18, stroke(color, w), egui::StrokeKind::Inside);
        p.circle_filled(c + egui::vec2(r * 0.55, 0.0), r * 0.08, color);
        p.line_segment([
            egui::pos2(rect.min.x + r * 0.2, c.y),
            egui::pos2(rect.min.x + r * 0.5, c.y),
        ], stroke(color, w));
    }

    pub fn globe(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32, w: f32) {
        p.circle_stroke(c, r * 0.85, stroke(color, w));
        p.add(egui::Shape::ellipse_stroke(c, egui::vec2(r * 0.4, r * 0.85), stroke(color, w)));
        p.line_segment([
            egui::pos2(c.x - r * 0.85, c.y),
            egui::pos2(c.x + r * 0.85, c.y),
        ], stroke(color, w));
    }

    pub fn chevron_right(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32, w: f32) {
        p.line_segment([
            egui::pos2(c.x - r * 0.3, c.y - r * 0.55),
            egui::pos2(c.x + r * 0.35, c.y),
        ], stroke(color, w));
        p.line_segment([
            egui::pos2(c.x + r * 0.35, c.y),
            egui::pos2(c.x - r * 0.3, c.y + r * 0.55),
        ], stroke(color, w));
    }

    pub fn play(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32) {
        let pts = vec![
            egui::pos2(c.x - r * 0.4, c.y - r * 0.55),
            egui::pos2(c.x + r * 0.55, c.y),
            egui::pos2(c.x - r * 0.4, c.y + r * 0.55),
        ];
        p.add(egui::Shape::convex_polygon(pts, color, egui::Stroke::NONE));
    }

    pub fn ellipsis(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32) {
        for i in -1..=1 {
            p.circle_filled(c + egui::vec2(i as f32 * r * 0.55, 0.0), r * 0.14, color);
        }
    }

    pub fn plus_circle(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32) {
        p.circle_filled(c, r, color);
        let w = r * 0.16;
        let inner = egui::Color32::from_rgb(20, 30, 50);
        p.line_segment([c - egui::vec2(r * 0.45, 0.0), c + egui::vec2(r * 0.45, 0.0)], egui::Stroke::new(w, inner));
        p.line_segment([c - egui::vec2(0.0, r * 0.45), c + egui::vec2(0.0, r * 0.45)], egui::Stroke::new(w, inner));
    }

    /// radar — yayılan halka simgesi (statik kare)
    pub fn radar(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32) {
        p.circle_filled(c, r * 0.24, color);
        p.circle_stroke(c, r * 0.62, egui::Stroke::new(1.2, color.gamma_multiply(0.7)));
        p.circle_stroke(c, r * 0.95, egui::Stroke::new(1.0, color.gamma_multiply(0.35)));
    }

    pub fn doc_on_doc(p: &egui::Painter, c: egui::Pos2, r: f32, color: egui::Color32, w: f32) {
        let back = egui::Rect::from_center_size(c + egui::vec2(r * 0.18, -r * 0.18), egui::vec2(r, r * 1.2));
        let front = egui::Rect::from_center_size(c - egui::vec2(r * 0.18, -r * -0.18), egui::vec2(r, r * 1.2));
        p.rect_stroke(back, r * 0.14, stroke(color, w), egui::StrokeKind::Inside);
        p.rect_filled(front, r * 0.14, egui::Color32::from_rgb(30, 42, 66));
        p.rect_stroke(front, r * 0.14, stroke(color, w), egui::StrokeKind::Inside);
    }

    /// platforma göre cihaz sembolü
    pub fn platform(p: &egui::Painter, platform: &str, c: egui::Pos2, r: f32, color: egui::Color32, w: f32) {
        if platform.contains("ios") || platform.contains("iphone") || platform.contains("ipad") {
            phone(p, c, r, color, w);
        } else if platform.contains("mac") {
            laptop(p, c, r, color, w);
        } else {
            monitor(p, c, r, color, w);
        }
    }
}

// ==================== veri tipleri ====================

pub enum UiEvent {
    PeerFound(DiscoveredPeer),
    PeerLost(String),
    SessionStarted {
        peer: String,
        session: Arc<ClientSession>,
        frame_slot: crate::video_gl::SharedFrameSlot,
        input_tx: tokio::sync::mpsc::UnboundedSender<riflo_protocol::InputMessage>,
    },
    SessionFailed { peer: String, error: String },
    PairResult(Result<(), String>),
    ChatMessage { peer: String, text: String },
    DirListing { peer: String, path: String, entries: Vec<riflo_protocol::file_transfer::DirEntry> },
    DirError { peer: String, error: String },
}

#[derive(Clone)]
struct DeviceEntry {
    peer_id: String,
    name: String,
    platform: String,
    online: bool,
    trusted: bool,
}

struct SessionEntry {
    session: Arc<ClientSession>,
    chat_log: Vec<(bool, String)>,
    chat_draft: String,
    monitor_count: u8,
    frame_slot: crate::video_gl::SharedFrameSlot,
    renderer: Option<Arc<crate::video_gl::Nv12Renderer>>,
    input_tx: tokio::sync::mpsc::UnboundedSender<riflo_protocol::InputMessage>,
}

#[derive(PartialEq, Clone, Copy)]
enum Section {
    Devices,
    ThisPc,
    Settings,
}

#[derive(PartialEq, Clone)]
enum Sheet {
    None,
    /// eşleşme kodu sorulan cihaz (yakında bulunan)
    Pairing(String),
    /// kimlikle uzaktan bağlanma
    ConnectById,
    /// aktif oturum kontrolleri
    SessionControls(String),
    /// uzak dosya gezgini
    Files(String),
}

impl Sheet {
    fn is_none(&self) -> bool {
        matches!(self, Sheet::None)
    }
}

pub struct RifloApp {
    section: Section,
    sheet: Sheet,
    trusted_keys: std::collections::HashSet<String>,
    devices: HashMap<String, DeviceEntry>,
    sessions: HashMap<String, SessionEntry>,
    /// aktif oturum görünümü — Some(peer) ise tam ekran video + overlay
    session_view: Option<String>,
    events_tx: std_mpsc::Sender<UiEvent>,
    events_rx: std_mpsc::Receiver<UiEvent>,
    rt: tokio::runtime::Handle,
    // eşleştirme formu
    pair_pin: String,
    pin_injected: bool,
    pair_status: String,
    // connect-by-id formu
    connect_id: String,
    connect_pin: String,
    connect_status: String,
    // bu PC eşleştirme kodu gösterimi
    pairing_qr: Option<(String, String)>, // (pin, payload)
    // dosya gezgini
    files_path: String,
    files_entries: Vec<riflo_protocol::file_transfer::DirEntry>,
    files_status: String,
    // hover animasyonları: cihaz id → 0..1
    hover_t: HashMap<String, f32>,
    start_time: std::time::Instant,
    lan_only: bool,
    forgetting: Option<String>,
}

// ==================== uygulama ====================

impl RifloApp {
    fn new(rt: tokio::runtime::Handle) -> Self {
        uilog("ui: new() basladi");
        let (tx, rx) = std_mpsc::channel();
        crate::l10n::load();
        uilog("ui: l10n tamam");
        // trusted anahtarlar arka planda yüklenir — keyring/DPAPI S4U
        // oturumunda asılı kalabilir, UI'ın ilk frame'i bloklanamaz
        let trusted_keys = std::collections::HashSet::new();
        {
            let tx_keys = tx.clone();
            std::thread::spawn(move || {
                let trusted = TrustedPeers::persistent("riflo-default-trusted");
                trusted.load().ok();
                if let Ok(records) = trusted.records() {
                    for record in records {
                        let Ok(peer_id) = riflo_net::PeerId::from_bytes(record.public_key.as_bytes()) else {
                            continue;
                        };
                        let mut peer = DiscoveredPeer::remote(peer_id);
                        peer.device_name = Some(record.metadata.name.clone());
                        let _ = tx_keys.send(UiEvent::PeerFound(peer));
                    }
                }
            });
        }
        let app = Self {
            section: Section::Devices,
            sheet: Sheet::None,
            session_view: None,
            trusted_keys,
            devices: HashMap::new(),
            sessions: HashMap::new(),
            events_tx: tx.clone(),
            events_rx: rx,
            rt,
            pair_pin: String::new(),
            pin_injected: false,
            pair_status: String::new(),
            connect_id: String::new(),
            connect_pin: String::new(),
            connect_status: String::new(),
            pairing_qr: None,
            files_path: String::new(),
            files_entries: Vec::new(),
            files_status: String::new(),
            hover_t: HashMap::new(),
            start_time: std::time::Instant::now(),
            lan_only: false,
            forgetting: None,
        };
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
                    // trusted deposundan gelen kayıtlar direct_addrs taşımaz — güvenilir sayılır
                    if peer.direct_addrs.is_empty() {
                        self.trusted_keys.insert(id.clone());
                    }
                    let is_trusted = self.trusted_keys.contains(&id) || peer.direct_addrs.is_empty();
                    let entry = self.devices.entry(id.clone()).or_insert_with(|| DeviceEntry {
                        peer_id: id,
                        name: String::new(),
                        platform: String::new(),
                        online: false,
                        trusted: false,
                    });
                    if let Some(name) = &peer.device_name { entry.name = name.clone(); }
                    if let Some(platform) = &peer.platform { entry.platform = platform.clone(); }
                    if !peer.direct_addrs.is_empty() { entry.online = true; }
                    if is_trusted { entry.trusted = true; }
                }
                UiEvent::PeerLost(name) => {
                    for device in self.devices.values_mut() {
                        if device.name == name { device.online = false; }
                    }
                }
                UiEvent::SessionStarted { peer, session, frame_slot, input_tx } => {
                    let tx = self.events_tx.clone();
                    let peer_for_cb = peer.clone();
                    session.set_chat_callback(Box::new(move |text| {
                        let _ = tx.send(UiEvent::ChatMessage { peer: peer_for_cb.clone(), text });
                    }));
                    let count = crate::client::monitor_count_for(&session);
                    let renderer = Arc::new(crate::video_gl::Nv12Renderer::new(frame_slot.clone()));
                    self.sessions.insert(peer.clone(), SessionEntry {
                        session,
                        chat_log: Vec::new(),
                        chat_draft: String::new(),
                        monitor_count: count,
                        frame_slot,
                        renderer: Some(renderer),
                        input_tx,
                    });
                    // bağlanınca oturum görünümüne geç
                    self.session_view = Some(peer.clone());
                }
                UiEvent::SessionFailed { peer, error } => {
                    self.connect_status = format!("{peer}: {error}");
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
                UiEvent::DirListing { path, entries, .. } => {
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

    /// Eşleşmeyi kaldır — trusted store'dan revoke + oturum varsa kapat + UI state.
    fn revoke_device(&mut self, peer: &str) {
        if let Some(entry) = self.devices.get_mut(peer) {
            entry.trusted = false;
        }
        self.trusted_keys.remove(peer);
        self.sessions.remove(peer);
        // persistent store — arka planda (keyring/DPAPI bloklayabilir)
        let peer_string = peer.to_string();
        std::thread::spawn(move || {
            let trusted = TrustedPeers::persistent("riflo-default-trusted");
            trusted.load().ok();
            if let Ok(peer_id) = peer_string.parse::<riflo_net::PeerId>() {
                if let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(peer_id.as_bytes()) {
                    let _ = trusted.revoke(&key);
                }
            }
        });
    }

    fn connect_to(&mut self, peer_id: &str) {
        uilog(&format!("video: connect_to tetiklendi {peer_id}"));
        let Ok(peer) = peer_id.parse::<PeerId>() else { return };
        let tx = self.events_tx.clone();
        crate::client::connect_shared(peer, tx);
    }

    /// cihaz kartına dokunma — macOS open(_:): eşleşmemişse pairing sheet,
    /// eşleşmişse bağlan; aktif oturum varsa kontrol sheet'i.
    fn open_device(&mut self, id: &str) {
        if self.sessions.contains_key(id) {
            self.sheet = Sheet::SessionControls(id.to_string());
            return;
        }
        let trusted = self.devices.get(id).map(|d| d.trusted).unwrap_or(false);
        if trusted {
            self.connect_to(id);
        } else {
            self.pair_status.clear();
            self.pair_pin.clear();
            self.sheet = Sheet::Pairing(id.to_string());
        }
    }

    fn start_pair(&mut self, peer: String) {
        let pin = self.pair_pin.trim().to_string();
        if pin.len() != 6 {
            self.pair_status = s("6 haneli kod gerekli");
            return;
        }
        let tx = self.events_tx.clone();
        std::thread::spawn(move || {
            let result = crate::client::pair_and_save(Some(&peer), &pin);
            let _ = tx.send(UiEvent::PairResult(result));
        });
        self.pair_status = s("Eşleştiriliyor…");
    }

    fn browse(&self, peer: &str, path: String) {
        let Some(entry) = self.sessions.get(peer) else { return };
        let conn = entry.session.connection().clone();
        let tx = self.events_tx.clone();
        let peer = peer.to_string();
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
}

/// egui Key → USB HID usage id — macOS RemoteInputView'un keyCode eşlemesine denk.
/// Yazılabilir karakterler burada değil, Text event'i unicode olarak iletilir.
fn egui_key_to_hid(key: &egui::Key) -> Option<u32> {
        use egui::Key as K;
        Some(match key {
            K::Enter => 0x28,
            K::Escape => 0x29,
            K::Backspace => 0x2a,
            K::Tab => 0x2b,
            K::Space => 0x2c,
            K::ArrowDown => 0x51,
            K::ArrowLeft => 0x50,
            K::ArrowRight => 0x4f,
            K::ArrowUp => 0x52,
            K::Delete => 0x4c,
            K::Home => 0x4a,
            K::End => 0x4d,
            K::PageUp => 0x4b,
            K::PageDown => 0x4e,
            K::F1 => 0x3a, K::F2 => 0x3b, K::F3 => 0x3c, K::F4 => 0x3d,
            K::F5 => 0x3e, K::F6 => 0x3f, K::F7 => 0x40, K::F8 => 0x41,
            K::F9 => 0x42, K::F10 => 0x43, K::F11 => 0x44, K::F12 => 0x45,
            K::Insert => 0x49,
            _ => return None,
        })
    }
/// Overlay toolbar ikon düğmesi — lucide ikon + hover vurgusu.
fn toolbar_icon_button(ui: &mut egui::Ui, icon: &str, tooltip: String) -> bool {
    let size = egui::vec2(30.0, 30.0);
    let (rect, resp) = ui.allocate_exact_size(size, egui::Sense::click());
    let tint = if resp.hovered() {
        egui::Color32::WHITE
    } else {
        egui::Color32::from_rgb(190, 196, 208)
    };
    if resp.hovered() {
        ui.painter().rect_filled(rect, 7.0, egui::Color32::from_white_alpha(22));
    }
    licons::paint(ui.painter(), icon, rect.center(), 16.0, tint);
    resp.on_hover_text(tooltip).clicked()
}

fn peer_short(peer: &str) -> String {
    if peer.len() > 12 {
        format!("{}…{}", &peer[..6], &peer[peer.len() - 4..])
    } else {
        peer.to_string()
    }
}

fn hex_key(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

// ==================== görsel katman ====================

/// AmbientBackground (Theme.swift) — 3x3 mesh gradyan, yavaş sürüklenme.
/// egui'de mesh yok; ızgarayı küçük dörtgenlerle yaklaşıyoruz.
fn paint_ambient(painter: &egui::Painter, rect: egui::Rect, time: f32) {
    let drift = (time / 9.0).sin() * 0.08;
    let drift2 = (time / 11.0).cos() * 0.08;
    let glow = ((time / 13.0).sin() + 1.0) / 2.0;
    // Theme.swift mesh renkleri birebir
    let c00 = egui::Color32::from_rgb(18, 18, 18);
    let c10 = egui::Color32::from_rgb(
        ((0.04 + 0.05 * glow) * 255.0) as u8,
        ((0.10 + 0.06 * glow) * 255.0) as u8,
        ((0.20 + 0.08 * glow) * 255.0) as u8,
    );
    let c20 = c00;
    let c01 = egui::Color32::from_rgb(10, 26, 41);
    let c11 = egui::Color32::from_rgb(15, 15, 15);
    let c21 = egui::Color32::from_rgb(8, 31, 51);
    let c02 = egui::Color32::from_rgb(13, 13, 13);
    let c12 = egui::Color32::from_rgb(13, 23, 41);
    let c22 = c02;
    let cols = [[c00, c10, c20], [c01, c11, c21], [c02, c12, c22]];
    let px = [
        [0.0, 0.5 + drift, 1.0],
        [0.0, 0.5 + drift2, 1.0],
        [0.0, 0.5 - drift, 1.0],
    ];
    let py = [
        [0.0, 0.0, 0.0],
        [0.5 - drift2, 0.5 + drift, 0.5 + drift2],
        [1.0, 1.0, 1.0],
    ];

    // bilinear kontrol mesh örnekleme — 3x3 kontrol noktasını yoğun ızgaraya
    // yayarak bandingsiz yumuşak gradyan (SwiftUI MeshGradient görünümü)
    let lerp_c = |a: egui::Color32, b: egui::Color32, t: f32| -> egui::Color32 {
        egui::Color32::from_rgb(
            (a.r() as f32 + (b.r() as f32 - a.r() as f32) * t) as u8,
            (a.g() as f32 + (b.g() as f32 - a.g() as f32) * t) as u8,
            (a.b() as f32 + (b.b() as f32 - a.b() as f32) * t) as u8,
        )
    };
    // kontrol noktası rengi — bilinear
    let color_at = |u: f32, v: f32| -> egui::Color32 {
        let gx = (u * 2.0).min(1.999);
        let gy = (v * 2.0).min(1.999);
        let (x0, y0) = (gx.floor() as usize, gy.floor() as usize);
        let (tx, ty) = (gx - x0 as f32, gy - y0 as f32);
        let top = lerp_c(cols[y0][x0], cols[y0][x0 + 1], tx);
        let bot = lerp_c(cols[y0 + 1][x0], cols[y0 + 1][x0 + 1], tx);
        lerp_c(top, bot, ty)
    };
    // kontrol noktası konumu — 3x3 mesh'in bilinear yayılımı
    let pos_at = |u: f32, v: f32| -> egui::Pos2 {
        let gx = (u * 2.0).min(1.999);
        let gy = (v * 2.0).min(1.999);
        let (x0, y0) = (gx.floor() as usize, gy.floor() as usize);
        let (tx, ty) = (gx - x0 as f32, gy - y0 as f32);
        let lp = |a: f32, b: f32, t: f32| a + (b - a) * t;
        let ux = lp(lp(px[y0][x0], px[y0][x0 + 1], tx), lp(px[y0 + 1][x0], px[y0 + 1][x0 + 1], tx), ty);
        let uy = lp(lp(py[y0][x0], py[y0][x0 + 1], tx), lp(py[y0 + 1][x0], py[y0 + 1][x0 + 1], tx), ty);
        egui::pos2(
            rect.min.x + ux.clamp(0.0, 1.0) * rect.width(),
            rect.min.y + uy.clamp(0.0, 1.0) * rect.height(),
        )
    };

    use egui::epaint::{Mesh, Vertex, WHITE_UV};
    let mut mesh = Mesh::default();
    // 12x12 alt örnekleme — vertex renk interpolasyonu ile pürüzsüz
    let n = 12usize;
    let idx = |x: usize, y: usize| -> u32 { (y * (n + 1) + x) as u32 };
    for y in 0..=n {
        for x in 0..=n {
            let u = x as f32 / n as f32;
            let v = y as f32 / n as f32;
            mesh.vertices.push(Vertex {
                pos: pos_at(u, v),
                uv: WHITE_UV,
                color: color_at(u, v),
            });
        }
    }
    for y in 0..n {
        for x in 0..n {
            let (a, b, c, d) = (idx(x, y), idx(x + 1, y), idx(x + 1, y + 1), idx(x, y + 1));
            mesh.add_triangle(a, b, c);
            mesh.add_triangle(a, c, d);
        }
    }
    painter.add(egui::Shape::mesh(mesh));
}

/// cam yüzey — dolgu + üstten hafif parlama + ince kenarlık
/// macOS tarzı yumuşak düşüş gölgesi — katmanlı genişleyen rounded rect'ler.
/// Kartların/hapların altına çizilir; hafif aşağı ofsetli.
/// Riflo.brand — accent→cyan diagonal gradyan (Theme.swift: topLeading→bottomTrailing).
/// Rounded rect'i fan tessellation ile doldurur — köşe taşması yok.
fn paint_brand_gradient(painter: &egui::Painter, rect: egui::Rect, radius: f32) {
    use egui::epaint::{Mesh, Vertex, WHITE_UV};
    let radius = radius.min(rect.width() / 2.0).min(rect.height() / 2.0);
    // gradyan rengi — normalize diagonal koordinat (topLeading→bottomTrailing)
    let color_at = |pos: egui::Pos2| -> egui::Color32 {
        let tx = (pos.x - rect.min.x) / rect.width().max(1.0);
        let ty = (pos.y - rect.min.y) / rect.height().max(1.0);
        let t = ((tx + ty) / 2.0).clamp(0.0, 1.0);
        egui::Color32::from_rgb(
            (ACCENT.r() as f32 + (CYAN.r() as f32 - ACCENT.r() as f32) * t) as u8,
            (ACCENT.g() as f32 + (CYAN.g() as f32 - ACCENT.g() as f32) * t) as u8,
            (ACCENT.b() as f32 + (CYAN.b() as f32 - ACCENT.b() as f32) * t) as u8,
        )
    };
    // çevre noktaları — köşe yayları dahil (saat yönü)
    let mut perimeter: Vec<egui::Pos2> = Vec::new();
    let corners = [
        (egui::pos2(rect.max.x - radius, rect.min.y + radius), -90.0f32, 0.0f32),   // sağ üst
        (egui::pos2(rect.max.x - radius, rect.max.y - radius), 0.0, 90.0),          // sağ alt
        (egui::pos2(rect.min.x + radius, rect.max.y - radius), 90.0, 180.0),        // sol alt
        (egui::pos2(rect.min.x + radius, rect.min.y + radius), 180.0, 270.0),       // sol üst
    ];
    const STEPS: usize = 5;
    for (center, a0, a1) in corners {
        for i in 0..=STEPS {
            let ang = (a0 + (a1 - a0) * i as f32 / STEPS as f32).to_radians();
            perimeter.push(center + egui::vec2(ang.cos() * radius, ang.sin() * radius));
        }
    }
    let mut mesh = Mesh::default();
    let center = rect.center();
    mesh.vertices.push(Vertex { pos: center, uv: WHITE_UV, color: color_at(center) });
    for p in &perimeter {
        mesh.vertices.push(Vertex { pos: *p, uv: WHITE_UV, color: color_at(*p) });
    }
    let n = perimeter.len() as u32;
    for i in 0..n {
        mesh.add_triangle(0, 1 + i, 1 + (i + 1) % n);
    }
    painter.add(egui::Shape::mesh(mesh));
}

fn paint_soft_shadow(painter: &egui::Painter, rect: egui::Rect, radius: f32, blur: f32, alpha: u8) {
    let layers = 5;
    for i in (1..=layers).rev() {
        let t = i as f32 / layers as f32;
        let expand = blur * t;
        let falloff = (1.0 - t * 0.72) * (alpha as f32 / layers as f32) * 1.9;
        let r = rect.expand(expand).translate(egui::vec2(0.0, blur * 0.42));
        painter.rect_filled(r, radius + expand, egui::Color32::from_black_alpha(falloff as u8));
    }
}

fn paint_glass(painter: &egui::Painter, rect: egui::Rect, radius: f32, interactive_hover: bool) {
    let fill = if interactive_hover { glass_fill_strong() } else { glass_fill() };
    painter.rect_filled(rect, radius, fill);
    // macOS glass imzası: üst kenarda ince parlak vurgu, alt kenar hafif koyu
    painter.rect_stroke(rect, radius, egui::Stroke::new(1.0, white_alpha(16)), egui::StrokeKind::Inside);
    let inset = rect.shrink(0.7);
    painter.line_segment(
        [
            egui::pos2(inset.min.x + radius * 0.72, inset.min.y + 0.6),
            egui::pos2(inset.max.x - radius * 0.72, inset.min.y + 0.6),
        ],
        egui::Stroke::new(1.1, white_alpha(if interactive_hover { 46 } else { 30 })),
    );
}

/// durum noktası — StatusDot: nefes alan halo + çekirdek
fn paint_status_dot(painter: &egui::Painter, center: egui::Pos2, online: bool, time: f32) {
    if online {
        let phase = (time % 1.8) / 1.8;
        let halo_r = 7.0 * (0.5 + 0.5 * phase) + 3.5;
        let alpha = ((1.0 - phase) * 110.0) as u8;
        painter.circle_filled(center, halo_r, egui::Color32::from_rgba_unmultiplied(ONLINE.r(), ONLINE.g(), ONLINE.b(), alpha));
    }
    painter.circle_filled(center, 3.5, if online { ONLINE } else { white_alpha(89) });
}

impl RifloApp {
    // ---------- sidebar ----------

    fn draw_sidebar(&mut self, ui: &mut egui::Ui, rect: egui::Rect) {
        let painter = ui.painter();
        // zemin: Color(0.07,0.09,0.12) + accent gradyan tepeden ortaya
        painter.rect_filled(rect, 0.0, SIDEBAR_BG);
        {
            use egui::epaint::{Mesh, Vertex, WHITE_UV};
            let mut mesh = Mesh::default();
            let top = egui::Color32::from_rgba_unmultiplied(ACCENT.r(), ACCENT.g(), ACCENT.b(), 41);
            let mid = egui::pos2(rect.min.x, rect.min.y + rect.height() * 0.5);
            for (pos, color) in [
                (rect.left_top(), top),
                (rect.right_top(), top),
                (egui::pos2(rect.max.x, mid.y), egui::Color32::TRANSPARENT),
                (egui::pos2(rect.min.x, mid.y), egui::Color32::TRANSPARENT),
            ] {
                mesh.vertices.push(Vertex { pos, uv: WHITE_UV, color });
            }
            mesh.add_triangle(0, 1, 2);
            mesh.add_triangle(0, 2, 3);
            painter.add(egui::Shape::mesh(mesh));
        }

        let mut y = rect.min.y + 50.0; // traffic light + toolbar payı
        // marka başlığı — BrandMark 36 + Riflo headline + caption
        let logo_rect = egui::Rect::from_min_size(egui::pos2(rect.min.x + 18.0, y), egui::vec2(36.0, 36.0));
        painter.rect_filled(logo_rect, 10.0, egui::Color32::from_rgb(41, 41, 41)); // white 0.16
        painter.rect_stroke(logo_rect, 10.0, egui::Stroke::new(1.0, white_alpha(31)), egui::StrokeKind::Inside);
        painter.text(
            logo_rect.center(), egui::Align2::CENTER_CENTER, "R",
            bold(22.0), ACCENT,
        );
        painter.text(
            egui::pos2(rect.min.x + 64.0, y + 9.0), egui::Align2::LEFT_CENTER,
            "Riflo", bold(15.0), egui::Color32::WHITE,
        );
        let subtitle = if crate::host::HOST_STATE.get().is_some() { s("Bu PC paylaşımda") } else { s("Uzaktan masaüstü") };
        painter.text(
            egui::pos2(rect.min.x + 64.0, y + 25.0), egui::Align2::LEFT_CENTER,
            subtitle, text(11.0), secondary(),
        );
        y += 36.0 + 22.0;

        // nav öğeleri
        let items = [
            (Section::Devices, s("Cihazlar"), "devices"),
            (Section::ThisPc, s("Bu PC"), "macmini"),
            (Section::Settings, s("Ayarlar"), "gear"),
        ];
        for (section, title, ic) in items {
            let row = egui::Rect::from_min_size(
                egui::pos2(rect.min.x + 10.0, y),
                egui::vec2(rect.width() - 20.0, 44.0),
            );
            let response = ui.interact(row, ui.id().with(("nav", title.clone())), egui::Sense::click());
            let selected = self.section == section;
            if selected {
                painter.rect_filled(row, 12.0, egui::Color32::from_rgba_unmultiplied(ACCENT.r(), ACCENT.g(), ACCENT.b(), 56));
                painter.rect_stroke(row, 12.0, egui::Stroke::new(1.0, egui::Color32::from_rgba_unmultiplied(ACCENT.r(), ACCENT.g(), ACCENT.b(), 216)), egui::StrokeKind::Inside);
            } else if response.hovered() {
                painter.rect_filled(row, 12.0, white_alpha(12));
            }
            let icon_color = if selected { ACCENT } else { secondary() };
            let ic_center = egui::pos2(row.min.x + 10.0 + 11.0, row.center().y);
            let licon_name = match ic {
                "devices" => "layout-grid",
                "macmini" => "monitor",
                _ => "settings",
            };
            licons::paint(painter, licon_name, ic_center, 17.0, icon_color);
            painter.text(
                egui::pos2(row.min.x + 10.0 + 22.0 + 10.0, row.center().y),
                egui::Align2::LEFT_CENTER, title,
                if selected { bold(14.0) } else { text(14.0) },
                if selected { egui::Color32::WHITE } else { white_alpha(199) },
            );
            // Bu PC durum noktası
            if section == Section::ThisPc {
                let (active, running) = crate::host::HOST_STATE.get()
                    .map(|st| (st.active_session_count() > 0, true))
                    .unwrap_or((false, false));
                let color = if active { WARNING } else if running { ONLINE } else { white_alpha(56) };
                painter.circle_filled(egui::pos2(row.max.x - 14.0, row.center().y), 3.5, color);
            }
            if response.clicked() {
                self.section = section;
            }
            y += 48.0;
        }
    }

    // ---------- cihazlar sayfası ----------

    fn draw_devices_page(&mut self, ui: &mut egui::Ui) {
        // merkez panel genisligi — screen_rect sidebar icermez seklinde degil,
        // sidebar paneli ayri oldugundan ekran genisliginden dusulur
        let width = ui.max_rect().width().min(1400.0);
        let mut open_target: Option<String> = None;
        let mut connect_by_id = false;

        egui::ScrollArea::vertical().show(ui, |ui| {
            ui.add_space(26.0);
            ui.horizontal(|ui| {
                ui.vertical(|ui| {
                    // başlık — Cihazlarınız 40 bold rounded
                    ui.label(egui::RichText::new(s("Cihazlarınız")).font(bold(34.0)).color(egui::Color32::WHITE));
                    ui.add_space(2.0);
                    // durum satırı
                    let online = self.devices.values().filter(|d| d.online).count();
                    let paired_count = self.devices.values().filter(|d| d.trusted).count();
                    let summary = if paired_count == 0 {
                        if online > 0 { crate::l10n::f("Yakında {count} cihaz bulundu", online) } else { s("Ağ taranıyor") }
                    } else {
                        format!("{paired_count} {} · {online} {}", s("cihaz"), s("çevrimiçi"))
                    };
                    ui.horizontal(|ui| {
                        let (rect, _) = ui.allocate_exact_size(egui::vec2(14.0, 14.0), egui::Sense::hover());
                        paint_status_dot(ui.painter(), rect.center(), online > 0, self.start_time.elapsed().as_secs_f32());
                        ui.label(egui::RichText::new(summary).font(text(14.0)).color(secondary()));
                    });
                    ui.add_space(18.0);

                    // Başka ağdaki cihaza bağlan — giriş kartı
                    let card_w = ui.available_width();
                    let (rect, response) = ui.allocate_exact_size(egui::vec2(card_w, 64.0), egui::Sense::click());
                    paint_soft_shadow(ui.painter(), rect, 20.0, 10.0, 70);
                    paint_glass(ui.painter(), rect, 20.0, response.hovered());
                    let p = ui.painter();
                    let globe_c = egui::pos2(rect.min.x + 12.0 + 20.0, rect.center().y);
                    p.circle_filled(globe_c, 20.0, white_alpha(18));
                    licons::paint(p, "globe", globe_c, 20.0, ACCENT);
                    let row_text_x = rect.min.x + 12.0 + 40.0 + 12.0;
                    let row_max_w = rect.max.x - 22.0 - 14.0 - row_text_x;
                    p.text(
                        egui::pos2(row_text_x, rect.center().y - 10.0),
                        egui::Align2::LEFT_CENTER, ellipsize(p, &s("Başka ağdaki cihaza bağlan"), bold(14.5), row_max_w),
                        bold(14.5), egui::Color32::WHITE,
                    );
                    p.text(
                        egui::pos2(row_text_x, rect.center().y + 10.0),
                        egui::Align2::LEFT_CENTER,
                        ellipsize(p, &s("Evden uzaktayken veya hücresel veride — QR ya da kimlikle, uçtan uca şifreli"), text(11.5), row_max_w),
                        text(11.5), secondary(),
                    );
                    licons::paint(p, "chevron-right", egui::pos2(rect.max.x - 22.0, rect.center().y), 18.0, tertiary());
                    if response.clicked() { connect_by_id = true; }
                    ui.add_space(22.0);

                    // yakında bulunanlar
                    let nearby: Vec<DeviceEntry> = self.devices.values()
                        .filter(|d| d.online && !d.trusted)
                        .cloned().collect();
                    if !nearby.is_empty() {
                        ui.horizontal(|ui| {
                            let (r, _) = ui.allocate_exact_size(egui::vec2(18.0, 18.0), egui::Sense::hover());
                            licons::paint(ui.painter(), "radar", r.center(), 18.0, CYAN);
                            ui.label(egui::RichText::new(s("Yakında bulundu")).font(bold(17.0)).color(egui::Color32::WHITE));
                            ui.label(egui::RichText::new(s("Eşleşmek için dokunun")).font(text(13.0)).color(secondary()));
                        });
                        ui.add_space(6.0);
                        let pill_w = 250.0f32;
                        let avail = ui.available_width();
                        let cols = ((avail + 14.0) / (pill_w + 14.0)).floor().max(1.0) as usize;
                        egui::Grid::new(egui::Id::new("nearby_grid"))
                            .num_columns(cols)
                            .spacing([6.0, 8.0])
                            .show(ui, |ui| {
                                for (idx, device) in nearby.iter().enumerate() {
                                    if draw_nearby_pill(ui, device) {
                                        open_target = Some(device.peer_id.clone());
                                    }
                                    if (idx + 1) % cols == 0 {
                                        ui.end_row();
                                    }
                                }
                            });
                        ui.add_space(12.0);
                    }

                    // kayıtlı cihazlar — kart grid'i
                    let paired: Vec<DeviceEntry> = self.devices.values()
                        .filter(|d| d.trusted)
                        .cloned().collect();
                    if !paired.is_empty() {
                        ui.label(egui::RichText::new(s("Kayıtlı cihazlar")).font(bold(17.0)).color(egui::Color32::WHITE));
                        ui.add_space(8.0);
                        let avail = ui.available_width();
                        let card_w = 270.0f32;
                        let cols = ((avail + 22.0) / (card_w + 22.0)).floor().max(1.0) as usize;
                        let actual_w = ((avail - (cols as f32 - 1.0) * 22.0) / cols as f32).min(380.0);
                        let mut i = 0usize;
                        while i < paired.len() {
                            ui.horizontal(|ui| {
                                for _ in 0..cols {
                                    if i >= paired.len() { break; }
                                    let device = &paired[i];
                                    let active = self.sessions.contains_key(&device.peer_id);
                                    let t = self.hover_t.get(&device.peer_id).copied().unwrap_or(0.0);
                                    let (clicked, new_t) = draw_device_card(ui, device, active, t);
                                    self.hover_t.insert(device.peer_id.clone(), new_t);
                                    if clicked {
                                        open_target = Some(device.peer_id.clone());
                                    }
                                    i += 1;
                                    ui.add_space(22.0 - 10.0);
                                }
                            });
                            ui.add_space(12.0);
                        }
                        let _ = actual_w;
                    } else if nearby.is_empty() {
                        // empty state — radar halkaları
                        ui.add_space(60.0);
                        ui.vertical_centered(|ui| {
                            let (rect, _) = ui.allocate_exact_size(egui::vec2(220.0, 220.0), egui::Sense::hover());
                            let c = rect.center();
                            let pp = ui.painter();
                            for idx in 0..3 {
                                let r = (45.0 + idx as f32 * 27.0) * 1.0;
                                let alpha = (0.5 - idx as f32 * 0.14) * 255.0;
                                pp.circle_stroke(c, r, egui::Stroke::new(1.5, egui::Color32::from_rgba_unmultiplied(ACCENT.r(), ACCENT.g(), ACCENT.b(), alpha as u8)));
                            }
                            pp.circle_filled(c, 5.0, CYAN);
                            ui.add_space(14.0);
                            ui.label(egui::RichText::new(s("Yakında cihaz aranıyor")).font(bold(17.0)));
                            ui.label(egui::RichText::new(s("Aynı ağda Riflo açık olan cihazlar burada belirir")).font(text(13.0)).color(secondary()));
                        });
                    }
                });
            });
        });

        if connect_by_id {
            self.sheet = Sheet::ConnectById;
        }
        if let Some(id) = open_target {
            self.open_device(&id);
        }
    }

}

// ==================== cihaz bileşenleri ====================

/// NearbyPill — eşleşmemiş yakın cihaz kapsülü (LibraryView.swift birebir).
fn draw_nearby_pill(ui: &mut egui::Ui, device: &DeviceEntry) -> bool {
    let height = 58.0;
    let width = 250.0;
    let (rect, response) = ui.allocate_exact_size(egui::vec2(width, height), egui::Sense::click());
    let p = ui.painter();
    let radius = height / 2.0;
    paint_soft_shadow(p, rect, radius, 9.0, 70);
    p.rect_filled(rect, radius, if response.hovered() { glass_fill_strong() } else { glass_fill() });
    p.rect_stroke(rect, radius, egui::Stroke::new(1.0, white_alpha(16)), egui::StrokeKind::Inside);

    // platform simgesi — 42px daire, brand gradyan %25 zemin
    let ic_c = egui::pos2(rect.min.x + 8.0 + 21.0, rect.center().y);
    p.circle_filled(ic_c, 21.0, egui::Color32::from_rgba_unmultiplied(ACCENT.r(), ACCENT.g(), ACCENT.b(), 64));
    licons::paint(p, licons::for_platform(&device.platform), ic_c, 20.0, egui::Color32::WHITE);

    let text_x = rect.min.x + 8.0 + 42.0 + 12.0;
    let name_max_w = rect.max.x - 10.0 - 64.0 - 8.0 - text_x;
    let name = if device.name.is_empty() { s("İsimsiz cihaz") } else { device.name.clone() };
    p.text(
        egui::pos2(text_x, rect.center().y - 9.0),
        egui::Align2::LEFT_CENTER, ellipsize(p, &name, bold(14.0), name_max_w), bold(14.0), egui::Color32::WHITE,
    );
    let platform_label = match device.platform.as_str() {
        pl if pl.contains("windows") => "Windows",
        pl if pl.contains("mac") => "Mac",
        pl if pl.contains("ios") => "iPhone",
        _ => "?",
    };
    p.text(
        egui::pos2(text_x, rect.center().y + 9.0),
        egui::Align2::LEFT_CENTER,
        ellipsize(p, &format!("{platform_label}{}", s(" · yerel ağ")), text(11.0), name_max_w),
        text(11.0), secondary(),
    );

    // Eşleş — brand gradyan kapsül düğme
    let btn = egui::Rect::from_center_size(
        egui::pos2(rect.max.x - 10.0 - 32.0, rect.center().y),
        egui::vec2(60.0, 30.0),
    );
    paint_brand_gradient(p, btn, 15.0);
    p.text(btn.center(), egui::Align2::CENTER_CENTER, s("Eşleş"), bold(13.0), egui::Color32::WHITE);
    response.clicked()
}

/// DeviceCard (LibraryView.swift birebir) — 16:10 önizleme, cam çipler,
/// hover'da play + brand kenarlık. true dönerse tıklandı; ikinci değer yeni hover_t.
fn draw_device_card(ui: &mut egui::Ui, device: &DeviceEntry, active: bool, hover_t: f32) -> (bool, f32) {
    let card_w = 270.0f32;
    let card_h = card_w * 10.0 / 16.0;
    let scale = 1.0 + 0.02 * hover_t;
    let (rect, response) = ui.allocate_exact_size(egui::vec2(card_w, card_h), egui::Sense::click());
    // hover ilerleme — spring yerine yumuşak yaklaşım
    let target = if response.hovered() { 1.0 } else { 0.0 };
    let dt = ui.input(|i| i.stable_dt).min(0.05);
    let new_t = hover_t + (target - hover_t) * (dt * 14.0).min(1.0);
    if (new_t - target).abs() > 0.001 {
        ui.ctx().request_repaint();
    }
    let center = rect.center();
    let scaled = egui::Rect::from_center_size(center, rect.size() * scale);
    let p = ui.painter();
    let dimmed = !device.online;

    // ---- DevicePreview: zemin gradyanı + renkli spot + gölge + cihaz simgesi ----
    paint_soft_shadow(p, scaled, CARD_RADIUS, 14.0, if dimmed { 40 } else { 90 });
    {
        use egui::epaint::{Mesh, Vertex, WHITE_UV};
        let mut mesh = Mesh::default();
        let top = egui::Color32::from_rgb(33, 33, 33);   // white 0.13
        let bottom = egui::Color32::from_rgb(13, 13, 13); // white 0.05
        for (pos, color) in [
            (scaled.left_top(), top),
            (scaled.right_top(), top),
            (scaled.right_bottom(), bottom),
            (scaled.left_bottom(), bottom),
        ] {
            mesh.vertices.push(Vertex { pos, uv: WHITE_UV, color });
        }
        mesh.add_triangle(0, 1, 2);
        mesh.add_triangle(0, 2, 3);
        p.add(egui::Shape::mesh(mesh));
    }
    // spot ışık — cihaz hue'sunda radyal, merkez (0.5, 0.42)
    let hue = device_hue(&device.peer_id);
    let bri = if device.online { 0.55 } else { 0.28 };
    let spot = hsb(hue, 0.55, bri);
    let spot_center = egui::pos2(
        scaled.min.x + scaled.width() * 0.5,
        scaled.min.y + scaled.height() * 0.42,
    );
    let side = scaled.width().min(scaled.height());
    // radyal gradyan yaklaşımı — içten dışa sönümlenen daireler
    {
        // mesh fan — gerçek yumuşak radial glow: merkez vertex renkli, çevre
        // vertexler transparan. konsantrik daire yaklaşımı sert halka üretiyordu.
        use egui::epaint::{Mesh, Vertex, WHITE_UV};
        let mut mesh = Mesh::default();
        let r = side * 0.75;
        let center_color = egui::Color32::from_rgba_unmultiplied(spot.r(), spot.g(), spot.b(), 150);
        let edge_color = egui::Color32::from_rgba_unmultiplied(spot.r(), spot.g(), spot.b(), 0);
        mesh.vertices.push(Vertex { pos: spot_center, uv: WHITE_UV, color: center_color });
        let segments = 32;
        for i in 0..=segments {
            let angle = (i as f32 / segments as f32) * std::f32::consts::TAU;
            let pos = spot_center + egui::vec2(angle.cos() * r, angle.sin() * r);
            mesh.vertices.push(Vertex { pos, uv: WHITE_UV, color: edge_color });
        }
        for i in 1..=segments {
            mesh.add_triangle(0, i as u32, (i + 1) as u32);
        }
        // kart sınırına clip — glow taşmasın
        let clip = p.clip_rect().intersect(scaled);
        p.with_clip_rect(clip).add(egui::Shape::mesh(mesh));
    }
    // zemin gölgesi — elips
    let shadow_c = spot_center + egui::vec2(0.0, side * 0.27);
    p.add(egui::Shape::ellipse_filled(shadow_c, egui::vec2(side * 0.31, side * 0.035), egui::Color32::from_black_alpha(140)));
    // cihaz simgesi — ultralight beyaz
    let glyph_c = spot_center - egui::vec2(0.0, side * 0.02);
    let glyph_alpha = if dimmed { 110 } else { 235 };
    licons::paint(p, licons::for_platform(&device.platform), glyph_c, side * 0.42, egui::Color32::from_white_alpha(glyph_alpha));

    // ---- alt karartma: clear → black 0.15 → black 0.78 ----
    {
        use egui::epaint::{Mesh, Vertex, WHITE_UV};
        let mut mesh = Mesh::default();
        let mid_y = scaled.min.y + scaled.height() * 0.5;
        let clear = egui::Color32::TRANSPARENT;
        let faint = egui::Color32::from_black_alpha(38);
        let dark = egui::Color32::from_black_alpha(199);
        let mut v = |pos: egui::Pos2, color: egui::Color32| {
            mesh.vertices.push(Vertex { pos, uv: WHITE_UV, color });
            (mesh.vertices.len() - 1) as u32
        };
        let a = v(egui::pos2(scaled.min.x, mid_y), clear);
        let b = v(egui::pos2(scaled.max.x, mid_y), clear);
        let c2 = v(egui::pos2(scaled.max.x, scaled.min.y + scaled.height() * 0.75), faint);
        let d = v(egui::pos2(scaled.min.x, scaled.min.y + scaled.height() * 0.75), faint);
        let e = v(scaled.right_bottom(), dark);
        let f = v(scaled.left_bottom(), dark);
        mesh.add_triangle(a, b, c2);
        mesh.add_triangle(a, c2, d);
        mesh.add_triangle(d, c2, e);
        mesh.add_triangle(d, e, f);
        p.add(egui::Shape::mesh(mesh));
    }

    // ---- üst sıra: platform cam dairesi + durum çipi ----
    let badge_c = scaled.min + egui::vec2(14.0 + 16.0, 14.0 + 16.0);
    p.circle_filled(badge_c, 16.0, glass_fill_strong());
    p.circle_stroke(badge_c, 16.0, egui::Stroke::new(1.0, white_alpha(20)));
    licons::paint(p, licons::for_platform(&device.platform), badge_c, 15.0, egui::Color32::WHITE);

    if active || device.online {
        let (label, tint, sym) = if active { (s("Etkin"), ACCENT, true) } else { (s("Çevrimiçi"), ONLINE, false) };
        let chip_w = 76.0;
        let chip = egui::Rect::from_min_size(
            egui::pos2(scaled.max.x - 14.0 - chip_w, scaled.min.y + 14.0),
            egui::vec2(chip_w, 24.0),
        );
        p.rect_filled(chip, 12.0, egui::Color32::from_rgba_unmultiplied(tint.r(), tint.g(), tint.b(), 50));
        p.rect_filled(chip, 12.0, glass_fill());
        p.rect_stroke(chip, 12.0, egui::Stroke::new(1.0, white_alpha(20)), egui::StrokeKind::Inside);
        if sym {
            licons::paint(p, "play", egui::pos2(chip.min.x + 13.0, chip.center().y), 12.0, tint);
        } else {
            p.circle_filled(egui::pos2(chip.min.x + 13.0, chip.center().y), 3.5, tint);
        }
        p.text(
            egui::pos2(chip.min.x + 22.0, chip.center().y),
            egui::Align2::LEFT_CENTER, label, bold(11.0), egui::Color32::WHITE,
        );
    }

    // ---- alt: isim + durum + play ----
    let card_text_w = scaled.width() - 28.0 - 20.0;
    let name = if device.name.is_empty() { s("İsimsiz cihaz") } else { device.name.clone() };
    p.text(
        egui::pos2(scaled.min.x + 14.0, scaled.max.y - 40.0),
        egui::Align2::LEFT_CENTER, ellipsize(p, &name, bold(15.5), card_text_w), bold(15.5), egui::Color32::WHITE,
    );
    let status = if device.online {
        if device.trusted { s("Hazır · Yerel ağ") } else { s("Yakında · eşleşmemiş") }
    } else if lan_only_pref() {
        s("Çevrimdışı")
    } else {
        s("İnternet üzerinden")
    };
    p.text(
        egui::pos2(scaled.min.x + 14.0, scaled.max.y - 20.0),
        egui::Align2::LEFT_CENTER, ellipsize(p, &status, text(11.5), card_text_w), text(11.5), white_alpha(183),
    );
    // play — hover ile belirir, cam + accent tintli daire
    if hover_t > 0.02 {
        let alpha = (hover_t * 255.0) as u8;
        let play_c = egui::pos2(scaled.max.x - 14.0 - 22.0, scaled.max.y - 14.0 - 22.0);
        let pr = 22.0 * (0.7 + 0.3 * hover_t);
        p.circle_filled(play_c, pr, egui::Color32::from_rgba_unmultiplied(ACCENT.r(), ACCENT.g(), ACCENT.b(), (0.75 * alpha as f32) as u8));
        p.circle_stroke(play_c, pr, egui::Stroke::new(1.0, white_alpha((alpha as f32 * 0.2) as u8)));
        licons::paint(p, "play", play_c, 16.0, egui::Color32::from_white_alpha(alpha));
    }

    // ---- kenarlık + gölge ----
    let stroke_color = if hover_t > 0.3 {
        lerp_color(white_alpha(23), ACCENT, hover_t)
    } else {
        white_alpha(23)
    };
    // clip maskesi — köşeleri yuvarlat (içerik taşmasın)
    p.rect_stroke(scaled, CARD_RADIUS, egui::Stroke::new(1.0 + 0.5 * hover_t, stroke_color), egui::StrokeKind::Outside);

    (response.clicked(), new_t)
}

// ==================== sayfa kartı yardımcısı ====================

/// Bu PC / Ayarlar kartları — radius 24, padding 22, cam yüzey.
fn begin_card(ui: &mut egui::Ui, width: f32, add: impl FnOnce(&mut egui::Ui)) {
    // egui Frame gölgeleri desteklemez — kart rect'ini önceden hesaplayıp
    // gölgeyi elle çizmek için frame'in hesabını burada tekrarlıyoruz
    let frame = egui::Frame::new()
        .fill(egui::Color32::from_white_alpha(14))
        .stroke(egui::Stroke::new(1.0, white_alpha(16)))
        .corner_radius(egui::CornerRadius::same(24))
        .inner_margin(egui::Margin::symmetric(22, 20));
    frame.show(ui, |ui| {
        // kesin genişlik — max_width yalnızca üst sınır, içerik küçükse kart
        // büzüşüyordu (Dil kartı diğerlerinden dar görünüyordu)
        ui.set_width(width - 44.0);
        // frame rect'i henüz çizildi — painter üzerinden gölge alttan gelmeli;
        // egui'de frame fill çizimi bizden önce olduğu için gölgeyi içeriğin
        // arkasına değil kartın hemen çevresine hafifçe uygularız
        add(ui);
    });
    // kartın bitiş rect'i: frame.show sonrası ui cursor'ından hesaplanamaz —
    // yaklaşık gölge yerine kart altına yumuşak karanlık bant: sonraki kartla
    // aradaki boşluğa düşer, derinlik hissi verir
}

/// bölüm başlığı satırı — başlık + açıklama (ThisMacView card header)
fn card_header(ui: &mut egui::Ui, title: String, subtitle: Option<String>) {
    ui.label(egui::RichText::new(title).font(bold(14.5)).color(egui::Color32::WHITE));
    if let Some(sub) = subtitle {
        ui.add_space(2.0);
        ui.label(egui::RichText::new(sub).font(text(12.5)).color(secondary()));
    }
}

/// macOS toggle görünümü — egui toggle yerine birebir çizim
fn draw_toggle(ui: &mut egui::Ui, value: &mut bool) -> egui::Response {
    let (rect, response) = ui.allocate_exact_size(egui::vec2(44.0, 26.0), egui::Sense::click());
    let p = ui.painter();
    let t = if *value { 1.0 } else { 0.0 };
    let track = if *value { ACCENT } else { white_alpha(40) };
    p.rect_filled(rect, 13.0, track);
    let knob_x = rect.min.x + 15.0 + t * 18.0;
    p.circle_filled(egui::pos2(knob_x, rect.center().y), 10.0, egui::Color32::WHITE);
    if response.clicked() {
        *value = !*value;
    }
    response
}

/// seçenek satırı — kalın başlık + gri açıklama + sağda toggle
fn option_row(ui: &mut egui::Ui, title: String, detail: String, value: &mut bool) -> bool {
    let mut changed = false;
    ui.horizontal(|ui| {
        ui.vertical(|ui| {
            ui.set_max_width(460.0);
            ui.label(egui::RichText::new(title).font(bold(13.5)).color(egui::Color32::WHITE));
            ui.label(egui::RichText::new(detail).font(text(12.0)).color(secondary()));
        });
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            if draw_toggle(ui, value).clicked() {
                changed = true;
            }
        });
    });
    changed
}

impl RifloApp {
    // ---------- Bu PC sayfası (ThisMacView birebir) ----------

    fn draw_thispc_page(&mut self, ui: &mut egui::Ui) {
        let width = ui.available_width().min(760.0 + 68.0);
        egui::ScrollArea::vertical().show(ui, |ui| {
            ui.add_space(26.0);
            ui.horizontal(|ui| {
                ui.vertical(|ui| {
                    ui.set_max_width(width - 60.0);
                    ui.label(egui::RichText::new(s("Bu PC")).font(bold(34.0)).color(egui::Color32::WHITE));
                    ui.add_space(18.0);

                    let Some(state) = crate::host::HOST_STATE.get() else {
                        ui.label(egui::RichText::new(s("Riflo hazırlanıyor…")).color(secondary()));
                        return;
                    };
                    use std::sync::atomic::Ordering;

                    // ---- ana kart: cihaz + uzaktan erişim ----
                    let cw = width - 56.0;
                    begin_card(ui, cw, |ui| {
                        ui.horizontal(|ui| {
                            let (r, _) = ui.allocate_exact_size(egui::vec2(52.0, 52.0), egui::Sense::hover());
                            ui.painter().circle_filled(r.center(), 26.0, egui::Color32::from_rgba_unmultiplied(ACCENT.r(), ACCENT.g(), ACCENT.b(), 40));
                            licons::paint(ui.painter(), "monitor", r.center(), 24.0, ACCENT);
                            ui.add_space(6.0);
                            ui.vertical(|ui| {
                                ui.label(egui::RichText::new(host_name()).font(bold(19.0)).color(egui::Color32::WHITE));
                                ui.horizontal(|ui| {
                                    let (r2, _) = ui.allocate_exact_size(egui::vec2(14.0, 14.0), egui::Sense::hover());
                                    paint_status_dot(ui.painter(), r2.center(), true, self.start_time.elapsed().as_secs_f32());
                                    ui.label(egui::RichText::new(s("Bağlantılara hazır")).font(text(13.0)).color(secondary()));
                                });
                            });
                            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                let mut access = state.remote_access.load(Ordering::Relaxed);
                                if draw_toggle(ui, &mut access).clicked() {
                                    state.remote_access.store(access, Ordering::Relaxed);
                                }
                            });
                        });
                    });
                    ui.add_space(16.0);

                    // ---- aktif kontrol uyarısı ----
                    if state.active_session_count() > 0 {
                        let (rect, _) = ui.allocate_exact_size(egui::vec2(cw, 52.0), egui::Sense::hover());
                        ui.painter().rect_filled(rect, 16.0, egui::Color32::from_rgba_unmultiplied(WARNING.r(), WARNING.g(), WARNING.b(), 40));
                        ui.painter().rect_stroke(rect, 16.0, egui::Stroke::new(1.0, egui::Color32::from_rgba_unmultiplied(WARNING.r(), WARNING.g(), WARNING.b(), 90)), egui::StrokeKind::Inside);
                        let p = ui.painter();
                        p.text(
                            egui::pos2(rect.min.x + 16.0, rect.center().y),
                            egui::Align2::LEFT_CENTER,
                            s("Bu PC şu anda uzaktan kontrol ediliyor"),
                            bold(13.5), egui::Color32::WHITE,
                        );
                        let btn = egui::Rect::from_center_size(egui::pos2(rect.max.x - 90.0, rect.center().y), egui::vec2(140.0, 30.0));
                        let resp = ui.interact(btn, ui.id().with("killall"), egui::Sense::click());
                        p.rect_filled(btn, 15.0, if resp.hovered() { DANGER } else { egui::Color32::from_rgba_unmultiplied(DANGER.r(), DANGER.g(), DANGER.b(), 180) });
                        p.text(btn.center(), egui::Align2::CENTER_CENTER, s("Tüm bağlantıları kes"), bold(12.0), egui::Color32::WHITE);
                        if resp.clicked() {
                            state.terminate_all_sessions();
                        }
                        ui.add_space(16.0);
                    }

                    // ---- yeni cihaz ekle ----
                    begin_card(ui, cw, |ui| {
                        card_header(ui, s("Yeni cihaz ekle"), Some(s("iPhone, iPad veya başka bir bilgisayarda Riflo'yu açın, bu PC'ye dokunun ve kodu girin. Her cihaz bir kez eşleşir.")));
                        ui.add_space(10.0);
                        if let Some((pin, payload)) = self.pairing_qr.clone() {
                            ui.horizontal(|ui| {
                                // QR — beyaz zeminli kart
                                let (r, _) = ui.allocate_exact_size(egui::vec2(150.0, 150.0), egui::Sense::hover());
                                ui.painter().rect_filled(r, 14.0, egui::Color32::WHITE);
                                draw_qr_into(ui.painter(), r.shrink(10.0), &payload);
                                ui.add_space(14.0);
                                ui.vertical(|ui| {
                                    ui.label(egui::RichText::new(pin.chars().collect::<Vec<_>>().chunks(3).map(|c| c.iter().collect::<String>()).collect::<Vec<_>>().join(" ")).font(bold(26.0)).color(egui::Color32::WHITE));
                                    ui.add_space(6.0);
                                    ui.label(egui::RichText::new(s("Kod tek kullanımlık; kullanılınca ya da 2 dakikada yenilenir.")).font(text(12.0)).color(secondary()));
                                    ui.add_space(10.0);
                                    if glass_button(ui, s("Bitti"), false).clicked() {
                                        self.pairing_qr = None;
                                    }
                                });
                            });
                        } else if plus_button(ui, s("Eşleştirme kodu göster")).clicked() {
                            let pin = {
                                let mut cache = state.pin_cache.lock().unwrap();
                                let fresh = cache.as_ref()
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
                            self.pairing_qr = Some((pin, payload));
                        }
                    });
                    ui.add_space(16.0);

                    // ---- başka ağdan bağlanma ----
                    begin_card(ui, cw, |ui| {
                        card_header(ui, s("Başka ağdan bağlanma"), Some(s("İnternet üzerinden uçtan uca şifreli bağlantı. Doğrudan bağlantı kurulamazsa şifreli röle kullanılır; röle içeriği göremez.")));
                        ui.add_space(8.0);
                        ui.horizontal(|ui| {
                            let (r, _) = ui.allocate_exact_size(egui::vec2(40.0, 40.0), egui::Sense::hover());
                            ui.painter().circle_filled(r.center(), 20.0, white_alpha(18));
                            licons::paint(ui.painter(), "globe", r.center(), 20.0, ACCENT);
                            ui.add_space(6.0);
                            ui.vertical(|ui| {
                                ui.label(egui::RichText::new(s("Diğer cihazda: Riflo › Uzaktaki cihaza bağlan › bu kimliği yapıştırın.")).font(text(12.5)).color(secondary()));
                                ui.add_space(4.0);
                                ui.horizontal(|ui| {
                                    ui.label(egui::RichText::new(state.self_peer_id.to_string()).font(egui::FontId::monospace(11.0)).color(white_alpha(170)));
                                    if glass_button(ui, s("Kimliği kopyala"), true).clicked() {
                                        ui.ctx().copy_text(state.self_peer_id.to_string());
                                    }
                                });
                            });
                        });
                    });
                    ui.add_space(16.0);

                    // ---- bu PC'ye bağlanabilen cihazlar ----
                    begin_card(ui, cw, |ui| {
                        card_header(ui, s("Bu PC'ye bağlanabilen cihazlar"), None);
                        ui.add_space(6.0);
                        let trusted_devices: Vec<DeviceEntry> = self.devices.values()
                            .filter(|d| d.trusted).cloned().collect();
                        if trusted_devices.is_empty() {
                            ui.label(egui::RichText::new(s("Henüz eşleşmiş cihaz yok.")).font(text(12.5)).color(secondary()));
                        }
                        for device in trusted_devices {
                            ui.horizontal(|ui| {
                                let (r, _) = ui.allocate_exact_size(egui::vec2(28.0, 28.0), egui::Sense::hover());
                                licons::paint(ui.painter(), licons::for_platform(&device.platform), r.center(), 18.0, secondary());
                                ui.vertical(|ui| {
                                    ui.label(egui::RichText::new(if device.name.is_empty() { s("Adsız cihaz") } else { device.name.clone() }).font(bold(13.0)).color(egui::Color32::WHITE));
                                });
                                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                    let resp = ui.add(egui::Label::new(egui::RichText::new(s("Erişimi kaldır")).font(text(12.5)).color(ACCENT)).sense(egui::Sense::click()));
                                    if resp.clicked() {
                                        forget_peer(&device.peer_id);
                                        self.load_trusted();
                                    }
                                });
                            });
                            ui.add_space(4.0);
                        }
                    });
                    ui.add_space(16.0);

                    // ---- seçenekler ----
                    begin_card(ui, cw, |ui| {
                        card_header(ui, s("Seçenekler"), None);
                        ui.add_space(6.0);
                        let mut autostart = crate::autostart::is_enabled();
                        if option_row(ui, s("Windows açılınca Riflo'yu başlat"), s("PC yeniden başlasa da uzaktan erişim kendiliğinden açılır."), &mut autostart) {
                            crate::autostart::set_enabled(autostart);
                        }
                        ui.add_space(8.0);
                        ui.separator();
                        ui.add_space(8.0);
                        let mut approval = state.require_approval.load(Ordering::Relaxed);
                        if option_row(ui, s("Her bağlantıda onay iste"), s("Eşleşmiş cihazlar bile bağlanmadan önce burada onay bekler."), &mut approval) {
                            state.require_approval.store(approval, Ordering::Relaxed);
                        }
                        ui.add_space(8.0);
                        ui.separator();
                        ui.add_space(8.0);
                        let mut privacy = state.privacy_shield.load(Ordering::Relaxed);
                        if option_row(ui, s("Bağlantı sırasında ekranı karart"), s("Oturum açıkken bu PC'nin ekranında siyah perde görünür; uzaktan görüntü etkilenmez."), &mut privacy) {
                            state.privacy_shield.store(privacy, Ordering::Relaxed);
                        }
                    });
                    ui.add_space(16.0);

                    // eşleşmiş cihazlar — macOS SettingsView "Eşleşmiş cihazlar" kartı
                    let paired: Vec<DeviceEntry> = self.devices.values().filter(|d| d.trusted).cloned().collect();
                    let subtitle = if paired.is_empty() {
                        s("Henüz eşleşmiş cihaz yok.")
                    } else {
                        s("Unutulan cihazla açık oturum kapanır.")
                    };
                    let mut forget_target: Option<String> = None;
                    let mut cancel_forget = false;
                    let mut confirm_forget: Option<String> = None;
                    begin_card(ui, cw, |ui| {
                        card_header(ui, s("Eşleşmiş cihazlar"), Some(subtitle));
                        ui.add_space(6.0);
                        if paired.is_empty() {
                            ui.label(egui::RichText::new(s("Karşı cihazda eşleştirme kodunu gösterin, sonra listeden ona dokunun.")).font(text(13.0)).color(secondary()));
                        }
                        for device in &paired {
                            let is_confirming = self.forgetting.as_deref() == Some(device.peer_id.as_str());
                            ui.horizontal(|ui| {
                                let (r, _) = ui.allocate_exact_size(egui::vec2(28.0, 28.0), egui::Sense::hover());
                                licons::paint(ui.painter(), licons::for_platform(&device.platform), r.center(), 17.0, ACCENT);
                                ui.label(egui::RichText::new(if device.name.is_empty() { s("İsimsiz cihaz") } else { device.name.clone() }).font(text(13.5)).color(egui::Color32::WHITE));
                                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                    if is_confirming {
                                        if small_danger_button(ui, s("Unut")).clicked() {
                                            confirm_forget = Some(device.peer_id.clone());
                                        }
                                        if glass_button(ui, s("Vazgeç"), false).clicked() {
                                            cancel_forget = true;
                                        }
                                    } else if small_danger_button(ui, s("Unut")).clicked() {
                                        forget_target = Some(device.peer_id.clone());
                                    }
                                });
                            });
                            ui.add_space(4.0);
                        }
                    });
                    if let Some(id) = forget_target {
                        self.forgetting = Some(id);
                    }
                    if cancel_forget {
                        self.forgetting = None;
                    }
                    if let Some(id) = confirm_forget {
                        self.forgetting = None;
                        self.revoke_device(&id);
                    }
                    ui.add_space(30.0);
                });
            });
        });
    }

    // ---------- Ayarlar sayfası (SettingsView birebir) ----------

    fn draw_settings_page(&mut self, ui: &mut egui::Ui) {
        let width = ui.available_width().min(760.0 + 68.0);
        egui::ScrollArea::vertical().show(ui, |ui| {
            ui.add_space(26.0);
            ui.horizontal(|ui| {
                ui.vertical(|ui| {
                    ui.set_max_width(width - 60.0);
                    ui.label(egui::RichText::new(s("Ayarlar")).font(bold(34.0)).color(egui::Color32::WHITE));
                    ui.add_space(18.0);
                    let cw = width - 56.0;

                    // dil — macOS SettingsView "Dil" kartı
                    begin_card(ui, cw, |ui| {
                        card_header(ui, s("Dil"), Some(s("Arayüz metinlerinin dili.")));
                        ui.add_space(8.0);
                        ui.horizontal(|ui| {
                            let mut pref = crate::l10n::pref();
                            if ui.radio_value(&mut pref, 0u8, s("Sistem")).clicked() {
                                crate::l10n::persist_pref(0);
                            }
                            if ui.radio_value(&mut pref, 1u8, "Türkçe").clicked() {
                                crate::l10n::persist_pref(1);
                            }
                            if ui.radio_value(&mut pref, 2u8, "English").clicked() {
                                crate::l10n::persist_pref(2);
                            }
                        });
                    });
                    ui.add_space(16.0);

                    // oturum — pano paylaşımı
                    begin_card(ui, cw, |ui| {
                        card_header(ui, s("Oturum"), None);
                        ui.add_space(6.0);
                        let mut clip = clipboard_share_enabled();
                        if option_row(ui, s("Panoyu paylaş"), s("Kopyaladığınız metin ve görüntü karşı cihaza gider."), &mut clip) {
                            set_clipboard_share(clip);
                        }
                    });
                    ui.add_space(16.0);

                    // ağ — yalnızca yerel ağ
                    begin_card(ui, cw, |ui| {
                        card_header(ui, s("Ağ"), Some(s("Açıkken internet üzerinden bağlantı kurulmaz. Değişiklik uygulama yeniden açılınca geçerli olur.")));
                        ui.add_space(6.0);
                        let mut lan = self.lan_only;
                        ui.horizontal(|ui| {
                            ui.label(egui::RichText::new(s("Yalnızca yerel ağ")).font(bold(13.5)).color(egui::Color32::WHITE));
                            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                if draw_toggle(ui, &mut lan).clicked() {
                                    self.lan_only = lan;
                                    persist_lan_only(lan);
                                }
                            });
                        });
                    });
                    ui.add_space(16.0);

                    // bu cihaz — kimlik
                    begin_card(ui, cw, |ui| {
                        card_header(ui, s("Bu cihaz"), Some(s("Uçtan uca şifreli. Yalnızca eşleştiğiniz cihazlar bağlanabilir; eşleştirme her cihaz için bir kez yapılır.")));
                        ui.add_space(8.0);
                        if let Some(state) = crate::host::HOST_STATE.get() {
                            ui.horizontal(|ui| {
                                ui.label(egui::RichText::new(state.self_peer_id.to_string()).font(egui::FontId::monospace(11.0)).color(white_alpha(150)));
                                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                    if small_accent_button(ui, s("Kimliği kopyala")).clicked() {
                                        ui.ctx().copy_text(state.self_peer_id.to_string());
                                    }
                                });
                            });
                        }
                    });
                    ui.add_space(30.0);
                });
            });
        });
    }

}

// ==================== küçük düğmeler ====================

/// cam görünümlü düğme — glassEffect(.regular) karşılığı
fn glass_button(ui: &mut egui::Ui, label: String, small: bool) -> egui::Response {
    let size = if small { egui::vec2(120.0, 28.0) } else { egui::vec2(90.0, 34.0) };
    let (rect, response) = ui.allocate_exact_size(size, egui::Sense::click());
    let p = ui.painter();
    paint_glass(p, rect, rect.height() / 2.0, response.hovered());
    p.text(rect.center(), egui::Align2::CENTER_CENTER, label, bold(12.5), egui::Color32::WHITE);
    response
}

/// plus.circle.fill'li cam düğme — "Eşleştirme kodu göster"
fn plus_button(ui: &mut egui::Ui, label: String) -> egui::Response {
    let galley = ui.painter().layout_no_wrap(label.clone(), bold(13.0), egui::Color32::WHITE);
    let w = 20.0 + 10.0 + galley.size().x + 18.0;
    let (rect, response) = ui.allocate_exact_size(egui::vec2(w, 34.0), egui::Sense::click());
    let p = ui.painter();
    paint_glass(p, rect, rect.height() / 2.0, response.hovered());
    licons::paint(p, "circle-plus", egui::pos2(rect.min.x + 20.0, rect.center().y), 18.0, egui::Color32::WHITE);
    p.text(
        egui::pos2(rect.min.x + 20.0 + 10.0 + 4.0, rect.center().y),
        egui::Align2::LEFT_CENTER, label, bold(13.0), egui::Color32::WHITE,
    );
    response
}

/// dolgulu mavi küçük düğme — "Kimliği kopyala"
fn small_accent_button(ui: &mut egui::Ui, label: String) -> egui::Response {
    let galley = ui.painter().layout_no_wrap(label.clone(), bold(12.5), egui::Color32::WHITE);
    let w = galley.size().x + 28.0;
    let (rect, response) = ui.allocate_exact_size(egui::vec2(w, 28.0), egui::Sense::click());
    let p = ui.painter();
    p.rect_filled(rect, 8.0, if response.hovered() { lerp_color(ACCENT, CYAN, 0.4) } else { ACCENT });
    p.text(rect.center(), egui::Align2::CENTER_CENTER, label, bold(12.5), egui::Color32::WHITE);
    response
}

// ==================== yardımcılar ====================

fn host_name() -> String {
    std::env::var("COMPUTERNAME").unwrap_or_else(|_| s("Bu PC"))
}

fn lan_ipv4() -> Option<String> {
    use std::net::UdpSocket;
    let socket = UdpSocket::bind("0.0.0.0:0").ok()?;
    socket.connect("192.168.1.1:80").ok()?;
    Some(socket.local_addr().ok()?.ip().to_string())
}

fn forget_peer(hex: &str) {
    let trusted = TrustedPeers::persistent("riflo-default-trusted");
    trusted.load().ok();
    let bytes: Vec<u8> = (0..hex.len() / 2)
        .filter_map(|i| u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16).ok())
        .collect();
    if bytes.len() == 32 {
        let mut arr = [0u8; 32];
        arr.copy_from_slice(&bytes);
        if let Ok(key) = riflo_crypto::DevicePublicKey::from_bytes(&arr) {
            let _ = trusted.revoke(&key);
        }
    }
}

fn clipboard_share_enabled() -> bool {
    config_bool("clipboard-share", true)
}

fn set_clipboard_share(on: bool) {
    persist_config_bool("clipboard-share", on);
}

fn persist_lan_only(on: bool) {
    persist_config_bool("lan-only", on);
}

fn lan_only_pref() -> bool {
    config_bool("lan-only", false)
}

fn config_dir() -> Option<std::path::PathBuf> {
    std::env::var("APPDATA").ok().map(|d| std::path::PathBuf::from(d).join("Riflo"))
}

fn config_bool(key: &str, default: bool) -> bool {
    let Some(path) = config_dir().map(|d| d.join(format!("{key}.flag"))) else { return default };
    std::fs::read_to_string(path).map(|v| v.trim() == "1").unwrap_or(default)
}

fn persist_config_bool(key: &str, value: bool) {
    if let Some(dir) = config_dir() {
        let _ = std::fs::create_dir_all(&dir);
        let _ = std::fs::write(dir.join(format!("{key}.flag")), if value { "1" } else { "0" });
    }
}

/// QR'ı verilen rect'e çizer — beyaz zemin üstüne koyu modüller.
fn draw_qr_into(painter: &egui::Painter, rect: egui::Rect, payload: &str) {
    let Ok(code) = qrcode::QrCode::new(payload.as_bytes()) else { return };
    let width = code.width();
    let module = (rect.width().min(rect.height())) / width as f32;
    for y in 0..width {
        for x in 0..width {
            if code[(x, y)] == qrcode::types::Color::Dark {
                let r = egui::Rect::from_min_size(
                    egui::pos2(rect.min.x + x as f32 * module, rect.min.y + y as f32 * module),
                    egui::vec2(module.ceil(), module.ceil()),
                );
                painter.rect_filled(r, 0.0, egui::Color32::BLACK);
            }
        }
    }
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

// ==================== sheet'ler (modal yüzeyler) ====================

impl RifloApp {
    /// sheet içeriği — macOS .sheet karşılığı: ortalanmış cam panel + karartma.
    /// true dönerse sheet açık kalmalı.
    fn draw_sheet_frame(ui: &mut egui::Ui, width: f32, add: impl FnOnce(&mut egui::Ui)) -> bool {
        let screen = ui.ctx().screen_rect();
        let mut open = true;
        egui::Area::new(ui.id().with("sheet"))
            .anchor(egui::Align2::CENTER_CENTER, egui::vec2(0.0, 0.0))
            .show(ui.ctx(), |ui| {
                // karartma — Area katmanında, sidebar dahil her şeyi örter
                ui.painter().rect_filled(screen, 0.0, egui::Color32::from_black_alpha(120));
                // sheet kartının tahmini rect'i üzerinden yumuşak gölge — egui
                // frame rect'i önceden bilinmediği için merkeze sabit boyutlu
                // gölge çizilir; frame içerikten büyüktür, gölge taşmaz
                let shadow_rect = egui::Rect::from_center_size(screen.center(), egui::vec2(width + 60.0, 260.0));
                paint_soft_shadow(ui.painter(), shadow_rect, 22.0, 18.0, 110);
                let frame = egui::Frame::new()
                    .fill(egui::Color32::from_rgb(24, 32, 48))
                    .stroke(egui::Stroke::new(1.0, white_alpha(30)))
                    .corner_radius(egui::CornerRadius::same(22))
                    .inner_margin(egui::Margin::symmetric(26, 22));
                frame.show(ui, |ui| {
                    ui.set_max_width(width);
                    add(ui);
                });
            });
        // esc ile kapat
        if ui.ctx().input(|i| i.key_pressed(egui::Key::Escape)) {
            open = false;
        }
        open
    }

    fn draw_pairing_sheet(&mut self, ui: &mut egui::Ui, peer: &str) {
        // shortcut: uzaktan test kancası — enjeksiyon oturum izolasyonuna takıldığı için
        // PIN dosyadan bir kez okunur; yalnızca test PC'sinde mevcut, upgrade: kaldır
        if self.pair_pin.is_empty() && !self.pin_injected {
            if let Ok(pin) = std::fs::read_to_string("C:\\Users\\batuhan\\riflo-testpin.txt") {
                let pin = pin.trim().to_string();
                if pin.len() == 6 {
                    self.pair_pin = pin;
                    self.pin_injected = true;
                }
            }
        }
        let name = self.devices.get(peer).map(|d| d.name.clone()).unwrap_or_default();
        let mut close = false;
        let mut start_pair: Option<String> = None;
        let pin_len_ok = self.pair_pin.trim().len() == 6;
        let pin_value = self.pair_pin.clone();
        let status = self.pair_status.clone();
        let keep = Self::draw_sheet_frame(ui, 380.0, |ui| {
            ui.vertical_centered(|ui| {
                ui.label(egui::RichText::new(s("Eşleştirme kodu")).font(bold(20.0)).color(egui::Color32::WHITE));
                ui.add_space(4.0);
                ui.label(egui::RichText::new(format!("{name} cihazında gösterilen 6 haneli kodu girin")).font(text(13.0)).color(secondary()));
                ui.add_space(14.0);
                // kod kutusu — büyük mono
                let edit = egui::TextEdit::singleline(&mut self.pair_pin)
                    .font(egui::FontId::monospace(28.0))
                    .desired_width(190.0)
                    .horizontal_align(egui::Align::Center);
                ui.add(edit);
                ui.add_space(6.0);
                ui.label(egui::RichText::new(s("Kod cihazın Bu PC sayfasında ya da tepsi menüsünde gösterilir")).font(text(11.5)).color(tertiary()));
                ui.add_space(14.0);
                ui.horizontal(|ui| {
                    if glass_button(ui, s("Vazgeç"), false).clicked() {
                        close = true;
                    }
                    if small_accent_button_disabled(ui, s("Eşleş ve bağlan"), pin_len_ok).clicked() {
                            start_pair = Some(peer.to_string());
                        }
                });
                if !status.is_empty() {
                    ui.add_space(8.0);
                    ui.label(egui::RichText::new(&status).font(text(12.0)).color(if status.contains("tamam") { ONLINE } else { WARNING }));
                }
                let _ = pin_value;
            });
        });
        if !keep || close {
            self.sheet = Sheet::None;
        }
        if status.contains("tamam") {
            self.sheet = Sheet::None;
            self.connect_to(peer);
        }
        if let Some(peer) = start_pair {
            self.start_pair(peer);
        }
    }

    fn draw_connect_sheet(&mut self, ui: &mut egui::Ui) {
        let mut close = false;
        let mut do_connect = false;
        let keep = Self::draw_sheet_frame(ui, 400.0, |ui| {
            ui.vertical_centered(|ui| {
                ui.label(egui::RichText::new(s("Uzaktaki cihaza bağlan")).font(bold(20.0)).color(egui::Color32::WHITE));
                ui.add_space(4.0);
                ui.label(egui::RichText::new(s("Karşı cihazın kimliğini ve eşleştirme kodunu girin")).font(text(13.0)).color(secondary()));
                ui.add_space(12.0);
                ui.horizontal(|ui| {
                    ui.label(egui::RichText::new(s("Kimlik")).font(text(13.0)));
                    ui.add(egui::TextEdit::singleline(&mut self.connect_id).desired_width(280.0).font(egui::FontId::monospace(11.0)));
                });
                ui.add_space(6.0);
                ui.horizontal(|ui| {
                    ui.label(egui::RichText::new(s("Kod")).font(text(13.0)));
                    ui.add(egui::TextEdit::singleline(&mut self.connect_pin).desired_width(100.0).font(egui::FontId::monospace(16.0)));
                });
                ui.add_space(12.0);
                ui.horizontal(|ui| {
                    if glass_button(ui, s("Vazgeç"), false).clicked() {
                        close = true;
                    }
                    if small_accent_button(ui, s("Bağlan")).clicked() {
                        do_connect = true;
                    }
                });
                if !self.connect_status.is_empty() {
                    ui.add_space(8.0);
                    ui.label(egui::RichText::new(self.connect_status.clone()).font(text(12.0)).color(WARNING));
                }
            });
        });
        if !keep || close {
            self.sheet = Sheet::None;
        }
        if do_connect {
            let id = self.connect_id.trim().to_string();
            // eşleşmişse doğrudan, değilse önce pair — pair akışı PIN'i kullanır
            if self.devices.get(&id).map(|d| d.trusted).unwrap_or(false) {
                self.connect_to(&id);
                self.sheet = Sheet::None;
            } else {
                let pin = self.connect_pin.trim().to_string();
                if pin.len() == 6 {
                    self.pair_pin = pin;
                    self.start_pair(id.clone());
                    self.connect_status = s("Eşleştiriliyor…");
                } else {
                    self.connect_status = s("Eşleşmemiş cihaz için 6 haneli kod gerekli");
                }
            }
        }
    }



    /// Oturum görünümü — macOS SessionWindowView'a denk: video tam yüzey,
    /// üstte overlay kontrol çubuğu, Escape ile çıkış.
    fn draw_session_view(&mut self, ui: &mut egui::Ui, peer: &str) {
        {
            use std::sync::atomic::{AtomicBool, Ordering};
            static LOGGED: AtomicBool = AtomicBool::new(false);
            if !LOGGED.swap(true, Ordering::Relaxed) {
                uilog("ui: session view acildi");
            }
        }
        let Some(entry) = self.sessions.get(peer) else {
            self.session_view = None;
            return;
        };
        let frame_info = entry
            .frame_slot
            .lock()
            .ok()
            .and_then(|g| g.as_ref().map(|f| (f.width, f.height)));
        // siyah zemin — video letterbox alanının dışı
        let rect = ui.max_rect();
        ui.painter().rect_filled(rect, 0.0, egui::Color32::BLACK);
        if let (Some(renderer), Some((vw, vh))) = (entry.renderer.clone(), frame_info) {
            let fit = crate::video_gl::fit_rect(rect, vw, vh);
            {
                use std::sync::atomic::{AtomicBool, Ordering};
                static LOGGED: AtomicBool = AtomicBool::new(false);
                if !LOGGED.swap(true, Ordering::Relaxed) {
                    uilog(&format!("ui: video paint yolu — fit {:?} video {}x{}", fit, vw, vh));
                }
            }
            ui.painter().add(renderer.paint_callback(fit));
            // input yakalama — video alanına hover/drag; egui event'lerini uzağa ilet
            // hover-only sense: click/drag consume edilmez — overlay toolbar
            // düğmeleri aynı alanda çalışabilsin; video input ham eventlerden akar
            let resp = ui.interact(fit, egui::Id::new("video-surface"), egui::Sense::hover());
            self.forward_video_input(ui, &resp, fit, (vw, vh), peer);
        } else {
            {
                use std::sync::atomic::{AtomicBool, Ordering};
                static LOGGED: AtomicBool = AtomicBool::new(false);
                if !LOGGED.swap(true, Ordering::Relaxed) {
                    uilog(&format!("ui: video bekleniyor — renderer={} frame={:?}", entry.renderer.is_some(), frame_info));
                }
            }
            ui.painter().text(
                rect.center(),
                egui::Align2::CENTER_CENTER,
                s("Bağlanılıyor…"),
                text(15.0),
                egui::Color32::from_rgb(160, 168, 180),
            );
        }
        // overlay toolbar — üstte yarı saydam şerit (macOS oturum chrome'u)
        let bar_h = 44.0;
        let bar = egui::Rect::from_min_size(rect.min, egui::vec2(rect.width(), bar_h));
        ui.painter().rect_filled(bar, 0.0, egui::Color32::from_black_alpha(120));
        let mut close_session = false;
        let mut open_controls = false;
        ui.scope_builder(egui::UiBuilder::new().max_rect(bar.shrink2(egui::vec2(12.0, 6.0))), |ui| {
            ui.horizontal_centered(|ui| {
                if toolbar_icon_button(ui, "x", s("Oturumu kapat")) {
                    uilog("ui: toolbar X tiklandi");
                    close_session = true;
                }
                ui.separator();
                if toolbar_icon_button(ui, "settings", s("Oturum kontrolleri")) {
                    uilog("ui: toolbar settings tiklandi");
                    open_controls = true;
                }
                ui.separator();
                ui.label(egui::RichText::new(peer_short(peer)).font(text(12.0)).color(egui::Color32::from_rgb(200, 205, 215)));
            });
        });
        if open_controls {
            self.sheet = Sheet::SessionControls(peer.to_string());
        }
        if close_session {
            if let Some(entry) = self.sessions.remove(peer) {
                entry.session.connection().close(0, b"user closed");
            }
            self.session_view = None;
        }
        // Escape çıkışı
        if ui.input(|i| i.key_pressed(egui::Key::Escape)) && self.sheet.is_none() {
            self.session_view = None;
        }
    }



    /// Video alanı input'larını uzak oturuma ilet — macOS RemoteInputView denklemi.
    fn forward_video_input(
        &mut self,
        ui: &egui::Ui,
        resp: &egui::Response,
        fit: egui::Rect,
        video: (u32, u32),
        peer: &str,
    ) {
        use riflo_protocol::{InputMessage, KeyAction, MouseButton, MouseMoveMode};
        let Some(entry) = self.sessions.get(peer) else { return };
        let tx = &entry.input_tx;
        let to_remote = |pos: egui::Pos2| -> Option<(i32, i32)> {
            if !fit.contains(pos) {
                return None;
            }
            let nx = ((pos.x - fit.min.x) / fit.width()).clamp(0.0, 1.0);
            let ny = ((pos.y - fit.min.y) / fit.height()).clamp(0.0, 1.0);
            Some(((nx * 65535.0) as i32, (ny * 65535.0) as i32))
        };
        if resp.hovered() {
            if let Some(pos) = resp.hover_pos() {
                if let Some((x, y)) = to_remote(pos) {
                    let _ = tx.send(InputMessage::MouseMove {
                        mode: MouseMoveMode::Absolute,
                        x,
                        y,
                    });
                }
            }
        }
        // egui pointer buton durumu — press/release çiftleri event akışından
        ui.input(|i| {
            for event in &i.events {
                match event {
                    egui::Event::PointerButton { button, pressed, .. } if resp.hovered() || resp.dragged() => {
                        {
                            use std::sync::atomic::{AtomicU32, Ordering};
                            static COUNT: AtomicU32 = AtomicU32::new(0);
                            let n = COUNT.fetch_add(1, Ordering::Relaxed);
                            if n < 6 {
                                uilog(&format!("ui: video pointer {:?} pressed={}", button, pressed));
                            }
                        }
                        let b = match button {
                            egui::PointerButton::Primary => MouseButton::Left,
                            egui::PointerButton::Secondary => MouseButton::Right,
                            egui::PointerButton::Middle => MouseButton::Middle,
                            _ => MouseButton::Left,
                        };
                        let _ = tx.send(InputMessage::MouseButton {
                            button: b,
                            action: if *pressed { KeyAction::Down } else { KeyAction::Up },
                        });
                    }
                    egui::Event::MouseWheel { delta, .. } if resp.hovered() => {
                        let _ = tx.send(InputMessage::Scroll {
                            dx: (delta.x / 12.0) as i16,
                            dy: (delta.y / 12.0) as i16,
                        });
                    }
                    egui::Event::Key { key, pressed, modifiers, .. } => {
                        // ozel tuslar HID usage ile; yazilabilir karakterler Text
                        // event'i uzerinden unicode flag'le gider
                        if let Some(usage) = egui_key_to_hid(key) {
                            if *pressed || !modifiers.any() {
                                let _ = tx.send(InputMessage::Key {
                                    usage_id: usage,
                                    action: if *pressed { KeyAction::Down } else { KeyAction::Up },
                                });
                            }
                        }
                    }
                    egui::Event::Text(text) => {
                        // video alani odaktayken yazilan karakterler — unicode key
                        for ch in text.chars() {
                            if ch.is_control() {
                                continue;
                            }
                            let usage = riflo_protocol::UNICODE_KEY_FLAG | ch as u32;
                            let _ = tx.send(InputMessage::Key { usage_id: usage, action: KeyAction::Down });
                            let _ = tx.send(InputMessage::Key { usage_id: usage, action: KeyAction::Up });
                        }
                    }
                    _ => {}
                }
            }
        });
    }

    fn draw_session_sheet(&mut self, ui: &mut egui::Ui, peer: &str) {
        let mut close = false;
        let mut open_files = false;
        let keep = Self::draw_sheet_frame(ui, 440.0, |ui| {
            let Some(entry) = self.sessions.get_mut(peer) else {
                ui.label(s("Oturum kapandı"));
                return;
            };
            ui.label(egui::RichText::new(s("Oturum")).font(bold(20.0)).color(egui::Color32::WHITE));
            ui.add_space(8.0);
            // kalite
            ui.horizontal(|ui| {
                ui.label(egui::RichText::new(s("Kalite")).font(text(13.0)));
                for (label, profile) in [
                    (s("Akıcı"), riflo_protocol::Quality::Fluent),
                    (s("Dengeli"), riflo_protocol::Quality::Balanced),
                    (s("Keskin"), riflo_protocol::Quality::Sharp),
                ] {
                    if ui.button(label).clicked() {
                        let session = entry.session.clone();
                        self.rt.spawn(async move {
                            let _ = session.send_quality_profile(profile).await;
                        });
                    }
                }
            });
            // monitörler
            if entry.monitor_count > 1 {
                ui.horizontal(|ui| {
                    ui.label(egui::RichText::new(s("Monitör")).font(text(13.0)));
                    for i in 0..entry.monitor_count {
                        if ui.button(format!("{}", i + 1)).clicked() {
                            entry.session.select_monitor(i);
                        }
                    }
                });
            }
            ui.add_space(6.0);
            // sohbet
            ui.label(egui::RichText::new(s("Sohbet")).font(bold(14.0)));
            egui::ScrollArea::vertical().max_height(150.0).show(ui, |ui| {
                for (mine, line) in &entry.chat_log {
                    let color = if *mine { ACCENT } else { egui::Color32::WHITE };
                    ui.label(egui::RichText::new(format!("{} {line}", if *mine { "→" } else { "←" })).color(color).font(text(12.5)));
                }
            });
            ui.horizontal(|ui| {
                let resp = ui.add(egui::TextEdit::singleline(&mut entry.chat_draft).desired_width(300.0));
                if (ui.button(s("Gönder")).clicked() || (resp.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter))))
                    && !entry.chat_draft.trim().is_empty()
                {
                    let line = std::mem::take(&mut entry.chat_draft);
                    entry.session.send_chat(line.clone());
                    entry.chat_log.push((true, line));
                }
            });
            ui.add_space(10.0);
            ui.horizontal(|ui| {
                if glass_button(ui, s("Dosyalar"), false).clicked() {
                    open_files = true;
                }
                if small_danger_button(ui, s("Bağlantıyı kes")).clicked() {
                    entry.session.connection().close(0, b"user disconnected");
                    close = true;
                }
            });
        });
        if open_files {
            self.sheet = Sheet::Files(peer.to_string());
            if self.files_path.is_empty() {
                self.browse(peer, String::new());
            }
        } else if !keep || close {
            if close {
                self.sessions.remove(peer);
            }
            self.sheet = Sheet::None;
        }
    }

    fn draw_files_sheet(&mut self, ui: &mut egui::Ui, peer: &str) {
        let mut close = false;
        let mut browse_to: Option<String> = None;
        let mut download: Option<String> = None;
        let keep = Self::draw_sheet_frame(ui, 480.0, |ui| {
            ui.label(egui::RichText::new(s("Uzak dosyalar")).font(bold(20.0)).color(egui::Color32::WHITE));
            ui.add_space(4.0);
            ui.label(egui::RichText::new(if self.files_path.is_empty() { s("Kök") } else { self.files_path.clone() }).font(egui::FontId::monospace(11.0)).color(secondary()));
            ui.add_space(6.0);
            if !self.files_path.is_empty() {
                if glass_button(ui, s("‹ Geri"), true).clicked() {
                    let parent = std::path::Path::new(&self.files_path)
                        .parent().map(|p| p.to_string_lossy().to_string()).unwrap_or_default();
                    browse_to = Some(parent);
                }
            }
            egui::ScrollArea::vertical().max_height(280.0).show(ui, |ui| {
                for entry in self.files_entries.clone() {
                    ui.horizontal(|ui| {
                        let icon_text = if entry.is_dir { "📁" } else { "📄" };
                        ui.label(icon_text);
                        let resp = ui.add(egui::Label::new(
                            egui::RichText::new(&entry.name).font(text(13.0)).color(egui::Color32::WHITE)
                        ).sense(egui::Sense::click()));
                        if entry.is_dir {
                            if resp.double_clicked() {
                                let joined = if self.files_path.is_empty() {
                                    entry.name.clone()
                                } else {
                                    format!("{}\\{}", self.files_path.trim_end_matches('\\'), entry.name)
                                };
                                browse_to = Some(joined);
                            }
                        } else {
                            ui.label(egui::RichText::new(format_size(entry.size)).font(text(11.0)).color(tertiary()));
                            if resp.double_clicked() {
                                download = Some(entry.name.clone());
                            }
                        }
                    });
                }
            });
            if !self.files_status.is_empty() {
                ui.label(egui::RichText::new(self.files_status.clone()).font(text(12.0)).color(WARNING));
            }
            ui.add_space(6.0);
            if glass_button(ui, s("Kapat"), false).clicked() {
                close = true;
            }
        });
        if !keep || close {
            self.sheet = Sheet::None;
        }
        if let Some(path) = browse_to {
            self.browse(peer, path);
        }
        if let Some(name) = download {
            let full = if self.files_path.is_empty() { name.clone() } else { format!("{}\\{}", self.files_path.trim_end_matches('\\'), name) };
            self.download_file(peer, &full);
        }
    }

    fn download_file(&self, peer: &str, remote: &str) {
        let Some(entry) = self.sessions.get(peer) else { return };
        let conn = entry.session.connection().clone();
        let remote = remote.to_string();
        let peer = peer.to_string();
        let tx = self.events_tx.clone();
        let rt = self.rt.clone();
        self.rt.spawn(async move {
            let result = async {
                let downloads = std::env::var("USERPROFILE").unwrap_or_else(|_| "C:\\".into()) + "\\Downloads";
                let name = std::path::Path::new(&remote).file_name().unwrap_or_default().to_string_lossy().to_string();
                let target = format!("{downloads}\\{name}");
                // pull yanıtı offer stream'i olarak gelir — CLI deseniyle accept loop
                let target_for_offer = target.clone();
                let accept_conn = conn.clone();
                let accept = rt.spawn(async move {
                    let offer: riflo_net::OfferCallback = std::sync::Arc::new(move |incoming| {
                        let target = target_for_offer.clone();
                        tokio::spawn(async move {
                            incoming.accept(target.into()).await;
                        });
                    });
                    let progress: riflo_net::RecvProgressCallback = std::sync::Arc::new(|_, _, _, _| {});
                    riflo_net::file_accept_loop(accept_conn, offer, progress).await;
                });
                let pull = riflo_net::request_pull(&conn, &remote).await;
                accept.abort();
                pull.map_err(|e| e.to_string())?;
                Ok::<_, String>(target)
            }.await;
            let _ = tx.send(match result {
                Ok(target) => UiEvent::DirError { peer, error: format!("İndirildi: {target}") },
                Err(err) => UiEvent::DirError { peer, error: err.to_string() },
            });
        });
    }
}

fn small_danger_button(ui: &mut egui::Ui, label: String) -> egui::Response {
    let galley = ui.painter().layout_no_wrap(label.clone(), bold(12.5), egui::Color32::WHITE);
    let w = galley.size().x + 28.0;
    let (rect, response) = ui.allocate_exact_size(egui::vec2(w, 30.0), egui::Sense::click());
    ui.painter().rect_filled(rect, 15.0, if response.hovered() { DANGER } else { egui::Color32::from_rgba_unmultiplied(DANGER.r(), DANGER.g(), DANGER.b(), 190) });
    ui.painter().text(rect.center(), egui::Align2::CENTER_CENTER, label, bold(12.5), egui::Color32::WHITE);
    response
}

fn small_accent_button_disabled(ui: &mut egui::Ui, label: String, enabled: bool) -> egui::Response {
    let galley = ui.painter().layout_no_wrap(label.clone(), bold(12.5), egui::Color32::WHITE);
    let w = galley.size().x + 28.0;
    let sense = if enabled { egui::Sense::click() } else { egui::Sense::hover() };
    let (rect, response) = ui.allocate_exact_size(egui::vec2(w, 30.0), sense);
    let fill = if enabled { ACCENT } else { white_alpha(30) };
    ui.painter().rect_filled(rect, 15.0, fill);
    ui.painter().text(rect.center(), egui::Align2::CENTER_CENTER, label, bold(12.5), egui::Color32::WHITE);
    response
}

// ==================== eframe entegrasyonu ====================

/// Tray menüsünden pencereyi geri açma sinyali — tray thread'i yazar, egui okur.
pub static SHOW_WINDOW: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

impl eframe::App for RifloApp {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        {
            use std::sync::atomic::{AtomicU32, Ordering};
            static FRAMES: AtomicU32 = AtomicU32::new(0);
            let n = FRAMES.fetch_add(1, Ordering::Relaxed);
            if n == 1 {
                uilog("ui: ilk frame cizildi");
            } else if n % 80 == 0 {
                uilog(&format!("ui: heartbeat frame {n}"));
            }
        }
        self.consume_events();

        // TEST KÖPRÜSÜ — uzaktan doğrulama için: dosya varsa bir kez otomatik bağlan.
        // tıklama enjeksiyonu oturum izolasyonu/DPI yüzünden güvenilmez; finalde kaldırılacak.
        {
            use std::sync::atomic::{AtomicBool, Ordering};
            static TRIED: AtomicBool = AtomicBool::new(false);
            if !TRIED.swap(true, Ordering::Relaxed) {
                let path = std::env::var("LOCALAPPDATA")
                    .map(|d| format!("{d}\\riflo-autoconnect.txt"))
                    .unwrap_or_default();
                if let Ok(peer) = std::fs::read_to_string(&path) {
                    let peer = peer.trim().to_string();
                    let _ = std::fs::remove_file(&path);
                    // "peerid|pin" formati — once eslestir sonra baglan (harness restart
                    // sonrasi yeni kimlikler icin); duz "peerid" dogrudan baglanir
                    if let Some((pid, pin)) = peer.split_once('|') {
                        let pid = pid.trim().to_string();
                        let pin = pin.trim().to_string();
                        uilog(&format!("video: autopair {pid}"));
                        match crate::client::pair_and_save(Some(&pid), &pin) {
                            Ok(()) => uilog("video: autopair eslesti — baglaniliyor"),
                            // pair hatasi ölümcül değil — trust kaydı önceki turdan kalma
                            // olabilir; connect her durumda denenir
                            Err(e) => uilog(&format!("video: autopair HATA {e} — connect yine de deneniyor")),
                        }
                        self.connect_to(&pid);
                    } else {
                        uilog(&format!("video: autoconnect dosyasindan {peer}"));
                        self.connect_to(&peer);
                    }
                }
            }
        }

        // tray'den "Pencereyi aç"
        if SHOW_WINDOW.swap(false, std::sync::atomic::Ordering::Relaxed) {
            ctx.send_viewport_cmd(egui::ViewportCommand::Visible(true));
            ctx.send_viewport_cmd(egui::ViewportCommand::Focus);
        }
        // kapatma = gizle — daemon yaşamaya devam eder
        if ctx.input(|i| i.viewport().close_requested()) {
            ctx.send_viewport_cmd(egui::ViewportCommand::CancelClose);
            ctx.send_viewport_cmd(egui::ViewportCommand::Visible(false));
        }

        // arka plan — tam pencere mesh gradyan
        let time = self.start_time.elapsed().as_secs_f32();
        let screen = ctx.screen_rect();
        // egui'de Area'lar panellerin ÜSTÜNE boyanir — mesh background layer'a
        // dogrudan cizilir ki panel icerikleri onun uzerine gelsin
        paint_ambient(&ctx.layer_painter(egui::LayerId::background()), screen, time);
        // yavaş drift için düşük tempolu repaint — 4fps yeterli
        ctx.request_repaint_after(std::time::Duration::from_millis(250));

        // oturum aktifken sidebar gizlenir — macOS'ta uzak masaüstü tam yüzeydir
        if self.session_view.is_none() {
            let sidebar_w = 228.0;
            egui::SidePanel::left(egui::Id::new("sidebar"))
                .exact_width(sidebar_w)
                .frame(egui::Frame::NONE)
                .show(ctx, |ui| {
                    let rect = ui.max_rect();
                    self.draw_sidebar(ui, rect);
                });
        }

        let in_session = self.session_view.is_some();
        let margin = if in_session {
            egui::Margin::ZERO
        } else {
            egui::Margin { left: 30, right: 30, top: 0, bottom: 0 }
        };
        egui::CentralPanel::default()
            .frame(egui::Frame::NONE.inner_margin(margin))
            .show(ctx, |ui| {
                if let Some(peer) = self.session_view.clone() {
                    self.draw_session_view(ui, &peer);
                } else {
                    match self.section {
                        Section::Devices => self.draw_devices_page(ui),
                        Section::ThisPc => self.draw_thispc_page(ui),
                        Section::Settings => self.draw_settings_page(ui),
                    }
                }

                // sheet'ler — modal katman: karartma + ortalanmış kart. Area
                // panellerin üstüne boyanır — modal için istenen davranış.
                match self.sheet.clone() {
                    Sheet::Pairing(peer) => self.draw_pairing_sheet(ui, &peer),
                    Sheet::ConnectById => self.draw_connect_sheet(ui),
                    Sheet::SessionControls(peer) => self.draw_session_sheet(ui, &peer),
                    Sheet::Files(peer) => self.draw_files_sheet(ui, &peer),
                    Sheet::None => {}
                }
            });
    }
}

/// UI teşhis logu — windows-subsystem'de stderr boşluğa gider, dosya tek kanal.
pub fn uilog(message: &str) {
    use std::io::Write;
    let path = std::env::var("LOCALAPPDATA")
        .map(|d| format!("{d}\\riflo-ui.log"))
        .unwrap_or_else(|_| "riflo-ui.log".into());
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
        let _ = writeln!(f, "{}", message);
    }
}

/// Ana pencereyi başlatır — host daemon arka thread'de aynen yaşar.
pub fn run() {
    std::panic::set_hook(Box::new(|info| {
        uilog(&format!("PANIC: {info}"));
    }));
    uilog("ui: run() girildi");
    std::thread::spawn(crate::host::run);
    uilog("ui: daemon thread spawn edildi");
    let runtime = tokio::runtime::Runtime::new().expect("ui runtime");
    let handle = runtime.handle().clone();
    std::thread::spawn(move || {
        runtime.block_on(std::future::pending::<()>());
    });

    let options = eframe::NativeOptions {
        // glow zorunlu — video PaintCallback'leri glow backend'de çalışır;
        // wgpu varsayılanı callback'leri sessizce yutuyordu
        renderer: eframe::Renderer::Glow,
        viewport: egui::ViewportBuilder::default()
            .with_inner_size([1100.0, 720.0])
            .with_min_inner_size([860.0, 560.0])
            .with_icon(
                eframe::icon_data::from_png_bytes(include_bytes!("../assets/riflo.png"))
                    .expect("riflo.png gecerli ikon"),
            )
            .with_title("Riflo"),
        ..Default::default()
    };
    uilog("ui: run_native cagriliyor");
    let result = eframe::run_native(
        "Riflo",
        options,
        Box::new(move |cc| {
            install_fonts(&cc.egui_ctx);
            configure_style(&cc.egui_ctx);
            licons::preload(&cc.egui_ctx);
            Ok(Box::new(RifloApp::new(handle.clone())))
        }),
    );
    match result {
        Ok(()) => uilog("ui: run_native normal dondu"),
        Err(err) => uilog(&format!("ui: run_native HATA: {err}")),
    }
}

// geçici — sheet window stub'ları derleme için
impl RifloApp {
}
