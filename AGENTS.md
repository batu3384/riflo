## Tiling artifact — GUNCEL DURUM (decode.rs stride fix commit'li ama BELIRSIZ)

Lock2D satir-satir kopya eklendi (decode.rs). Son capture: karolu yapi degisti — artik
dikey gri bandlar var ama harness pattern'i (yatay yumusak gradyan + tek wrap cizgisi)
ile birebir eslesmiyor. `decode: pitch=` logu HIC gelmedi — Lock2D cast muhtemelen
basarisiz (HEVC store decoder yazilim — contiguous IMFMediaBuffer veriyor olabilir,
yani stride=width zaten packed ve artifact'in nedeni BASKA bir sey).

Yonetime adaylari (siradaki oturum icin, oncelikli):
1. NV12 buffer'i decode sonrasi dosyaya dump edip lokalde ffmpeg/py ile gorsellestir —
   artifact decoder ciktisinda mi renderer'da mi kesinlesir.
2. Renderer UV plane offset'i: video_gl tightly-packed w*h + w*h/2 varsayiyor —
   harness chroma U=(128+idx) uniform oldugundan bandlar chroma'dan gelmez; LUMA
   tarafinda satir basina ekstra/missing byte varsa bandlar aciklanir.
3. Output dimensions 1280x896 mi kontrol — 896 SATIR UV icin h/2=448 dogru ama
   MF 16-aligned height kullanirsa (896 zaten aligned) sorun yok.

## Video renderer tiling artifact — KESIN SUPHELI (siradaki is)

Belirti (2026-11-28 capture): Windows client'ta harness videosu 2x2 karolu/bloklu gorunuyor
— ust/alt yarida chroma farki, ortada dikey yarilma. Video akiyor, decode calisiyor; bu saf render/stride sorunu.

Kok neden adayi (kanit zinciri hazir): decode.rs ~satir 425 — output sample
`IMFMediaBuffer::Lock` ile contiguous kopyalaniyor. MFT decoder output'u IMF2DBuffer;
stride width'ten buyukse (alignment) veya UV plane offset'i aligned height'a goreyse
padding/offset yanlis yorumlanir — tam bu artifact'i uretir.

Fix yolu: `buffer.cast::<IMF2DBuffer>()` -> `Lock2D(&mut ptr, &mut pitch)` — pitch'i logla,
stride != width ise satir satir kopyala (Y: height satir x width, sonra UV: height/2 satir
x width, plane baslangici pitch*height_degil ALIGNMENT'li olabilir — pitch ve total_length
uzerinden hesapla). Renderer tightly-packed varsayiyor (video_gl.rs) — decode tightly-packed
uretirse renderer'a dokunmak gerekmez.

Kesin teshis icin tek build: pitch + width + total_length + height loglanmasi yeterli
(beklenen total = pitch*height*3/2 mi yoksa width*height*3/2 mi — fark stride'i verir).

Firewall notu: ilk acilista Windows Guvenlik Duvari dialogu cikiyor (kod imzasiz) —
test PC'de "Izin ver" tiklanmali; installer/imzalama fasinda cozulecek (P3-16).

## Windows host video — COZULDU (commit 04cf7a6, 2026-11-28)

Host encode pipeline uctan uca calisiyor: harness connect testi HEVC frame akisi aliyor
(pair OK, CONNECT PASS, ~4fps statik masaustunde — DXGI degisim-bazli, dogal).

Kalinan gercekler (hepsi commit'li):
- Encoder MFT DXGI surface'i DXGI_ERROR_INVALID_CALL ile reddediyordu: BGRA duplication
  texture'i NV12 bekleyen encoder'a dogrudan verilemez + D3D device manager eksikti.
  Cozum: convert.rs VideoProcessor BGRA->NV12 (round-robin 2 texture) + SET_D3D_MANAGER.
- SET_D3D_MANAGER E_NOTIMPL donebilir — soft-fail sart, bazi MFT'ler implemente etmez.
- MF_E_BUFFERTOOSMALL: output buffer GetOutputStreamInfo().cbSize'dan gelmeli (test
  makinesi 3.9MB istiyordu, hardcode 2MB yetmiyordu). Tazeleme yolu da ayni boyutu kullanmali.
- MF_E_NOTACCEPTING (0xc00d36b5) fatal degil — backpressure; drain+skip yap, loop olmesin.
- Streaming mesajlari zorunlu: NOTIFY_BEGIN_STREAMING + NOTIFY_START_OF_STREAM.
- Encoder stream info: PROVIDES_SAMPLES flag'i yoksa sample bizden, varsa MFT'den okunur.

Windows PC deploy/test altyapisi (KANITLI, bu sekilde):
- ssh: `ssh -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146` (kullanici `batuhan`)
- ssh config'de winpc YOK — tam komut bu. PowerShell her zaman .ps1 dosyasi olarak scp ile
  gonderilip `powershell -NoProfile -ExecutionPolicy Bypass -File %USERPROFILE%\Downloads\x.ps1`
  ile calistirilmali — ssh->cmd->powershell zincirinde inline quoting bozuluyor.
- Hazir scriptler Downloads'da: winop.ps1 (yeni exe'yi aktif et), winrun.ps1 (logu sil,
  RIFLO_HOSTCONN_TEST=1 ile scheduled task baslat), winpin.ps1 (yeni oturumdan pin+host satirlari),
  winread.ps1 (log oku). Gercek log: %LOCALAPPDATA%\riflo-ui.log
- Test dongusu: build → scp riflo-new.exe → winop.ps1 → winrun.ps1 → pin'i logdan oku →
  /tmp/riflo-app-pin'e yaz → harness --connect. Harness'in Mac'in kendisini bulmasini onlemek
  icin dist/Riflo.app (-uitest-demo) ve advertise harness'i kill edilmeli.
- exe stale kontrolu: len + LastWriteTime eslesmeli. target/release/riflo.exe guncel olan.

Agac disi not: 0x887a0001 DXGI_ERROR_INVALID_CALL, 0x80004001 E_NOTIMPL,
0xc00d36b1 MF_E_BUFFERTOOSMALL, 0xc00d36b5 MF_E_NOTACCEPTING, 0xc00d6d72 NEED_MORE_INPUT.

Kalan optimizasyon (fonksiyonel degil): fps'i statik-ekran yanilsamasindan ayirt etmek icin
Windows masaustunde hareketli icerikle test; input view'lar frame bazli yaratiliyor (maliyetli).

# Riflo — Agent Knowledge Base

## Structure (v5)

- `crates/` — Rust core (QUIC/iroh, identity/trust/pairing, protocol, Windows host). FFI: `crates/riflo-ffi` (+ `include/riflo.h`).
- `apps/apple/RifloCore` — FFI Swift wrapper; `RifloMedia` — capture/encode/decode/Metal/input injection (includes the x264-based `CSharpEncoder` for the 4:4:4 sharp profile, macOS-only).
- `apps/apple/RifloKit` — shared macOS + iOS package: `DeviceDirectory` (device list), `RemoteSession` (session engine), `UI/` (library, pairing, session screens). Also `L10n` (tr/en localization) and the `RifloTouch` gesture engine.
- `apps/apple/RifloMac` — macOS app: `HostService` (remote access to this Mac), `HostController` (capture pipeline, multi-monitor spanning, fan-out multi-session), menu bar, `MainWindow`. `RifloE2EHarness` test host.
- `apps/apple/RifloIOSApp` — iOS shell (xcodegen: run `xcodegen generate` after `project.yml` changes).
- Test hooks live only in `DebugAutomation.swift` files (DEBUG); never put test code into product screens.
- Targets: macOS 26 / iOS 26. iOS discovery is Bonjour (`BonjourDiscovery`), macOS discovery is Rust mDNS.

## Localization contract

- UI strings are Turkish source keys wrapped in `L10n.s()` / `L10n.f()`; the English table lives in `RifloKit/L10n.swift`. Missing entries fall back to the Turkish source — never crash, but must be caught in review.
- Views that build strings programmatically carry `@AppStorage(L10n.defaultsKey)` so language changes re-render live.
- When adding a user-facing string: wrap it AND add the English entry in the same commit.
- Windows tray uses the same source-key pattern in `crates/riflo-winapp/src/l10n.rs`.

## Windows parity wave (2026-11-27, commit 5dd4b5b)

DONE (all verified with xwin release build, dist/windows/riflo.exe is fresh):
- Chat both directions: host shows incoming messages in a MessageBox on its own
  thread; the client reads stdin lines and prints incoming chat (windows-subsystem
  apps inherit stdin/stdout when launched from a terminal)
- Remote file browser: host runs file_accept_loop per session (auto-accept into
  Downloads per the documented trust relaxation); client CLI: `riflo.exe
  browse/pull/push [path] [peer]`
- System audio streaming: WasapiLoopbackCapture fan-out to all sessions
  (the capture API existed but was NEVER WIRED before this wave)
- Monitor selection: F8 cycles on the client (bounded by monitor_list count),
  capture loop switches via the active_output atomic; invalid indices revert
- Display wake: ES_DISPLAY_REQUIRED|ES_SYSTEM_REQUIRED while controlled (tray loop)
- Privacy shield: click-through black layer + WDA_EXCLUDEFROMCAPTURE — locals see
  black, the client still sees the real desktop; tray toggle "blank screen while controlled"
- Cursor position streaming: CursorTracker is now wired — serialized fan-out
  from one tokio task (never tokio::spawn from a runtime-less std thread — panics)

DEFERRED (architectural work, do not write blind — PC testing comes first):
- Microphone chain (client mic -> host speakers): riflo-net HostSession has NO
  inbound datagram demux — HostSession::new takes no audio callback. Requires a
  host-side audio receive path in riflo-net first, then WASAPI eCapture on the
  client plus render on the host
- H264 encoder fallback: encode.rs is HEVC-only; wire codec negotiation and the
  decoder side must change together — caps bits exist but bitstream tagging must
  be verified
- x264 sharp mode (4:4:4): Windows port — CPU cost plus cross-compile toolchain
- Multi-monitor spanning: DXGI duplication is per-output; merging is large work
- Cursor BITMAP (shape) sync: position streams now; shapes need GetIconInfo bitmaps
- Device list/management UI: still tray + QR window only, no windowed management UI

## Verification commands

- iOS end-to-end XCUITest:
  ```
  cd apps/apple/RifloIOSApp && xcodebuild test -project RifloIOSApp.xcodeproj \
    -scheme RifloIOSApp -destination 'platform=iOS Simulator,name=iPhone Duo' \
    -only-testing:RifloIOSAppUITests
  ```
  Prerequisite: the harness must be running by absolute path (writes its identity to `/tmp/riflo-test-peer`, code to `/tmp/riflo-test-pin`) —
  `RIFLO_IDENTITY_MEMORY=1 <repo>/apps/apple/RifloMac/.build/debug/RifloE2EHarness --advertise`
  (with a relative path the harness never spawns and the test fails — check process/path first)

- Rust: `cargo test` (workspace), `cargo test -p riflo-ffi` (FFI suite ~10s)
- macOS build: `cd apps/apple/RifloMac && RIFLO_RUST_PROFILE=debug swift build`
- Swift unit tests: `cd apps/apple/RifloKit && swift test`, `cd apps/apple/RifloMedia && swift test`
- iOS package build: `cd apps/apple/RifloKit && xcodebuild -scheme RifloKit -destination 'generic/platform=iOS Simulator' build`
- Windows cross-check/build: `cargo xwin check -p riflo-winapp --target x86_64-pc-windows-msvc` (plain cargo fails on ring; xwin required)
- Packaging: `scripts/package-macos-app.sh release` → `dist/Riflo.app` (only the packaged app is a reliable test surface)

## Known traps

- After adding FFI symbols, `cargo build -p riflo-ffi` must refresh the staticlib or Swift builds fail with missing symbols.
- macOS window capture coordinates: capture = in-window + ~23px shadow padding.
- CGEvent coordinate clicking is unreliable because of click-through — prefer DEBUG hooks (macOS: `-uitest-hostmode`, `-uitest-autoapprove`, `-uitest-noapproval`, `-uitest-autoconnect`, `-uitest-remoteconnect`, `-uitest-badconnect`; iOS: `-uitest-autoconnect`, `-uitest-badconnect`).
- Killed harnesses' Bonjour records can look "online" for ~2 minutes (address record TTL 120s); tests pick devices by identity (`device-<peerId>`).
- iPhone Duo simulator screenshot: `xcrun simctl io <udid> screenshot --display=1 file.png`
- Protocol mouse buttons: 0=left, 1=right, 2=middle. Scroll unit is lines (clients convert pixels to lines).
- cargo test flake: a running harness's mDNS advertisement confuses loopback tests — stop the harness before testing.
- Bundle ids: iOS `com.batuhanyuksel.riflo`, macOS `com.batuhanyuksel.riflo.mac`. Team `7YVWLQPCG4` (automatic signing). The packaging script signs with a Developer ID certificate when present (`RIFLO_SIGN_IDENTITY` override).
- DEBUG `-uitest-demo` loads demo devices for design review (both platforms).
- iOS Info.plist keys live in `project.yml` › `info.properties`; xcodegen rewrites `Support/Info.plist` on every generation (hand-added keys are lost).
- iOS TestFlight: `scripts/testflight-ios.sh` (only .ipa → `dist/ios/Riflo.ipa`), `scripts/testflight-ios.sh upload` (uploads to App Store Connect). Build number is a timestamp.
- Xcode runs scripts with a restricted PATH; `Support/build-rust.sh` adds `~/.cargo/bin` itself. Simulate the GUI environment: `env -i HOME="$HOME" PATH=/usr/bin:/bin xcodebuild …`
- Remote pairing test: `.build/debug/Riflo -uitest-remotepair` (identity + code only, no IP/relay path with the harness).
- x264 licensing: x264 (GPL v2+) is statically linked into the macOS binary only (`#if TARGET_OS_OSX` guards — iOS compiles empty stubs). macOS distribution is therefore GPL-covered; iOS/Windows binaries contain no x264. See `NOTICE`.

## Current state (2026-11-27)

All feature phases through multi-session fan-out are complete and verified
(22/22 Rust suites, RifloKit/RifloMedia unit tests, iOS XCUITest end-to-end).
The repo is GitHub-ready: GPL v3 LICENSE, NOTICE, English docs, full tr/en
localization with in-app language picker. Open items that depend on the user's
environment: real Windows PC test of `dist/windows/riflo.exe`, code-signing
decision, iPad hardware-keyboard test. P4-20 (Windows service) has a design
in git history; deliberately not implemented without PC access.

## Windows UI render sorunu — SSH/zamanlanmış görev tuzağı (2026-11-27)

- Zamanlanmış görev (schtasks /it, şifresiz=S4U) ile başlatılan process interaktif
  masaüstünde pencere AÇABİLİYOR ama egui/eframe sunumu çalışmıyor: update() yalnızca
  ~2 frame çalışıyor, ekrana hiçbir şey düşmüyor, process canlı kalıyor, panic yok.
  DXGI capture aynı oturumda sorunsuz — sorun yalnızca pencere sunumu.
- Kullanıcının çift tıklamasıyla başlatılan aynı exe NORMAL ÇALIŞIYOR (eski UI'ı
  gördüler). Yani kod sağlam, başlatma bağlamı bozuk. RustDesk'in servis+agent
  mimarisi tam bu yüzden var.
- **Keyring/DPAPI tuzağı (ÇÖZÜLDÜ):** TrustedPeers::persistent + load() UI creation
  callback'inde senkron çağrılınca S4U oturumunda asılı kalıyordu — ilk frame hiç
  çizilmiyordu. Çözüm: arka thread'e taşındı (commit'te). UI thread'inde ASLA
  senkron keyring/DPAPI çağrısı yapma.
