//! In-app language: Turkish source strings are the keys; English table maps
//! them. Missing entries fall back to the source. Preference lives in
//! `%APPDATA%\Riflo\language.txt` ("system" | "tr" | "en"), default system.

use std::sync::atomic::{AtomicU8, Ordering};

// 0 = system, 1 = tr, 2 = en
static PREF: AtomicU8 = AtomicU8::new(0);

pub fn load() {
    let path = config_path();
    if let Ok(value) = std::fs::read_to_string(&path) {
        set_pref(match value.trim() {
            "tr" => 1,
            "en" => 2,
            _ => 0,
        });
    }
}

pub fn pref() -> u8 {
    PREF.load(Ordering::Relaxed)
}

pub fn set_pref(value: u8) {
    PREF.store(value, Ordering::Relaxed);
}

pub fn persist_pref(value: u8) {
    set_pref(value);
    let path = config_path();
    if let Some(dir) = path.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let _ = std::fs::write(path, match value {
        1 => "tr",
        2 => "en",
        _ => "system",
    });
}

pub fn is_en() -> bool {
    match pref() {
        1 => false,
        2 => true,
        _ => system_is_english(),
    }
}

/// Windows'un varsayılan UI dili — GetUserDefaultUILanguage birincil alt dil etiketi.
#[cfg(windows)]
fn system_is_english() -> bool {
    use windows::Win32::Globalization::GetUserDefaultUILanguage;
    unsafe {
        let lang = GetUserDefaultUILanguage();
        // birincil dil alt etiketi: alt 10 bit — 0x09 = İngilizce, 0x1f = Türkçe
        let primary = lang & 0x3ff;
        primary != 0x1f // Türkçe değilse İngilizce say (macOS ile aynı fallback)
    }
}

#[cfg(not(windows))]
fn system_is_english() -> bool {
    true
}

fn config_path() -> std::path::PathBuf {
    let base = std::env::var("APPDATA").unwrap_or_else(|_| ".".into());
    std::path::PathBuf::from(base).join("Riflo").join("language.txt")
}

/// Localized lookup — the source string is the Turkish key.
pub fn s(source: &str) -> String {
    if !is_en() {
        return source.to_string();
    }
    en(source).unwrap_or(source).to_string()
}

/// `{count}` yer tutuculu kalıplar için.
pub fn f(template: &str, count: usize) -> String {
    s(template).replace("{count}", &count.to_string())
}

/// İki sayılı kalıplar ("%d cihaz · %d çevrimiçi" tarzı) — {a} {b} yer tutuculu.
pub fn f2(template: &str, a: usize, b: usize) -> String {
    s(template)
        .replace("{a}", &a.to_string())
        .replace("{b}", &b.to_string())
}

