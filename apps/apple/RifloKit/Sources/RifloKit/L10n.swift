import RifloCore
import SwiftUI

/// In-app localization: Turkish source strings are the keys; the English
/// table maps them. Missing entries fall back to the source (Turkish),
/// so an untranslated string never crashes — it is caught by review instead.
public enum L10n {
    public static let defaultsKey = "riflo.language"

    /// Stored override: "system" | "tr" | "en".
    public static var preference: String {
        UserDefaults.standard.string(forKey: defaultsKey) ?? "system"
    }

    public static func setPreference(_ value: String) {
        UserDefaults.standard.set(value, forKey: defaultsKey)
    }

    /// Resolved active language after applying the system fallback.
    public static var active: String {
        switch preference {
        case "tr", "en": return preference
        default:
            let preferred = Locale.preferredLanguages.first ?? "en"
            return preferred.hasPrefix("tr") ? "tr" : "en"
        }
    }

    public static var isEnglish: Bool { active == "en" }

    /// Localized lookup for a Turkish source string.
    public static func s(_ source: String) -> String {
        guard isEnglish else { return source }
        return en[source] ?? source
    }

    /// printf-style variant for interpolated strings.
    public static func f(_ source: String, _ args: CVarArg...) -> String {
        String(format: s(source), arguments: args)
    }

    // MARK: - English table (key = Turkish source string)

