# Riflo — Agent Bilgi Tabanı

## Doğrulama komutları

- iOS uçtan uca XCUITest:
  ```
  cd apps/apple/RifloIOSApp && xcodebuild test -project RifloIOSApp.xcodeproj \
    -scheme RifloIOSApp -destination 'platform=iOS Simulator,name=iPhone Duo' \
    -only-testing:RifloIOSAppUITests
  ```
  Önkoşul: harness mutlak yolla çalışıyor olmalı —
  `RIFLO_IDENTITY_MEMORY=1 /Users/batuhanyuksel/Documents/riflo/apps/apple/RifloMac/.build/debug/RifloE2EHarness --advertise`
  (relative path ile harness hiç doğmaz, test `TEST FAILED` olur — önce harness process/path kontrol et)

- Rust: `cargo test` (workspace), `cargo test -p riflo-ffi` (FFI suite ~10sn)
- macOS build: `cd apps/apple/RifloMac && RIFLO_RUST_PROFILE=debug swift build`
- Paketleme: `scripts/package-macos-app.sh release` → `dist/RifloMac.app` (yalnızca paketlenmiş app güvenilir test yüzeyi)

## Bilinen tuzaklar

- Yeni FFI sembolü eklenince `cargo build -p riflo-ffi` ile staticlib yenilenmeli, yoksa Swift "cannot find symbol" / link hatası
- macOS pencere capture koordinatları: capture = in-window + ~23px shadow padding
- CGEvent koordinat tıklaması click-through yüzünden güvenilmez — DEBUG hook'ları tercih et (`-uitest-hostmode`, `-uitest-autoapprove`, `-uitest-noapproval`, `-uitest-remoteconnect`, `-uitest-badconnect`)
- cargo test flake: çalışan harness mDNS advertise'i loopback testlerini karıştırır — test öncesi harness'ı kapat

- XCUITest'te "dosya teklifi client'a ulaşmadı" intermittant flake'i var (yeniden koşunca geçiyor). Regression değil — file-transfer kodu değişmediği halde arada fail oluyor. FFI kayıt-öncesi re-notification mevcut; kök neden henüz izole edilmedi (adaylar: harness +3s sabit zamanlayıcısı, pairing/session accept yarışı, QUIC stream limiti)
