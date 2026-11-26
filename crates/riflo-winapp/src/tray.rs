//! Sistem tepsisi: eşleştirme kodu gösterimi ve uzaktan erişim anahtarı.
//! v1 kapsamı — PIN MessageBox ile gösterilir; QR ve onay diyalogları sonraki faz.

use std::sync::Arc;
use std::sync::atomic::Ordering;

use crate::host::HostState;

/// Tray ana döngüsü — Windows mesaj kuyruğu bu thread'de döner.
/// tray-icon crate winit/tao event loop gerektirir; en küçük çalışan kurulum
/// Windows makinesinde doğrulanacak.
pub fn run(state: Arc<HostState>, device_name: String) -> ! {
    // PIN'i tray menüsünden istendiğinde üretmek için PairingState::arm(ttl) kullanılır.
    // Tek kullanımlık, 120 sn ömürlü — macOS ile aynı güvenlik parametreleri.
    let _ = (&state, &device_name);
    loop {
        // placeholder: gerçek tray event loop burada olacak.
        // Uygulamanın çıkmasını engellemek için ana thread'i park et.
        std::thread::park();
        if state.stop.load(Ordering::Relaxed) {
            std::process::exit(0);
        }
    }
}

/// Eşleştirme PIN'ini MessageBox ile gösterir (Windows mesajı).
/// İlk bağlantı akışı: kullanıcı tray menüsünde "Eşleştirme kodu göster"e basar,
/// PIN üretilir ve bu diyalogda görünür.
#[cfg(windows)]
pub fn show_pin_messagebox(pin: &str) {
    use windows::Win32::UI::WindowsAndMessaging::{MB_ICONINFORMATION, MB_OK, MessageBoxW};
    use windows::core::w;
    let text: Vec<u16> = format!(
        "Riflo eşleştirme kodu: {pin}\n\nBu kodu bağlanmak isteyen cihaza girin.\nKod 2 dakika geçerlidir ve tek kullanımlıktır."
    )
    .encode_utf16()
    .chain(std::iter::once(0))
    .collect();
    unsafe {
        MessageBoxW(
            None,
            windows::core::PCWSTR(text.as_ptr()),
            w!("Riflo — Yeni cihaz ekle"),
            MB_OK | MB_ICONINFORMATION,
        );
    }
}