    static let en: [String: String] = [
        // -- ortak / common
        "Vazgeç": "Cancel",
        "Tümü": "All",
        "Açık": "On",
        "Bağlan": "Connect",
        "Bağlanır": "Connecting",
        "Bağlantıyı kes": "Disconnect",
        "Gönder": "Send",
        "Yükle": "Upload",
        "Yukarı": "Up",
        "Ağ gecikmesi": "Network latency",
        "Kare hızı": "Frame rate",
        "Çözünürlük": "Resolution",
        "Bağlantı": "Connection",
        "Yerel ağ": "Local network",
        "İnternet": "Internet",
        "Çevrimiçi": "Online",
        "Uyandır": "Wake",
        "Uyandırma": "Wake up",
        "Tutamaç: kontrolleri açıp kapatır": "Handle: toggles the controls",
        // -- SettingsView
        "Oturum": "Session",
        "Dil": "Language",
        "Sistem": "System",
        "Uygulama dili": "App language",
        "Panoyu paylaş": "Share clipboard",
        "Kopyaladığınız metin ve görüntü karşı cihaza gider.": "Text and images you copy are sent to the remote device.",
        "Dokunmatik mod": "Touch mode",
        "Açıkken dokunduğunuz yer tıklanır. Kapalıyken parmak imleci kaydırır.": "When on, taps click where you touch. When off, your finger drags the cursor.",
        "Ağ": "Network",
        "Açıkken internet üzerinden bağlantı kurulmaz. Değişiklik uygulama yeniden açılınca geçerli olur.": "When on, connections over the internet are disabled. The change takes effect after restarting the app.",
        "Yalnızca yerel ağ": "Local network only",
        "Bu cihaz": "This device",
        "Uçtan uca şifreli. Yalnızca eşleştiğiniz cihazlar bağlanabilir; eşleştirme her cihaz için bir kez yapılır.": "End-to-end encrypted. Only paired devices can connect; pairing is done once per device.",
        "Kimlik henüz yok": "No identity yet",
        "Kopyalandı": "Copied",
        "Kimliği kopyala": "Copy identity",
        "Eşleşmiş cihazlar": "Paired devices",
        "Bu cihazın kontrol edebildiği cihazlar": "Devices this device can control",
        "Henüz eşleşmiş cihaz yok.": "No paired devices yet.",
        "Unutulan cihazla açık oturum kapanır.": "Active sessions with a forgotten device are closed.",
        "Karşı cihazda eşleştirme kodunu gösterin, sonra listeden ona dokunun.": "Show the pairing code on the other device, then tap it in the list.",
        "Unut": "Forget",
        "Cihaz unutulsun mu?": "Forget this device?",
        "%@ ile eşleşme kaldırılır. Açık oturum kapanır. Tekrar bağlanmak için karşı cihazda yeni bir eşleştirme kodu gerekir.": "The pairing with %@ will be removed and any active session will close. Reconnecting requires a new pairing code on the other device.",
        // -- LibraryView
        "Riflo başlatılamadı": "Riflo could not start",
        "%@ ile eşleşme kaldırılır. Tekrar bağlanmak için karşı cihazda yeni bir eşleştirme kodu gerekir.": "The pairing with %@ will be removed. Reconnecting requires a new pairing code on the other device.",
        "Tamam": "OK",
        "Cihazlarınız": "Your devices",
        "Başka ağdaki cihaza bağlan": "Connect to a device on another network",
        "Evden uzaktayken veya hücresel veride — QR ya da kimlikle, uçtan uca şifreli": "Away from home or on cellular — via QR or identity, end-to-end encrypted",
        "Yakında %d cihaz bulundu": "%d devices found nearby",
        "Yakında 1 cihaz bulundu": "1 device found nearby",
        "Ağ taranıyor": "Scanning the network",
        "Yakındaki cihazlar": "Nearby devices",
        "Yerel ağ taraması başlatılıyor…": "Starting local discovery…",
        "Yerel ağ taraması kullanılamıyor": "Local discovery is unavailable",
        "Ağ bağlantınızı ve Riflo’nun Yerel Ağ iznini kontrol edin. Kimlikle bağlanmayı da deneyebilirsiniz.": "Check your network connection and Riflo’s Local Network permission. You can still try connecting by ID.",
        "Kontrol etmek istediğiniz bilgisayarda Riflo’yu açın. Uzaktan erişimi etkinleştirin ve iki cihazın aynı ağda olduğundan emin olun.": "Open Riflo on the computer you want to control. Turn on remote access and make sure both devices are on the same network.",
        "%d cihaz · %d çevrimiçi": "%d devices · %d online",
        "1 cihaz · %d çevrimiçi": "1 device · %d online",
        "Yakında bulundu": "Found nearby",
        "Eşleşmek için dokunun": "Tap to pair",
        "Kayıtlı cihazlar": "Saved devices",
        "Bu filtrede cihaz yok.": "No devices in this filter.",
        "Tüm cihazları göster": "Show all devices",
        "Uyandırma paketi gönderildi. Cihaz açılırsa listede belirir.": "Wake packet sent. The device will appear in the list once it boots.",
        "Bu cihaz uzaktan uyandırılamıyor. Karşı Mac'te Riflo bir kez açıkken eşleşmiş olmalı.": "This device cannot be woken remotely. It must have been paired while Riflo was open on that Mac at least once.",
        "Cihazı unut": "Forget device",
        "Etkin": "Active",
        "Eşleş": "Pair",
        " · yerel ağ": " · local network",
        "Eşleştirme kodu sorar": "Asks for a pairing code",
        "Riflo hazırlanıyor…": "Riflo is starting…",
        "Cihaz kimliği anahtar zincirinden okunuyor. Bir izin penceresi açıldıysa \"Her Zaman İzin Ver\"i seçin.": "Reading the device identity from the keychain. If a permission dialog appeared, choose \"Always Allow\".",
        "Cihazlar aranıyor": "Searching for devices",
        "Kontrol etmek istediğiniz bilgisayarda Riflo'yu açıp uzaktan erişimi etkinleştirin; aynı Wi-Fi'deyse burada belirir. iPhone kontrol eden taraftır — karşı cihazın listesinde iPhone görünmez.": "Open Riflo on the computer you want to control and enable remote access; if you are on the same Wi-Fi it will appear here. The iPhone is the controlling side — it does not appear in the other device's list.",
        "Kontrol etmek istediğiniz bilgisayarda Riflo'yu açıp uzaktan erişimi etkinleştirin. Aynı ağdaysa burada kendiliğinden belirir.": "Open Riflo on the computer you want to control and enable remote access. If you are on the same network it will appear here automatically.",
        "Bilgisayarda Riflo › Uzaktan erişimi açın": "On the computer, open Riflo › Remote access",
        "Eşleştirme kodunu gösterin": "Show the pairing code",
        "Burada cihaza dokunup kodu girin": "Tap the device here and enter the code",
        // -- RemoteSession / DeviceDirectory
        "Akıcı": "Smooth",
        "Dengeli": "Balanced",
        "Keskin": "Sharp",
        "En fazla 8 Mb/s": "Up to 8 Mb/s",
        "En fazla 20 Mb/s · 60 kare": "Up to 20 Mb/s · 60 fps",
        "Bit hızı serbest · 30 kare": "Unlimited bitrate · 30 fps",
        "Cihaz yanıt vermedi. Karşı tarafta Riflo'nun açık ve uzaktan erişimin etkin olduğundan emin olun.": "The device did not respond. Make sure Riflo is open and remote access is enabled on the other side.",
        "Cihaza internet üzerinden ulaşılamadı. Karşı cihaz açık, uyanık ve çevrimiçi olmalı.": "The device could not be reached over the internet. It must be on, awake and online.",
        "Bağlantı kurulamadı.": "The connection could not be established.",
        "Bağlantı koptu.": "Connection lost.",
        "%@ alınıyor…": "Downloading %@…",
        "%@ indiriliyor…": "Downloading %@…",
        "İndirilemedi": "Download failed",
        "İndirilemedi: %@": "Download failed: %@",
        "%@ yükleniyor…": "Uploading %@…",
        "%@ gönderiliyor…": "Sending %@…",
        "%@ klasöre kondu": "%@ placed in the folder",
        "Yüklenemedi: %@": "Upload failed: %@",
        "%@ gönderildi": "%@ sent",
        "Gönderilemedi: %@": "Could not send: %@",
        "Mikrofon açılamadı": "Microphone could not be started",
        "Aktarım iptal edildi": "Transfer cancelled",
        "Dosya alınamadı": "The file could not be received",
        "Klasör açılamadı": "The folder could not be opened",
        "İndirilenler klasörüne kaydedildi": "Saved to the Downloads folder",
        "Dosyalar › Riflo klasörüne kaydedildi": "Saved to Files › Riflo",
        "alınıyor": "downloading",
        "yükleniyor": "uploading",
        "gönderiliyor": "sending",
        "Dosya ": "File ",
        "Yerel ağ taranamıyor. Yerel Ağ iznini kontrol edin.": "The local network cannot be scanned. Check the Local Network permission.",
        "Riflo henüz hazır değil.": "Riflo is not ready yet.",
        "Bu bir Riflo eşleştirme kodu değil.": "This is not a Riflo pairing code.",
        "Eşleştirme kodu geçersiz veya eski.": "The pairing code is invalid or outdated.",
        "Kod yanlış veya süresi dolmuş. Karşı cihazdaki güncel kodu girin.": "Wrong or expired code. Enter the current code shown on the other device.",
        "Cihaza ulaşılamadı. Aynı ağda ve Riflo'nun açık olduğundan emin olun.": "The device could not be reached. Make sure you are on the same network and Riflo is open.",
        "Eşleştirme başarısız oldu.": "Pairing failed.",
        // -- SessionChrome
        "%@ bağlanıyor…": "Connecting to %@…",
        "İnternet üzerinden — biraz sürebilir": "Over the internet — this may take a moment",
        "Karşı cihaz onay istiyorsa orada \"İzin Ver\"e basın.": "If the remote device asks for approval, press \"Allow\" there.",
        "Bağlantı yeniden kuruluyor…": "Reconnecting…",
        "Deneme %d/4": "Attempt %d/4",
        "Yeniden eşleştirme gerekli": "Re-pairing required",
        "Cihazlara dön": "Back to devices",
        "Kapat": "Close",
        "Görüntü durdu": "Video paused",
        "Bağlantı ve ses sürüyor. Uygulamaya dönünce görüntü devam eder.": "Connection and audio continue. Video resumes when you return to the app.",
        "Görüntü bekleniyor…": "Waiting for video…",
        "Görüntü alınamadı. Karşı cihazda ekran paylaşımını ve ekran kaydı izinlerini kontrol edin.": "No image was received. Check screen sharing and capture permissions on the other device.",
        "Karşı cihaz bağlantıyı onaylamadı.": "The other device did not approve the connection.",
        "Her bağlantıda onay gerekir": "Approval required every time",
        "Onaysız bağlanabilir": "Can connect without approval",
        "Onaysız bağlantıya izin ver": "Allow connections without approval",
        "Onaysız bağlantıya izin verilsin mi?": "Allow connections without approval?",
        "%@ bu bilgisayarı bağlantı başına onay almadan görebilir ve kontrol edebilir.": "%@ will be able to view and control this computer without asking each time.",
        "Erişim tercihi kaydedilemedi.": "Access preference could not be saved.",
        "Bağlantı detayları": "Connection details",
        "Ağ gecikmesi %.1f ms": "Network latency %.1f ms",
        "Aktarım ilerlemesi": "Transfer progress",
        "%d yüzde": "%d percent",
        "Windows kısayolları": "Windows shortcuts",
        "Mac kısayolları": "Mac shortcuts",
        // -- RifloError köprüsü (RifloCore L10n'e bağımlı olamaz; eşleme burada)
        "Geçersiz bağlantı bilgisi — cihaz kimliğini kontrol edin": "Invalid connection details — check the device identity",
        "Cihaz kimliği geçersiz veya ağda çözümlenemedi": "The device identity is invalid or could not be resolved on the network",
        "Cihaza ulaşılamadı — çevrimdışı olabilir veya ağ bağlantınızı kontrol edin": "The device could not be reached — it may be offline or your network connection may be the problem",
        "Bağlantı karşı tarafça kapatıldı": "The connection was closed by the remote side",
        "Karşı cihaz bu cihazı tanımıyor — yeniden eşleştirme gerekli. Eşleştirme kaydı temizlendi; cihaza dokunup yeni kod ile tekrar eşleştirin.": "The remote device does not recognize this device — re-pairing is required. The pairing record was cleared; tap the device and pair again with a new code.",
        "Beklenmeyen hata (kod %d)": "Unexpected error (code %d)",
        // -- aktarım satırları
        "%@ — bağlantı koptu": "%@ — connection lost",
        "%@ aktarımı iptal edildi": "Transfer of %@ was cancelled",
        "%@ alınamadı": "Could not receive %@",
        "Dosya": "File",
        "+%d aktarım": "+%d more",
        "indiriliyor": "downloading",
        "Ev": "Home",
        // -- macOS host izin hataları
        "Uzak kontrol olayı sisteme uygulanamadı.": "The remote control event could not be applied by the system.",
        "Uzak kontrol çalışmıyor. Sistem Ayarları › Gizlilik › Erişilebilirlik iznini verin.": "Remote control is not working. Grant the Accessibility permission in System Settings › Privacy & Security.",
        "Uzak kontrol çalışmıyor. macOS olay gönderme iznini verin.": "Remote control is not working. Grant macOS event-posting permission.",
        "Metin gönder…": "Send text…",
        "Kısayollar": "Shortcuts",
        "Metin gönder": "Send text",
        "Yazdığınız metin, imlecin bulunduğu yere tuş tuş yazılır. Parola alanlarında da çalışır.": "The text you enter is typed key by key wherever the cursor is. It works in password fields too.",
        "Ekran": "Display",
        "Ekran %d · %d×%d": "Display %d · %d×%d",
        "Sesi kapat": "Mute audio",
        "Yalnızca izle (kontrol etme)": "View only (no control)",
        "Dosya alınsın mı?": "Accept file?",
        "%@ \"%@\" dosyasını gönderiyor (%@).": "%@ is sending you \"%@\" (%@).",
        "Kalite": "Quality",
        "Ses": "Audio",
        "Karşı tarafla yazışın": "Chat with the remote side",
        "Mesajlar uçtan uca şifreli gider.": "Messages travel end-to-end encrypted.",
        "Tekrar dene": "Try again",
        "Metin": "Text",
        "Sonunda Enter'a bas": "Press Enter at the end",
        "Kabul": "Accept",
        "Yol": "Path",
        "Ekran gecikmesi": "Screen latency",
        "Mesaj": "Message",
        "Sohbet": "Chat",
        // -- iOS root tabs
        "Cihazlar": "Devices",
        "Ayarlar": "Settings",
        // -- PairingSheet
        "%@ ile eşleş": "Pair with %@",
        "O cihazda Riflo'da görünen 6 haneli eşleştirme kodunu girin.": "Enter the 6-digit pairing code shown in Riflo on that device.",
        "Eşleş ve bağlan": "Pair and connect",
        "Uzaktaki cihaza bağlan": "Connect to a remote device",
        "Farklı ağdaki cihazlar için — uçtan uca şifreli": "For devices on other networks — end-to-end encrypted",
        "Karşı cihazın ekranındaki QR kodu tara": "Scan the QR code on the other device's screen",
        "Karşı bilgisayarda Riflo'da görünen cihaz kimliğini yapıştırın. İlk bağlantıda oradaki eşleştirme kodunu da girin; sonraki bağlantılarda kod gerekmez.": "Paste the device identity shown in Riflo on the other computer. On the first connection also enter the pairing code shown there; later connections do not need a code.",
        "Cihaz kimliği (64 karakter)": "Device identity (64 characters)",
        "Eşleştirme kodu": "Pairing code",
        // -- SessionScreen iOS
        "Dosya seçilemedi. Tekrar deneyin.": "The file could not be selected. Try again.",
        "Sesi aç": "Unmute",
        "Kontrolleri gizle": "Hide controls",
        "Kontrolleri gizler; geri getirmek için ekranın sağ üst köşesine dokunun": "Hides the controls; tap the top-right corner of the screen to bring them back",
        "Klavyeyi gizle": "Hide keyboard",
        "Klavyeyi göster": "Show keyboard",
        "Yazılım klavyesini açar; yazdıklarınız uzak bilgisayara gider": "Opens the software keyboard; what you type goes to the remote computer",
        "Mikrofonu kapat": "Mute microphone",
        "Mikrofonu aç": "Unmute microphone",
        "Sesiniz karşı bilgisayarın hoparlöründen duyulur": "Your voice is heard from the remote computer's speakers",
        "Dosyalar": "Files",
        "Uzak klasörlere bakın, indirin veya seçilen klasöre yükleyin": "Browse remote folders, download files or upload into the selected folder",
        "Dosya gönder": "Send file",
        "Bu cihazdan uzak bilgisayara dosya aktarır": "Transfers a file from this device to the remote computer",
        "Ekrana sığdır": "Fit to screen",
        "Dokunmatik mod (trackpad'e geç)": "Touch mode (switch to trackpad)",
        "Trackpad modu (dokunmatiğe geç)": "Trackpad mode (switch to touch)",
        "Dokunmatik: dokunduğunuz yere tıklanır": "Touch: taps click where you touch",
        "Trackpad: parmağınızla imleci kaydırın": "Trackpad: drag the cursor with your finger",
        "Kontrolleri göster": "Show controls",
        "Sol ok": "Left arrow",
        "Yukarı ok": "Up arrow",
        "Aşağı ok": "Down arrow",
        "Sağ ok": "Right arrow",
        // -- SessionView macOS
        "Bırakınca karşıya gönderilir": "Dropped files are sent to the remote side",
        "Dosya gönderilemedi": "The file could not be sent",
        "Farklı ağ üzerinden uçtan uca şifreli bağlantı": "End-to-end encrypted connection over another network",
        "Uzak klasörlere bak, indir veya bu klasöre yükle": "Browse remote folders, download or upload into this folder",
        "Dosya gönder (ya da dosyayı görüntünün üstüne bırakın)": "Send file (or drop a file onto the video)",
        "Sistem kısayolları ve metin gönderme": "System shortcuts and text sending",
        // -- Theme / KeyText
        "Yakında · eşleşmemiş": "Nearby · not paired",
        "Son bağlantı %@": "Last connected %@",
        "İnternet üzerinden": "Over the internet",
        "Çevrimdışı": "Offline",
        "Uygulama değiştir (⌘⇥)": "App switcher (⌘⇥)",
        "Masaüstünü göster": "Show desktop",
        "Ekran görüntüsü (⌘⇧4)": "Screenshot (⌘⇧4)",
        "Uygulamadan çıkmaya zorla": "Force quit app",
        "Ekranı kilitle": "Lock screen",
        "Görev Yöneticisi": "Task Manager",
        "Pencere değiştir (Alt+Tab)": "Switch window (Alt+Tab)",
        "Başlat menüsü": "Start menu",
        // -- RifloMac
        "Uzaktan erişim kapalı": "Remote access is off",
        "Kimlikle bağlan": "Connect by ID",
        "%d cihaz bağlı": "%d devices connected",
        "İzin bekleniyor": "Waiting for permission",
        "Bağlantılara hazır": "Ready for connections",
        "Uzaktan erişim başlatılamadı: %@": "Remote access could not start: %@",
        "Çok fazla yanlış deneme. Bu pencere bitene kadar yeni kod yok.": "Too many wrong attempts. No new code until this window expires.",
        "Eşleştirme kodu üretilemedi.": "The pairing code could not be generated.",
        "Oturum açılışı ayarlanamadı. Uygulamayı Uygulamalar klasörüne taşıyıp tekrar deneyin.": "Login item could not be configured. Move the app to the Applications folder and try again.",
        "Tüm bağlantıları kes": "Disconnect all",
        "Uzaktan erişim": "Remote access",
        "Riflo'yu aç": "Open Riflo",
        "Çıkış": "Quit",
        "Uzaktan erişim kapalı — iPhone ve diğer cihazlar bu Mac'i göremez. Açtığınızda yalnızca eşleştirdiğiniz cihazlar bağlanabilir.": "Remote access is off — iPhones and other devices cannot see this Mac. When you turn it on, only paired devices can connect.",
        "Uzaktan erişimi aç": "Turn on remote access",
        "Bağlantı isteği": "Connection request",
        "%@ bu Mac'i görmek ve kontrol etmek istiyor.": "%@ wants to see and control this Mac.",
        "Reddet": "Decline",
        "İzin Ver": "Allow",
        "\"%@\" (%@) İndirilenler klasörüne kaydedilsin mi?": "Save \"%@\" (%@) to the Downloads folder?",
        "Bu cihaz şu anda uzaktan kontrol ediliyor": "This device is being controlled right now",
        "İzinler": "Permissions",
        "macOS, ekranın paylaşılması ve uzaktan kontrol için iki izin ister.": "macOS requires two permissions for screen sharing and remote control.",
        "Ekran Kaydı": "Screen Recording",
        "Ekran görüntüsünü karşı cihaza göndermek için": "To send the screen image to the remote device",
        "Erişilebilirlik": "Accessibility",
        "Karşı cihazın fare ve klavyesini bu Mac'e uygulamak için": "To apply the remote device's mouse and keyboard on this Mac",
        "Yeni cihaz ekle": "Add a new device",
        "iPhone, iPad veya başka bir Mac'te Riflo'yu açın, bu Mac'e dokunun ve kodu girin. Her cihaz bir kez eşleşir.": "Open Riflo on an iPhone, iPad or another Mac, tap this Mac and enter the code. Each device pairs once.",
        "Kod tek kullanımlık; kullanılınca ya da 2 dakikada yenilenir.": "The code is single-use; it renews when used or after 2 minutes.",
        "Eşleştirme kodu göster": "Show pairing code",
        "Başka ağdan bağlanma": "Connecting from another network",
        "Kapalı — Ayarlar'da \"Yalnızca yerel ağ\" açık. İnternet üzerinden bağlantı kurulmaz.": "Off — \"Local network only\" is enabled in Settings. No connections over the internet.",
        "İnternet üzerinden uçtan uca şifreli bağlantı. Doğrudan bağlantı kurulamazsa şifreli röle kullanılır; röle içeriği göremez.": "End-to-end encrypted connection over the internet. If a direct connection cannot be established, an encrypted relay is used; the relay cannot see the content.",
        "Diğer cihazda: Riflo › Uzaktaki cihaza bağlan › bu kimliği yapıştırın. Daha önce eşleşmediyseniz yukarıdaki kodu da girin.": "On the other device: Riflo › Connect to a remote device › paste this identity. If you have not paired before, also enter the code above.",
        "Bu Mac'e bağlanabilen cihazlar": "Devices that can connect to this Mac",
        "Bu cihazı kontrol edebilen cihazlar": "Devices allowed to control this device",
        "Adsız cihaz": "Unnamed device",
        "Erişimi kaldır": "Remove access",
        "Seçenekler": "Options",
        "Mac açılınca Riflo'yu başlat": "Start Riflo when the Mac boots",
        "Mac yeniden başlasa da uzaktan erişim kendiliğinden açılır.": "Remote access turns itself on even after the Mac restarts.",
        "Her bağlantıda onay iste": "Ask for approval on every connection",
        "Eşleşmiş cihazlar bile bağlanmadan önce burada onay bekler.": "Even paired devices wait for approval here before connecting.",
        "Bağlantı bitince ekranı kilitle": "Lock the screen when the session ends",
        "Bağlantı sırasında ekranı karart": "Blank the screen during sessions",
        "Uzak istemci masaüstünü görmeye devam eder; bu Mac'in ekranında yalnızca siyah görünür": "The remote client keeps seeing the desktop; this Mac's screen shows only black",
        "Mac'i uyanık tut": "Keep the Mac awake",
        "Uzaktan erişim açıkken Mac boşta uyumaz; internetten bağlanabilmek için gerekli. Ekran yine kapanır.": "While remote access is on, the Mac does not sleep when idle; required for internet connections. The display still turns off.",
        "Cihaz kimliği": "Device identity",
        "Uzaktan erişim açılınca oluşur": "Created when remote access turns on",
        "Kopyala": "Copy",
        "İzin ver": "Allow",
        "Keskin görüntü açılamadı. Dengeli görüntüye dönüldü.": "Sharp mode could not be enabled. Switched back to balanced video.",
        "Ekran yakalanamadı. Sistem Ayarları › Gizlilik › Ekran Kaydı iznini kontrol edin.": "The screen could not be captured. Check System Settings › Privacy › Screen Recording permission.",
        "Keskin mod işlemciyi aştı. Dengeli görüntüye dönüldü.": "Sharp mode exceeded the processor budget. Switched back to balanced video.",
        "Ekran değiştirilemedi: %@": "The display could not be changed: %@",
        "host başlatılmadı": "host not started",
        "Bağlantı kurulamadı": "Connection failed",
        "Cihaz eylemleri": "Device actions",
        "Görüntü kalitesi": "Video quality",
        "Oturum seçenekleri": "Session options",
        "Mac": "Mac",
        "Windows": "Windows",
        // -- hotfix: hardcoded kalan dizgiler
        "Bu Mac": "This Mac",
        "Bu Mac'i iPhone'dan kontrol edin": "Control this Mac from your iPhone",
        "Bitti": "Done",
        "Sohbet…": "Chat…",
        "Sohbet… (%d yeni)": "Chat… (%d new)",
        "Yeni cihaz ekle…": "Add a new device…",
        "Gelen dosya": "Incoming file",
        "Kaydet": "Save",
        "Tam ekran": "Full screen",
        "Tam ekran (⌃⌘F)": "Full screen (⌃⌘F)",
        "Bilgisayar": "Computer",
        "Bilinmeyen cihaz": "Unknown device",
        "QR kodu tara": "Scan QR code",
        "ya da kimlikle": "or use an identity",
        "riflo-dosya": "riflo-file",
        // yüzde işareti Türkçede sayının önünde (%42), İngilizcede arkasında (42%)
        "%@ · %%%d": "%@ · %d%%",
    ]
}

