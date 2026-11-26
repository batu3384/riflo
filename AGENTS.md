# Riflo — Agent Bilgi Tabanı

## Yapı (v5)

- `crates/` — Rust çekirdek (QUIC/iroh, kimlik/trust/pairing, protokol, Windows host). FFI: `crates/riflo-ffi` (+ `include/riflo.h`).
- `apps/apple/RifloCore` — FFI Swift sarmalayıcısı; `RifloMedia` — yakalama/kodlama/çözme/Metal/girdi enjeksiyonu.
- `apps/apple/RifloKit` — macOS + iOS ortak paket: `DeviceDirectory` (cihaz listesi), `RemoteSession` (oturum motoru), `UI/` (kütüphane, eşleştirme, oturum ekranları). `RifloTouch` jest motoru da burada.
- `apps/apple/RifloMac` — macOS uygulaması: `HostService` (bu Mac'e uzaktan erişim), `HostController` (yakalama hattı), menü çubuğu, `MainWindow`. `RifloE2EHarness` test host'u.
- `apps/apple/RifloIOSApp` — iOS kabuğu (xcodegen: `project.yml` değişince `xcodegen generate`).
- Test kancaları yalnızca `DebugAutomation.swift` dosyalarında (DEBUG); ürün ekranlarına test kodu koyma.
- Hedef: macOS 26 / iOS 26. iOS keşfi Bonjour (`BonjourDiscovery`), macOS keşfi Rust mDNS.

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
