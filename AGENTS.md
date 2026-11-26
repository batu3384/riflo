# Riflo — Agent Bilgi Tabanı

## Yapı (v5)

- `crates/` — Rust çekirdek (QUIC/iroh, kimlik/trust/pairing, protokol, Windows host). FFI: `crates/riflo-ffi` (+ `include/riflo.h`).
- `apps/apple/RifloCore` — FFI Swift sarmalayıcısı; `RifloMedia` — yakalama/kodlama/çözme/Metal/girdi enjeksiyonu.
- `apps/apple/RifloKit` — macOS + iOS ortak paket: `DeviceDirectory` (cihaz listesi), `RemoteSession` (oturum motoru), `UI/` (kütüphane, eşleştirme, oturum ekranları). `RifloTouch` jest motoru da burada.
- `apps/apple/RifloMac` — macOS uygulaması: `HostService` (bu Mac'e uzaktan erişim), `HostController` (yakalama hattı), menü çubuğu, `MainWindow`. `RifloE2EHarness` test host'u.
- `apps/apple/RifloIOSApp` — iOS kabuğu (xcodegen: `project.yml` değişince `xcodegen generate`).
- Test kancaları yalnızca `DebugAutomation.swift` dosyalarında (DEBUG); ürün ekranlarına test kodu koyma.
- Hedef: macOS 26 / iOS 26. iOS keşfi Bonjour (`BonjourDiscovery`), macOS keşfi Rust mDNS.

## Adversarial review ilerlemesi (2026-11-26, commit 4e7dc30 sonrası)

Tamamlanan fazlar:
- P0-1/2/3: Windows tray oturum uyarısı+onay, autostart tray toggle, cihaz bazlı oturum kesme (riflo_session_terminate_peer, loopback testli)
- P1-5: iOS arka plan sürekliliği (audio background mode + VideoPause — Metal arka planda ölümcül)
- P1-6: PNG pano uçtan uca (16MB toplam; tek çerçeve ~1MB, fazlası 0x03 parça, echo korumalı)
- P1-7: Mac sürükle-bırak zaten vardı; görsel vurgu eklendi
- P1-8: Gizlilik modu — PrivacyShield (CGShieldingWindowLevel siyah pencereler) + CaptureEngine.updateExclusions; istemci masaüstünü görmeye devam eder. Klavye engelleme YOK (event tap ayrı faz). Ayar: ThisMac > "Bağlantı sırasında ekranı karart"
- P1-9: iOS klavye kaydırması (keyboardWillChangeFrame → bottom padding)
- P2-10: fps tavanı 120 (host min(120,fpsCap); kalite profili runtime'da kısar; Dengeli=60 varsayılan değişmedi). İstemci caps maxFps=120
- P3-14: Bağlantı detay popover'ı (SessionStatsLabel tıklanabilir — yol/codec/çözünürlük/fps/rtt/ekran gecikmesi/kalite/ses)

P2-11 araştırma SONUCU: keskin metin için tek gerçek çözüm 4:4:4 chroma; VideoToolbox HEVC/H264 donanımı 4:4:4 encode DESTEKLEMİYOR (REXT/High444 yok). Jump Desktop bunu yazılım encoder ile yapıyor — CPU maliyeti büyük, ayrı mimari karar. Mevcut durum: Keskin profil bitrate tavanını kaldırıyor (ABR max 40Mbps). Yazılım x264/x265 yolu istenirse ayrı faz.

Açık büyük işler (devam planı, öncelik sıralı):
- P1-4: Windows host GERÇEK PC TESTİ — derleniyor, hiç çalıştırılmadı (tray, pairing, capture doğrulanmalı)
- Windows MFT runtime bitrate: ICodecAPI gerekli (atomikler yazılıyor ama encoder başlangıçta uygulanıyor — ABR Windows'ta kısmen etkisiz)
- P3-13: oturum içi sohbet (protokol mesajı + iki platform UI)
- P3-15: iPad yatay düzen testi + Cmd=Win klavye eşlemesi
- P3-16: Windows .ico/QR/installer/kod imzalama
- P4-18: Windows client (kontrol eden) — hiç başlanmadı
- P4-19: self-host relay dokümantasyonu
- P4-20: Windows servisi (kilit ekranı/UAC)
- P4-22: çoklu eşzamanlı oturum host'ta

Bilinen sınırlar (bilinçli):
- PrivacyShield: SCWindow eşleme yarışı var — kalkan pencereleri shareable content'e hemen düşmeyebilir; worst case kalkan exclude edilemez ve istemci siyah görür (görünür hata, sessiz hata değil)
- iOS UIScreen.main klavye hesabı deprecated ama çalışıyor; multiwindow iPad sahnesi için scene-based hesap gerekir

## P3-13 sohbet — TAMAM (commit 76dd14b)

Uçtan uca çalışıyor: protokol 0x09, FFI, client UI (iOS+macOS rozetli düğme), macOS host
menü çubuğu paneli. Windows host sessiz — bilinçli erteleme. ChatPanel RifloKit'te public,
messages+onSend closure alıyor; host HostService.ChatStore + HostChatWindow NSPanel kullanıyor.

## Faz durumu (2026-11-26, commit 32857c3 sonrası)

TAMAMLANANLAR (hepsi derlenmiş/test edilmiş, çoğu TestFlight 202611261740 + dist'te):
- P0 güvenlik üçlüsü, P1 tamamı (arka plan, PNG pano, sürükle-bırak, gizlilik modu, klavye kaydırma)
- P2-10 120fps, P2-11 araştırması (4:4:4 yazılım encoder ister — karar ertelendi)
- P3-13 sohbet uçtan uca (protokol 0x09 + FFI + iki platform UI + host panel; çift yön testli)
- P3-14 bağlantı detay popover'ı
- P3-16 kısmi: tray PNG simgesi+aktif nokta rozeti, QR pairing penceresi (qrwindow.rs owner-drawn),
  PIN reuse (U4). exe-ico GOMULDU (embed-resource+llvm-rc). KALDI: installer, kod imzalama
- P4-19 self-host relay: EndpointConfig.relay_url + RIFLO_RELAY_URL + docs/self-host-relay.md
- P4-18 Windows client v1: riflo.exe pair/connect — decode/render/input/pano/ses hepsi kablolu.
  HİÇ GERÇEK DONANIMDA ÇALIŞTIRILMADI. Bilinen v1 sınırları: cihaz listesi UI yok (peer id elle),
  runtime mem::forget, LAN auto-discovery yok
- MFT runtime bitrate + kesintisiz keyframe (ICodecAPI); fps runtime değişimi sınırı belgeli

AÇIK BÜYÜK İŞLER (sıradaki oturumlar için implementasyon planı):
- P4-22 çoklu oturum TAMAM (Mac fan-out ef77629 + Windows paylaşılan pipeline 047b0f5 + keyframe bitstream fix 7a547b3): AĞ KATMANI DOĞRULANDI — host_serves_two_concurrent_client_sessions
  testi yeşil (tek endpoint, 2 eşzamanlı oturum, byte-exact). Kalan iş yalnızca uygulama
  katmanı: Mac'te HostController.session→sessions[] fan-out (encoder callback'i tüm
  oturumlara send_video_frame), Windows'ta capture/encoder tekilleştirme (şu an her oturum
  kendi pipeline'ını kuruyor — 2× encode yükü). Tek capture+encoder → N session broadcast
  yeterli; input her iki oturumdan da kabul edilebilir (tek kullanıcı). Eski davranış notu:
  mevcut yapı tek capture→tek encoder→tek session. Fan-out için:
  encoder çıktısını session'lara çoğaltan broadcast katmanı gerekir (send_video_frame per-session,
  kareler Arc<Bytes> ile paylaşılabilir). Mac'te HostController tek session alanını Vec'ye çevirmek
  yetmez — EncodeEngine callback'i tek. Önce "ikinci bağlantı reddediliyor" UX'ini düzeltmek daha ucuz.
- P4-20 Windows servisi — TASARIM (uygulama PC-test ortamı gerektirir, kör yazılmamalı):
  Mimari (RustDesk/AnyDesk modeli): (1) riflo-service.exe SYSTEM olarak çalışır, sc.exe ile
  kurulur; (2) aktif console oturumunu WTSEnumerateSessions+WTSQueryUserToken ile bulur,
  CreateProcessAsUser ile kullanıcı oturumunda riflo.exe agent'ı başlatır/izler (çökerse
  yeniden); (3) UAC/kilit ekranı: input enjeksiyonu servis üzerinden — secure desktop'ta
  yalnızca SYSTEM+UIAccess enjekte edebilir; agent input'u named pipe ile servise iletir;
  (4) yakalama yine agent'ta kalır (GPU erişimi kullanıcı oturumunda). İlk dilim önerisi:
  yalnızca servis kurulumu + agent başlatma/izleme (oturum açılmadan LAN erişimi); UAC
  input piping sonraki dilim. Risk: hiçbiri PC olmadan doğrulanamaz — session-0 davranışı,
  token yetkileri, secure desktop ancak donanımda görülür. Bu yüzden P1-4 PC testi önce gelmeli.
- QR payload formati iOS scanner ile birebir dogrulandi (v=1&id&pin&ip&port, port=primary_udp_port)
- P1-4 PC testi: kullanıcı dist/windows/riflo.exe'yi çalıştıracak — İLK testte beklenecekler:
  SmartScreen uyarısı, tray simgesi, QR pairing akışı. Muhtemel sorunlar: COM init thread'leri,
  mDNS Windows firewall izni (ilk çalıştırmada izin diyaloğu çıkar — kabul edilmeli)
- iPad landscape + donanım klavye tekrar testi: fiziksel cihaz gerekir

## Doğrulama komutları

- iOS uçtan uca XCUITest:
  ```
  cd apps/apple/RifloIOSApp && xcodebuild test -project RifloIOSApp.xcodeproj \
    -scheme RifloIOSApp -destination 'platform=iOS Simulator,name=iPhone Duo' \
    -only-testing:RifloIOSAppUITests
  ```
  Önkoşul: harness mutlak yolla çalışıyor olmalı (kimliğini `/tmp/riflo-test-peer`, kodunu `/tmp/riflo-test-pin` dosyasına yazar) —
  `RIFLO_IDENTITY_MEMORY=1 /Users/batuhanyuksel/Documents/riflo/apps/apple/RifloMac/.build/debug/RifloE2EHarness --advertise`
  (relative path ile harness hiç doğmaz, test `TEST FAILED` olur — önce harness process/path kontrol et)

- Rust: `cargo test` (workspace), `cargo test -p riflo-ffi` (FFI suite ~10sn)
- macOS build: `cd apps/apple/RifloMac && RIFLO_RUST_PROFILE=debug swift build`
- Swift birim testleri: `cd apps/apple/RifloKit && swift test`, `cd apps/apple/RifloMedia && swift test`
- iOS paket derlemesi: `cd apps/apple/RifloKit && xcodebuild -scheme RifloKit -destination 'generic/platform=iOS Simulator' build`
- Paketleme: `scripts/package-macos-app.sh release` → `dist/Riflo.app` (yalnızca paketlenmiş app güvenilir test yüzeyi)

## Bilinen tuzaklar

- Yeni FFI sembolü eklenince `cargo build -p riflo-ffi` ile staticlib yenilenmeli, yoksa Swift "cannot find symbol" / link hatası
- macOS pencere capture koordinatları: capture = in-window + ~23px shadow padding
- CGEvent koordinat tıklaması click-through yüzünden güvenilmez — DEBUG kancalarını tercih et (macOS: `-uitest-hostmode`, `-uitest-autoapprove`, `-uitest-noapproval`, `-uitest-autoconnect`, `-uitest-remoteconnect`, `-uitest-badconnect`; iOS: `-uitest-autoconnect`, `-uitest-badconnect`)
- Öldürülen harness'ların Bonjour kayıtları ~2 dk "çevrimiçi" görünebilir (adres kaydı TTL 120 sn); testler cihazı kimlikle (`device-<peerId>`) seçer
- iPhone Duo simülatöründe ekran görüntüsü: `xcrun simctl io <udid> screenshot --display=1 dosya.png`
- Protokol fare tuşları: 0=sol, 1=sağ, 2=orta. Kaydırma birimi satır (istemciler pikseli satıra çevirir)
- cargo test flake: çalışan harness mDNS advertise'i loopback testlerini karıştırır — test öncesi harness'ı kapat

- (çözüldü) dosya teklifi flake'i: input testi merkez tap'i alert butonuna denk geliyordu — test bölümleri yeniden sıralandı (aa7b3db)
- Bundle kimlikleri: iOS `com.batuhanyuksel.riflo`, macOS `com.batuhanyuksel.riflo.mac`. Takım `7YVWLQPCG4` (otomatik imza). Paket betiği Developer ID sertifikası varsa onunla imzalar (`RIFLO_SIGN_IDENTITY` ile değiştirilebilir).
- Tasarım incelemesi için DEBUG `-uitest-demo` örnek cihazlar yükler (iki platform).
- iOS Info.plist anahtarları `project.yml` › `info.properties` içinde tutulur; xcodegen `Support/Info.plist`'i her üretimde yeniden yazar (elle eklenen anahtar kaybolur).
- iOS TestFlight: `scripts/testflight-ios.sh` (yalnızca .ipa → `dist/ios/Riflo.ipa`), `scripts/testflight-ios.sh upload` (App Store Connect'e yükler). Build numarası zaman damgası.
- Xcode arayüzü betikleri kısıtlı PATH ile çalıştırır; `Support/build-rust.sh` `~/.cargo/bin`'i kendisi ekler. GUI ortamını taklit: `env -i HOME="$HOME" PATH=/usr/bin:/bin xcodebuild …`
- Uzaktan eşleşme testi: `.build/debug/Riflo -uitest-remotepair` (harness'la yalnızca kimlik + kodla, IP'siz/relay yolu).

## Devam eden çalışma (onaylı plan, 2026-11-26)

Kullanıcı onaylı öncelik sırası (rapor: Windows hem kontrol edilen hem kontrol eden olacak, kişisel kullanım, "mühendislik harikası" kalite beklentisi):

1. **Windows uygulaması (BÜYÜK İŞ, başlanmadı)**: tray uygulaması — host (kontrol edilen) + client (kontrol eden). Kod+QR gösterimi, eşleştirme, `riflo-host-win` crate'i derleniyor ama hiç çalıştırılmadı. Windows makine yok; önce Rust tarafında scaffold + `cargo check --target x86_64-pc-windows-msvc` ile doğrula. UI için öneri: `tray-icon` crate + küçük native pencere ya da basit bir konsol/web UI. Windows servisi (kilit ekranı/UAC) ayrı faz — SendInput güvenli masaüstüne ulaşamaz, Ctrl+Alt+Del butonu servis olmadan beklenti yaratmamalı.
2. ~~Platformdan bağımsız metinler~~ ✅ yapıldı (commit bekliyor)
3. ~~M1 çift pencere, M3 unut onayı, i2 ⋯ düğmesi~~ ✅ yapıldı (commit bekliyor)
4. ~~M5 ağ değişimi tarayıcı tazeleme~~ ✅, ~~i3 44pt dokunma hedefleri~~ ✅, ~~i4 tutamaç ipucu~~ ✅ (commit bekliyor)
5. **YAPILMADI**: i1 işaretçi modu varsayılanı ayarlara (iOS Ayarlar'da dokunmatik/trackpad seçimi), i5 klavye açıkken görüntü kaydırma, M2 host'ta ikinci bağlantı reddedilince bilgilendirme

Commit bekleyen Apple değişiklikleri: PairingSheet/LibraryView metinleri, DeviceCard ⋯ menüsü + unut onayı (LibraryView), BonjourDiscovery restartBrowser+NWPathMonitor, SessionScreen+iOS 44pt+hint+AppStorage, MainWindow openWindow yorumu.

Doğrulama standardı: iOS build + swift test + mümkünse simülatör e2e. Sonra: commit → package-macos-app.sh → testflight-ios.sh upload. Kullanıcı Türkçe, terse cevap ister.

## Windows uygulaması implementasyon planı (continuation için)

**Hedef**: `crates/riflo-winapp` binary crate — hem host (kontrol edilen) hem client (kontrol eden). Kişisel kullanım, performans öncelikli.

**Mevcut hazır altyapı**:
- `riflo-host-win/src/session.rs`: capture→encode→net zinciri HAZIR (`run_capture_loop`, `InjectionBridge`, `MftEncoderControl`, `run_clipboard_loop`, `clipboard_apply_callback`). `net-session` feature'ı ile.
- `riflo-net`: `RifloEndpoint` (NetworkMode::Internet = iroh n0 relay), `PairingState::arm(ttl)` → PIN, `MdnsAdvertiser::start`, `HostSession::new`, trust policy.
- **Referans implementasyon**: `crates/riflo-ffi/src/` — macOS'un kullandığı host+client accept/connect akışının birebir aynısı Windows'ta Rust-native yazılacak (FFI katmanı gereksiz). Önce ffi'nin host.rs/client.rs akışını oku.

**Yapılacaklar sırası**:
1. `riflo-winapp` binary crate: identity yükle/üret (%APPDATA%/Riflo), endpoint kur (internet mode), mDNS advertise, pairing responder, accept loop → HostSession + run_capture_loop. UI'sız daemon olarak önce bu çalışmalı.
2. Tray: `tray-icon` crate. Menü: "Eşleştirme kodu göster" (PIN arm + MessageBoxW ile göster — windows-sys zaten bağımlılık), "Uzak erişim açık/kapalı", "Çıkış". QR sonradan.
3. Client tarafı (kontrol eden): ayrı pencere, video decode render — `D3D11Renderer` hazır. Bu büyük faz; host'tan sonra.
4. Derleme doğrulaması macOS'ta İMKANSIZ (ring cross-compile engeli — Cargo.toml'daki nota bak). Gerçek Windows makinede `cargo build --features net-session` ile doğrulanacak. Kullanıcının Windows PC'sinde Rust kurulumu gerekecek ya da cross-compile zinciri (cargo-xwin önerilir).
5. Kilit ekranı/UAC: SendInput ulaşamaz — Windows servisi ayrı faz. Ctrl+Alt+Del butonunu servis olmadan aktif etme.

**ÖNEMLİ**: TestFlight'taki build 2026112614xx, `directTouch` ayar toggle'ını İÇERMİYOR (commit sonrası yüklendi). Bir sonraki upload'a dahil olacak. i5 (klavye kaydırma) ve M2 (host ikinci-bağlantı bildirimi) hâlâ açık.

## riflo-winapp için toplanmış kesin API bilgisi (yeniden okumaya gerek yok)

**Host accept-loop kalıbı** (crates/riflo-ffi/src/lib.rs:372-470'ten birebir):
```
loop { endpoint.accept().await -> candidate
  peer = candidate.remote_peer()
  is_trusted = DevicePublicKey::from_bytes(peer.as_bytes()) -> trusted.contains(&key)
  trusted ise: require-approval politikası (oneshot channel, 30s timeout, policy AutoAccept|RequireApproval), onay sonrası conn_tx.send(candidate)
  değilse pairing.is_armed() ise: handle_pairing_connection(&candidate, &pairing, &trusted, &host_pub, &device_name).await
  ikisi de değilse candidate.close(1, b"untrusted")
}
```

**endpoint_with_identity** (ffi lib.rs:314-370): DeviceIdentity keyring'den (Windows'ta keyring crate Credential Manager'ı destekler — aynen kullanılabilir, service "ai.riflo", account "device-identity"). TrustedPeers::persistent rol başına ayrı: client "{account}-trusted", host "{account}-trusted-host" + tek seferlik legacy migration. PairingState::new(). TrustPolicy closure: trusted.contains || pairing.is_armed(). EndpointConfig::new(identity, network_mode, policy) → RifloEndpoint::bind (async).

**HostSession::new** (crates/riflo-net/src/session.rs:47) imzası:
```
HostSession::new(connection: RifloConnection, encoder: Arc<dyn EncoderControl>,
  input_callback: InputCallback, clipboard_callback: ClipboardCallback,
  fragment_payload: usize, monitor_callback: Box<dyn FnMut(u8) + Send>) -> Result<Self>
```
- candidate'dan RifloConnection'a nasıl geçildiği riflo-ffi'deki session accept kısmında (lib.rs ~514 sonrası, riflo_host_accept_session) — continuation'da orayı oku.
- encoder: Arc<MftEncoderControl> (riflo-host-win hazır); input_callback: InjectionBridge::handle'a bağlanır; clipboard_callback: clipboard_apply_callback(); capture: run_capture_loop(session, control, CaptureLoopConfig{output_index:0, initial_bitrate, initial_fps}, stop).

**InputCallback/ClipboardCallback tipleri**: riflo-net/src/session.rs başında tanımlı.

**Derleme**: cargo-xwin önerilir (`cargo install cargo-xwin`, sonra `cargo xwin check --target x86_64-pc-windows-msvc`). ring nedeniyle plain check çalışmaz. Alternatif: brew mingw-w64 + x86_64-pc-windows-gnu target.

**Tray**: `tray-icon` crate (tauri projesi, aktif bakımı var). PIN gösterimi v1: MessageBoxW (windows crate zaten bağımlılık).

## riflo-winapp durum (güncel)

✅ DOĞRULANDI: cargo-xwin zinciri çalışıyor; `cargo xwin build -p riflo-winapp --target x86_64-pc-windows-msvc --release` temiz derleniyor, statik CRT'li windows-subsystem riflo.exe üretiliyor (dist/windows/riflo.exe). Host daemon, mDNS duyurusu, tray menüsü (PIN göster/uzaktan erişim/çıkış), MessageBox PIN akışı, HKCU autostart hepsi yazılı ve derleniyor.

YAPILMAMIŞ / sonraki fazlar:
- Gerçek Windows PC'de hiç ÇALIŞTIRILMADI — runtime davranışı doğrulanmadı (tray event loop, pairing akışı, capture). İlk PC testi kritik.
- require-approval diyaloğu (şu an trusted peer'lar auto-accept; macOS varsayılanıyla aynı)
- WoL MAC adresi duyuruda None
- Gerçek .ico varlığı (şu an programatik düz kare)
- QR gösterimi
- Client (kontrol eden) fazı — hiç başlanmadı; D3D11Renderer hazır
- Windows servisi (oturum açılmadan erişim, UAC/kilit ekranı) — ayrı büyük faz
- Installer/imzalama — exe şu an imzasız, SmartScreen uyarısı çıkar

Derleme komutu: cargo xwin build -p riflo-winapp --target x86_64-pc-windows-msvc --release