extension RifloError {
    /// `userFacingMessage`'in yerelleştirilmiş karşılığı — Türkçe kaynak
    /// dizgeler L10n tablosundan çözülür; RifloCore L10n'e bağımlı olamadığı
    /// için eşleme burada yapılır. `operationFailed` metni aynen geçer.
    public var localizedMessage: String {
        switch self {
        case .invalidArgument:
            return L10n.s("Geçersiz bağlantı bilgisi — cihaz kimliğini kontrol edin")
        case .internalError:
            return L10n.s("Cihaz kimliği geçersiz veya ağda çözümlenemedi")
        case .networkError:
            return L10n.s("Cihaza ulaşılamadı — çevrimdışı olabilir veya ağ bağlantınızı kontrol edin")
        case .closed:
            return L10n.s("Bağlantı karşı tarafça kapatıldı")
        case .untrustedByHost:
            return L10n.s("Karşı cihaz bu cihazı tanımıyor — yeniden eşleştirme gerekli. Eşleştirme kaydı temizlendi; cihaza dokunup yeni kod ile tekrar eşleştirin.")
        case .approvalNotGranted:
            return L10n.s("Karşı cihaz bağlantıyı onaylamadı.")
        case .unknown(let code):
            return L10n.f("Beklenmeyen hata (kod %d)", code)
        case .operationFailed(let message):
            return L10n.s(message)
        }
    }
}

/// Self-reactive localized text: re-renders when the language changes.
public struct LT: View {
    @AppStorage(L10n.defaultsKey) private var language = "system"
    private let source: String
    private let args: [CVarArg]

    public init(_ source: String, _ args: CVarArg...) {
        self.source = source
        self.args = args
    }

    public var body: some View {
        // okunmazsa SwiftUI dil değişiminde bu görünümü tazelemez
        let _ = language
        if args.isEmpty {
            Text(L10n.s(source))
        } else {
            Text(String(format: L10n.s(source), arguments: args))
        }
    }
}

/// View re-render helper for screens that build strings programmatically:
/// add `@ObservedObject private var l10n = LanguageObserver.shared` or simply
/// read this in body so language flips refresh the view.
@MainActor
public final class LanguageObserver: ObservableObject {
    public static let shared = LanguageObserver()
    @Published public private(set) var active: String = L10n.active

    private init() {
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                let now = L10n.active
                if self?.active != now { self?.active = now }
            }
        }
    }
}