- wgpu backend'i bu ortamda da sunum yapamadı — glow'a geri dönüldü.
- Uzaktan test altyapısı PC'de hazır: C:\Users\batuhan\wshot2.ps1 (öne getir+screenshot),
  riflo-test/riflo-shot scheduled task'ları, rt2.ps1 (deploy+run). Ekran görüntüsü
  alma: schtasks riflo-shot çalıştır → shot.png scp. AMA render sorunu yüzünden
  gerçek doğrulama ancak kullanıcı oturumunda (çift tık/logon) mümkün.
- Doğru ürün çözümü: autostart Run key ile logon'da başlatma (registry zaten var:
  autostart.rs) — logon oturumu tam interaktif. Test için: kullanıcıdan bir kez
  logoff/logon ya da çift tık istenir, sonrasında UI canlı kalır.

## Windows egui UI — kritik dersler (2026-11-27)

- **egui'de `Area` her zaman panellerin ÜSTÜNE boyanır** (dokümante: "Any Windows and Areas will cover the top-level CentralPanel"). Tam ekran arka plan için ASLA Area kullanma — `ctx.layer_painter(egui::LayerId::background())` ile background layer'a doğrudan çiz. Bu bug tüm UI'ın görünmez olmasına yol açtı.
- **Custom FontFamily her zaman fallback'li kaydedilmeli**: `FontFamily::Name("bold")` hiç fonta bağlanamazsa epaint panic atar; eframe panic'i yutunca panel çizimi sessizce ölür, update loop çalışmaya devam eder — teşhis çok zor. Fallback zinciri sonuna default fontları ekle.
- Uzaktan Windows doğrulama: `ssh -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146`; exe `C:\Users\batuhan\riflo.exe`; deploy hash doğrulamalı yap. Pencere yakalama: PrintWindow (PW_RENDERFULLCONTENT=2) ile `wshot3.ps1` — z-order'dan bağımsız çalışır; zamanlanmış görevle interaktif oturumda çalıştır (riflo-cap2 task kalıbı). EnumWindows yalnızca aynı desktop'taki pencereleri görür.
- macOS'ta görsel iterasyon harness'ı: `/tmp/uiharness` — app.rs kopyası + mock backend; egui macOS'ta da çalışır. DİKKAT: harness gerçek riflo-crypto kullandığı için macOS keychain prompt'u tetikler ve process sessizce ölür — UI render doğrulaması ilk ~5 saniyede yapılmalı.
- Windows PC %125 DPI scaling kullanıyor — egui logical≠physical piksel.
- allocate_exact_size, ui.set_max_width cap'ini AŞABİLİR; sağ marj için available_width'ten aritmetik düş.