fn en(key: &str) -> Option<&'static str> {
    Some(match key {
        // -- ortak
        "Cihazlar" => "Devices",
        "6 haneli kod gerekli" => "6-digit code required",
        "Adsız cihaz" => "Unnamed device",
        "Bağlanılıyor…" => "Connecting…",
        "Bitti" => "Done",
        "Bu PC şu anda uzaktan kontrol ediliyor" => "This PC is being controlled remotely",
        "Diğer cihazda: Riflo › Uzaktaki cihaza bağlan › bu kimliği yapıştırın." => "On the other device: Riflo › Connect to a remote device › paste this identity.",
        "Eşleşme tamamlandı" => "Pairing complete",
        "Eşleşmemiş cihaz için 6 haneli kod gerekli" => "Unpaired devices require a 6-digit code",
        "Eşleşmiş cihazlar" => "Paired devices",
        "Eşleştiriliyor…" => "Pairing…",
        "Karşı cihazda eşleştirme kodunu gösterin, sonra listeden ona dokunun." => "Show the pairing code on the other device, then tap it in the list.",
        "Karşı cihazın kimliğini ve eşleştirme kodunu girin" => "Enter the other device's identity and pairing code",
        "Kimlik" => "Identity",
        "Kod" => "Code",
        "Kod cihazın Bu PC sayfasında ya da tepsi menüsünde gösterilir" => "The code is shown on the device's This PC page or in the tray menu",
        "Kök" => "Root",
        "Monitör" => "Display",
        "Oturum açıkken bu PC'nin ekranında siyah perde görünür; uzaktan görüntü etkilenmez." => "While a session is active, a black shield appears on this PC's screen; the remote view is unaffected.",
        "Oturum kapandı" => "Session ended",
        "Oturum kontrolleri" => "Session controls",
        "Oturumu kapat" => "End session",
        "PC yeniden başlasa da uzaktan erişim kendiliğinden açılır." => "Remote access starts automatically even after the PC restarts.",
        "Pencereyi aç" => "Open window",
        "Riflo hazırlanıyor…" => "Riflo is starting…",
        "Sohbet" => "Chat",
        "Unut" => "Forget",
        "Unutulan cihazla açık oturum kapanır." => "Active sessions with a forgotten device are closed.",
        "Uzak dosyalar" => "Remote files",
        "‹ Geri" => "‹ Back",
        "Vazgeç" => "Cancel",
        "Tümü" => "All",
        "Açık" => "On",
        "Bağlan" => "Connect",
        "Bağlanır" => "Connecting",
        "Bağlantıyı kes" => "Disconnect",
        "Gönder" => "Send",
        "Yükle" => "Upload",
        "Yukarı" => "Up",
        "Tamam" => "OK",
        "Kapat" => "Close",
        "Kopyala" => "Copy",
        "Kopyalandı" => "Copied",
        "Yerel ağ" => "Local network",
        "İnternet" => "Internet",
        "Çevrimiçi" => "Online",
        "Çevrimdışı" => "Offline",
        "Mac" => "Mac",
        "Windows" => "Windows",
        // -- SettingsView
        "Ayarlar" => "Settings",
        "Oturum" => "Session",
        "Dil" => "Language",
        "Sistem" => "System",
        "Uygulama dili" => "App language",
        "Arayüz metinlerinin dili." => "The language of the interface texts.",
        "Panoyu paylaş" => "Share clipboard",
        "Kopyaladığınız metin ve görüntü karşı cihaza gider." => "Text and images you copy are sent to the remote device.",
        "Ağ" => "Network",
        "Açıkken internet üzerinden bağlantı kurulmaz. Değişiklik uygulama yeniden açılınca geçerli olur." => "When on, connections over the internet are disabled. The change takes effect after restarting the app.",
        "Yalnızca yerel ağ" => "Local network only",
        "Bu cihaz" => "This device",
        "Uçtan uca şifreli. Yalnızca eşleştiğiniz cihazlar bağlanabilir; eşleştirme her cihaz için bir kez yapılır." => "End-to-end encrypted. Only paired devices can connect; pairing is done once per device.",
        "Kimliği kopyala" => "Copy identity",
        "Windows ile başlat" => "Start with Windows",
        "Windows açılınca Riflo'yu başlat" => "Start Riflo when Windows boots",
        "Uzaktan erişim kendiliğinden açılır." => "Remote access turns itself on automatically.",
        // -- LibraryView
        "Cihazlarınız" => "Your devices",
        "Başka ağdaki cihaza bağlan" => "Connect to a device on another network",
        "Evden uzaktayken veya hücresel veride — QR ya da kimlikle, uçtan uca şifreli" => "Away from home or on cellular — via QR or identity, end-to-end encrypted",
        "Yakında {count} cihaz bulundu" => "{count} devices found nearby",
        "Ağ taranıyor" => "Scanning the network",
        "cihaz" => "devices",
        "çevrimiçi" => "online",
        "Yakında bulundu" => "Found nearby",
        "Eşleşmek için dokunun" => "Tap to pair",
        "Kayıtlı cihazlar" => "Saved devices",
        "Etkin" => "Active",
        "Eşleş" => "Pair",
        " · yerel ağ" => " · local network",
        "Yakında cihaz aranıyor" => "Searching for nearby devices",
        "Aynı ağda Riflo açık olan cihazlar burada belirir" => "Devices on the same network with Riflo open appear here",
        "İsimsiz cihaz" => "Unnamed device",
        "Hazır · Yerel ağ" => "Ready · Local network",
        "Yakında · eşleşmemiş" => "Nearby · not paired",
        "İnternet üzerinden" => "Over the internet",
        // -- ThisPC (ThisMacView karşılığı)
        "Bu PC" => "This PC",
        "Bu PC paylaşımda" => "This PC is being shared",
        "Uzaktan masaüstü" => "Remote desktop",
        "Uzaktan erişim kapalı" => "Remote access is off",
        "Bağlantılara hazır" => "Ready for connections",
        "Kontrol eden yok" => "No one is controlling",
        "Tüm bağlantıları kes" => "Disconnect all",
        "Yeni cihaz ekle" => "Add a new device",
        "iPhone, iPad veya başka bir bilgisayarda Riflo'yu açın, bu PC'ye dokunun ve kodu girin. Her cihaz bir kez eşleşir." => "Open Riflo on an iPhone, iPad or another computer, tap this PC and enter the code. Each device pairs once.",
        "Eşleştirme kodu göster" => "Show pairing code",
        "Kod tek kullanımlık; kullanılınca ya da 2 dakikada yenilenir." => "The code is single-use; it renews when used or after 2 minutes.",
        "Başka ağdan bağlanma" => "Connecting from another network",
        "İnternet üzerinden uçtan uca şifreli bağlantı. Doğrudan bağlantı kurulamazsa şifreli röle kullanılır; röle içeriği göremez." => "End-to-end encrypted connection over the internet. If a direct connection cannot be established, an encrypted relay is used; the relay cannot see the content.",
        "Diğer cihazda Riflo › Uzaktaki cihaza bağlan › bu kimliği yapıştırın." => "On the other device: Riflo › Connect to a remote device › paste this identity.",
        "Bu PC'ye bağlanabilen cihazlar" => "Devices that can connect to this PC",
        "Henüz eşleşmiş cihaz yok." => "No paired devices yet.",
        "Erişimi kaldır" => "Remove access",
        "Seçenekler" => "Options",
        "Uzaktan erişim" => "Remote access",
        "Her bağlantıda onay iste" => "Ask for approval on every connection",
        "Eşleşmiş cihazlar bile bağlanmadan önce burada onay bekler." => "Even paired devices wait for approval here before connecting.",
        "Bağlantı sırasında ekranı karart" => "Blank the screen during sessions",
        "Uzak istemci masaüstünü görmeye devam eder; bu PC'nin ekranında yalnızca siyah görünür" => "The remote client keeps seeing the desktop; this PC's screen shows only black",
        "Çıkış" => "Quit",
        // -- PairingSheet / ConnectById
        "ile eşleş" => "Pair with",
        "O cihazda Riflo'da görünen 6 haneli eşleştirme kodunu girin." => "Enter the 6-digit pairing code shown in Riflo on that device.",
        "Eşleş ve bağlan" => "Pair and connect",
        "Uzaktaki cihaza bağlan" => "Connect to a remote device",
        "Farklı ağdaki cihazlar için — uçtan uca şifreli" => "For devices on other networks — end-to-end encrypted",
        "Karşı bilgisayarda Riflo'da görünen cihaz kimliğini yapıştırın. İlk bağlantıda oradaki eşleştirme kodunu da girin; sonraki bağlantılarda kod gerekmez." => "Paste the device identity shown in Riflo on the other computer. On the first connection also enter the pairing code shown there; later connections do not need a code.",
        "Cihaz kimliği (64 karakter)" => "Device identity (64 characters)",
        "Eşleştirme kodu" => "Pairing code",
        "Kod yanlış veya süresi dolmuş. Karşı cihazdaki güncel kodu girin." => "Wrong or expired code. Enter the current code shown on the other device.",
        "Eşleştirme başarısız oldu." => "Pairing failed.",
        "Cihaza ulaşılamadı. Aynı ağda ve Riflo'nun açık olduğundan emin olun." => "The device could not be reached. Make sure you are on the same network and Riflo is open.",
        // -- oturum
        "Akıcı" => "Smooth",
        "Dengeli" => "Balanced",
        "Keskin" => "Sharp",
        "Kalite" => "Quality",
        "Ses" => "Audio",
        "Ekran" => "Display",
        "Bağlantı koptu." => "Connection lost.",
        "Bağlantı kurulamadı." => "The connection could not be established.",
        "Karşı tarafla yazışın" => "Chat with the remote side",
        "Mesajlar uçtan uca şifreli gider." => "Messages travel end-to-end encrypted.",
        // -- dosyalar
        "Dosyalar" => "Files",
        "Uzak klasörlere bakın, indirin veya seçilen klasöre yükleyin" => "Browse remote folders, download files or upload into the selected folder",
        "İndirilenler klasörüne kaydedildi" => "Saved to the Downloads folder",
        _ => return None,
    })
}

/// webui icin string tabanli tercih API'si.
pub fn save_preference(lang: &str) {
    persist_pref(match lang {
        "tr" => 1,
        "en" => 2,
        _ => 0,
    });
}

pub fn preference() -> String {
    match pref() {
        1 => "tr".to_string(),
        2 => "en".to_string(),
        _ => "system".to_string(),
    }
}
