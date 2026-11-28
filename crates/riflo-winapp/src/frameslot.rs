//! Decode edilmiş son karenin decoder thread ile tüketici arasında paylaşılan slot'u.
//! (Eski video_gl.rs'nin egui-GL renderer'ı webui geçişiyle birlikte kaldırıldı —
//! slot kısmı wiretap/decode pipeline tarafından hâlâ kullanılıyor.)

use std::sync::Arc;
use std::sync::Mutex;

/// Son decode edilmiş kare — decoder thread yazar, tüketici okur.
pub struct SharedFrame {
    pub nv12: Vec<u8>,
    pub width: u32,
    pub height: u32,
    /// frame sayacı — aynı frame'i tekrar yüklememek için
    pub seq: u64,
}

pub type SharedFrameSlot = Arc<Mutex<Option<SharedFrame>>>;

pub fn new_shared_frame() -> SharedFrameSlot {
    Arc::new(Mutex::new(None))
}