## riflo-winapp video teşhis durumu (2026-11-27, commit b9f990b)

DÜZELTİLDİ ve doğrulandı:
- Pairing uçtan uca çalışıyor (d24233a): set_open(true) eksikliği + LAN direct connect
- Endpoint ömrü (c4c93bb): endpoint setup() sonunda drop olup bağlantıyı öldürüyordu
- MFT decoder aktivasyonu (b9f990b): MF_MT_FRAME_SIZE zorunlu (MF_E_ATTRIBUTENOTFOUND),
  output type GetOutputAvailableType'tan, MF_E_TRANSFORM_STREAM_CHANGE yenileme,
  keyframe isteği gönderimi (macOS requestKeyframeNow ile aynı)
- Decoder artık kuruluyor ve decode() hatasız dönüyor

AKTİF SORUN — video hâlâ boş:
frame_cb yalnızca ilk ~3 kare için çağrılıyor (len 511/453/417 byte — çok küçük),
sonra callback TAMAMEN duruyor. Keyframe isteğinden ÖNCE de böyleydi — sebep o değil.
Teşhis logları: decode ok — 0 frame cikti (decoder NEED_MORE_INPUT veriyor — keyframe
hiç ulaşmıyor çünkü akış 3 karede tıkanıyor). Şüpheler öncelik sıralı:
1. video_tx sync_channel/dispatcher tıkanması — frame_cb içinde decode() blokluyor
   olabilir (sync MFT corrupt/tiny input'ta takılabilir) — dispatcher ölür, akış durur
2. Reassembler büyük fragmentli karelerde (keyframe ~50KB) jam oluyor olabilir
3. Harness gerçekten keyframe üretmiyor olabilir — EncodeEngine keyframe isteğini
   işliyor mu kontrol edilmeli
GÜNCEL KANIT (20sn'lik run): ProcessOutput 40+ kez çağrılıyor — yani decode() ve
frame_cb SÜREKLİ çalışıyor, pipeline tıkanmıyor! Önce NEED_MORE_INPUT (0xc00d6d72),
sonra hata 0xc00d36b1'e dönüşüyor (= MF_E_TRANSFORM_TYPE_NOT_SET — output type geçersizleşmiş).
Hiç "stream change" logu YOK ama refresh başarısızlığı da yok — stream change tetikleniyor
ama refresh_output_type NV12 bulamadan sessizce başarısız oluyor olabilir (Err döndüğünde
log var ama Ok(false) yolu yok — incele). MUHTEMEL KÖK: stream change sonrası output type
yenileme düzgün çalışmıyor → decoder TYPE_NOT_SET'te kalıyor → sonsuza dek 0 kare.
Ayrıca "decode ok" satırı yalnız 3 — frame 4+'lar decode ok basmıyor ama hata da basmıyor;
cbn<30 gate'iyle çelişki — decode() içinde erken return yollarını tekrar incele.

FİNAL TEŞHİS (26a89c8 sonrası deneyler):
- Keyframe'ler ULAŞIYOR (frame #0/#27 key=true) — keyframe istek yolu çalışıyor
- Bitstream DOĞRU: ilk keyframe hex 0000001a 4001... = len 26 + nal type 32 (VPS) —
  length-prefixed HEVC, VPS/SPS/PPS in-band. wire.rs dönüşümü doğru
- TYPE_NOT_SET stream-change olarak ele alınınca refresh ÇALIŞTI ("output type yenilendi")
- AMA input frame size kaldırılınca sonsuz stream-change döngüsü (decode hiç dönmüyor)
  → input type'ta frame size ZORUNLU, ama 1920x1080 dummy gerçek 640x480 ile uyuşmuyor
DOĞRU ÇÖZÜM (kanonik MFT pattern): input type'ı MSDN'e göre yalnız MAJOR+SUBTYPE ile kur,
OUTPUT TYPE'I HİÇ BAŞTAN SET ETME — ilk ProcessOutput stream-change döndürür, o noktada
GetOutputAvailableType gerçek boyutlu tip verir, onu set et. Dummy frame size'a hiç
girme. Gerekirse SPS'ten gerçek boyutu parse et (HEVC SPS parsing) ve input type'ı onunla kur.
Ayrıca stream-change refresh döngüsüne max-iterasyon koruması koy (sonsuz loop engelle).

SONRAKİ ADIM: frame_cb giriş/çıkış timestamp logu ekip hangi karede bloklandığını gör;
crates/riflo-net/src/dispatch.rs media pipeline backpressure davranışını incele;
video_rx recv kullanımına bak; harness encoder çıktısının gerçekten akıp akmadığını
macOS istemcisiyle karşılaştır.

TEST ALTYAPISI (PC: 192.168.1.146, ssh -i ~/.ssh/riflo-pc-test batuhan@):
- autoconnect köprüsü: %LOCALAPPDATA%\riflo-autoconnect.txt'e peer id yaz → app bir kez
  bağlanır ve dosyayı siler (tıklama enjeksiyonuna gerek kalmaz — FİNALDE KALDIR)
- log: %LOCALAPPDATA%\riflo-ui.log — uilog() + riflo_host_win::diag::dlog() buraya yazar
- zamanlanmış görevler: riflo-launch (başlat), riflo-click (tıkla, clickcoords.txt),
  riflo-cap2 (ana pencere PrintWindow), riflo-vidcap (video penceresi yakalama),
  riflo-shot (masaüstü) — interaktif oturumda çalışırlar, konsol pencereleri ekranı
  örtebilir (PrintWindow etkilenmez)
- harness peer: 688b41bf58f2b02aaa0d09fb31ec144a2b4c32038d6ad2df00b890bc75cba4b2
  (RIFLO_IDENTITY_MEMORY=1 — restart edilirse peer id DEĞİŞİR, yeniden pair gerekir)
- koordinatlar LOGICAL — DPI zinciri kendi içinde tutarlı (fiziksele çevirme!)

FİNAL ÖNCESİ TEMİZLİK LİSTESİ:
- riflo-autoconnect.txt köprüsünü kaldır/gate'le
- PIN dosyası autofill köprüsü (varsa) kaldır
- decode/heartbeat teşhis loglarını azalt (uilog/dlog sarmalayıcıları)
- draw_pairing_sheet status.contains("tamam") — dil bağımlı bug, state bazlı yapılmalı

## MFT decode — KIRILMA NOKTASI state'i (2026-12-01 gece, commitleyincedek commit YOK — working tree'de)

**ÇÖZÜLEN ANA BUG**: `MF_E_TRANSFORM_STREAM_CHANGE = 0xC00D6D61` — kod yanlış sabit
0xC00D36B5'i kontrol ediyordu, stream change hiç yakalanamıyordu. windows crate'ten
constant import edilmeli, hardcode YASAK.

**kanıtlı çalışan kalıp (mfttest test.h264 — output len=1720320 kareler çıktı!)**:
1. CoCreateInstance(CLSID_MSH264DecoderMFT) direct — enum değil
2. input type: SADECE major+subtype (MFVideoFormat_H264_ES) — frame size/rate YOK
3. output type: GetOutputAvailableType(0,0) direkt
4. sample: SetSampleTime + SetSampleDuration(1) ZORUNLU
5. ilk output sample BUFFERSIZ — stream change'de MF_MT_SAMPLE_SIZE oku, exact-size buffer tak
6. stream change'de output type'ı yeniden GetOutputAvailableType'dan kur
7. tek dev blob halinde besleme çalıştı; AU-AU besleme production'da HENÜZ output vermedi

**production durumu (riflo.exe harness H264 stream'i)**:
- direct clsid aktivasyonu çalışıyor, stream change 1 kez yakalanıyor
- NEED_MORE_INPUT sonsuz — output hiç yok
- bitstream KANITLI sağlam: keyframe hex analizi length-prefixed SPS(0x27 type7)+PPS(0x28 type8)+IDR(0x25 type5) içeriyor; conversion (wire.rs) doğru
- timestamp capture_ts_ns/100 hns'ye çevrildi (önceden nanosaniye direkt geçiyordu)
- kalan fark adayları: AU-AU vs blob besleme, duration/timestamp etkileşimi

**harness bilgisi**: restart'ta kimlik DEĞİŞİYOR (memory identity) — peer id'yi harness.log'dan
yeniden oku. autopair köprüsü: riflo-autoconnect.txt içine "peerid|pin" yazılırsa önce pair eder.
h264 modu: `--codec h264` artık advertiseOnlyMain'de de çalışıyor (önceden hardcoded .hevc idi — düzeltildi).
kalıcı kimlik için RIFLO_IDENTITY_MEMORY=1 KALDIRILMALI ama henüz test edilmedi.

**test altyapısı**: mfttest.exe hızlı iterate için ideal (build ~1dk). PC'de test dosyaları:
test.h264 (kanıtlı, MfEsDecode repo'sundan), ref2-h264.bin, kf-raw.bin (hevc keyframe).
MfEsDecode klonu: /tmp/MfEsDecode (yeniden klonlanabilir: github roman380/MfEsDecode)

**context'te kaybolmaması gereken sonraki adımlar**:
1. mfttest'e h264lib modu: lib MftDecoder::with_codec_sized + AU-AU length-prefixed besleme
   (ref2-h264.bin'i python ile length-prefixed AU'lara çevir) — production yolunu izole repro
2. output gelirse: sorun production entegrasyonda (threading/timing); gelmezse decode.rs'de iterate
3. çalışınca: renderer creation + PrintWindow ile görsel doğrulama + commit
4. HEVC store decoder ayrı mesele — output type validasyonu frame size istiyor ama kabul etmiyor;
   H264 çalışınca aynı pattern'i HEVC'ye uygula

## KIRILMA — VIDEO DECODE ÇALIŞIYOR (2026-12-01 gece geç)
- **production'da ilk frame decode edildi**: "decode ok — 1 frame cikti" harness H264 stream'iyle
- lib pipeline AU-AU modunda kanıtlı: mfttest test-au-stream.bin h264lib → "AU0: OUTPUT 1280x896"
- **x264/ffmpeg stream'leri MS decoder ile uyumsuz** — test için kullanma, yanıltıcı; harness
  VideoToolbox stream'i ve test.h264 (MfEsDecode) güvenilir
- kritik fix'ler: CoInitializeEx lib'de (yoksa direct CLSID sessizce patlıyor), MFT_MESSAGE_COMMAND_DRAIN
  her ProcessInput sonrası, capture_ts_ns/100 hns dönüşümü, SetSampleDuration(1)
- KALAN: renderer creation/render_nv12 doğrulanmadı — loglarda renderer satırı yok, neden bakılmalı;
  sonra PrintWindow ile görsel doğrulama + HEVC + commit + test köprülerinin temizliği

## egui video integration (2026-12-02, commit YOK — working tree)
- video egui'ye tasindi: connect_shared() client.rs'de — run_window YERINE frame forwarder
  thread (decoder ciktisini SharedFrameSlot'a yazar), UiEvent::SessionStarted genisletildi
  (frame_slot + input_tx). connect_detached KALDIRILDI.
- crates/riflo-winapp/src/video_gl.rs: Nv12Renderer — egui PaintCallback + glow GL,
  BT.709 full-range shader, Y+UV texture, fit_rect letterbox. Derleniyor (macOS check dahil).
- app.rs: draw_session_view (video tam alan + overlay toolbar: kapat, kontroller, peer id,
  Escape cikis) + forward_video_input (egui mouse/scroll → InputMessage normalize 0-65535).
  session_view: Option<String> alani; SessionStarted'da otomatik aciliyor.
- KLAVYE input henuz egui'den iletilmiyor — yalnizca mouse/scroll. Win32 native pencere
  yolu hala client.rs'de (run_window + wndproc) ama connect artik onu kullanmiyor.
- dogrulama durumu: frame'ler paylasimli modda decode ediliyor, video-gl paint callback
  calisip calismadigi HENUZ dogrulanmadi — PrintWindow ana pencere yakalamasi yapilacak

## devam eden is — host modu uctan uca test (baslanmadi)
- harness --connect modu: LAN discovery'de ILK buldugu cihaza baglanir + PIN'i
  /tmp/riflo-app-pin'den okur. Windows host testi icin: (1) Mac harness kapali olmali
  (discovery yarisi), (2) Windows PIN'i dosya koprusuyle disari aktarmak gerek —
  pairing arm eden test koprusu lazim (pin_cache HostState'te var, uilog'a yazilabilir)
- Windows capture/encode pipeline (DXGI+MFT) hic uctan uca test edilmedi — buyuk bilinmez
- click enjeksiyonu: wclicktask.ps1 + riflo-click gorevi calisiyor ama mouse_event
  press/release egui'ye ulasmiyor (hover ulasiyor) — SendInput cevirimi denenmedi.
  MoveWindow (60,40) sabitli, rect yeniden okunuyor. Koordinat bitmap-fiziksel tutarli.
  NOT: urun bug'i degil, test tooling sorunu — gercek kullanici tiklamasi calisir.

## host testi ara durum (2026-12-02 gece)
- harness --connect ile Windows host testi: pair OK + CONNECT PASS kanitli —
  pairing/accept/session zinciri canli. AMA frames=0 — video capture/encode uretmiyor.
- Teshis loglari eklendi: host.rs spawn_session/media kayit (uilog), session.rs
  capture kuruldu/encoder kuruldu/encode+send sayaci (hostlog -> riflo-ui.log).
  Build+deploy+test sirasinda — connectMain 70sn timeout ile calistirilacak.
- KRITIK: Mac advertise harness'i OLDURULDU (pid 67542 kill). Host testi bitince
  geri baslat: cd apps/apple/RifloMac && RIFLO_IDENTITY_MEMORY=1 ./.build/debug/RifloE2EHarness --advertise-only &
  (ya da onceki komut neyse — harness.log'daki peerId ile kontrol)
- riflo-hostconn-test.txt test koprusu: host acilista pairing arm + PIN uilog'a
  (temizlik listesinde)
- connectMain discovery'de ILK cihaza gider — harness kapaliyken yalniz Windows PC kalir

## DXGI acquire INVALID_CALL — acik teshis (2026-12-02 gece, baglam kesildi)
- Windows host testi: pair OK + CONNECT PASS + spawn_session + media kaydi +
  capture/encoder kuruluyor (1920x1080). AMA ilk acquire'da DXGI_ERROR_INVALID_CALL
  ("Uygulama gecersiz bir cagri yapti") — frames=0, video host'tan hic cikmadi.
- Supervisor restart loop'a giriyor: kill -> DxgiCapture::new -> acquire -> fail.
- Henuz hr= logu DOGRULANMADI (deploy zincirinde eski exe yakalanmis olabilir —
  hr kodunu teyit et: 0x887A0001 INVALID_CALL mi 0x887A0004/ACCESS_DENIED mi).
- Supheler (sira ile): (1) baska process duplication tutuyor — eski riflo instance
  artigi veya baska ekran kaydedici; tum riflo kill + 5sn bekleme ile tekrar test.
  (2) timeout=33 desteklenmiyor — timeout=0/1 ile A/B. (3) RDP/uzaktan oturum
  kisiti — pc dogrudan konsolda mi kontrol. (4) frame_held yarisi — supervisor
  restart'ta eski duplication drop edilmiyor (capture degiskeni move ile degisiyor,
  drop sirasi). capture.rs acquire_frame implementasyonu normal gorunuyor.
- hostlog() session.rs'de riflo-ui.log'a yazar — ayni dosya, tek log yeterli.
- connect testi: /tmp/riflo-app-pin'e PIN yaz (uilog'dan TEST pairing pin=) +
  cd apps/apple/RifloMac && timeout 25 ./.build/debug/RifloE2EHarness --connect.
  ONEMLI: once Mac advertise harness KAPALI olmali (discovery yarisi). Test sonrasi
  geri baslat: RIFLO_IDENTITY_MEMORY=1 ./.build/debug/RifloE2EHarness --advertise-only
  NOT: harness komut satiri --advertise ile basliyor gorunuyor, dogrusunu ps ile teyit et.
- commit'lenmemis is yok — son commit 78184f5 + capture.rs hr= logu COMMIT'LENMEDI
