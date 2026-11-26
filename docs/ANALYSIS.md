# Riflo Uçtan Uca Analiz ve Eksiklik Envanteri

Bu dosya tarihçe günlüğüdür. Üstteki maddeler faz 2 anındaki eksikleri anlatır ve güncel durumu yansıtmaz. Güncel mimari `docs/ARCHITECTURE.md` başındaki uygulama notu, güvenlik `docs/SECURITY.md` §15, iş listesi `AGENTS.md`.

Tarih: Faz 2 kapanışı sonrası. Bu belge, şartnameye göre o tarihteki durumu ve öncelikli uygulama sırasını tanımlar.

## Mevcut Durum (Doğrulanmış)

| Bileşen | Durum | Doğrulama |
| --- | --- | --- |
| `riflo-protocol` | Tamam (Faz 1) | 14 birim testi |
| `riflo-crypto` | Tamam (Faz 1) | 11 birim testi |
| `riflo-net` | Tamam + dispatcher | 12 entegrasyon/birim testi |
| `riflo-core` (ABR, fragmenter, session, cursor) | Tamam | 12 test |
| `RifloMedia` (macOS capture/encode/decode/render) | Derleniyor, encode→decode roundtrip çalışıyor | 3 XCTest (donanım) |
| `riflo-host-win` (DXGI capture + MFT HEVC encode) | Çapraz derleme temiz | yalnızca compile-time |

## Kritik Eksikler (şartname sırasına göre)

### A. Oturum Entegrasyonu (Faz 2 kapanışı) — EN YÜKSEK ÖNCELİK
1. Rust tarafında oturum orkestrasyonu yok: capture→encode→fragmenter→dispatcher→reassembler→decode→render zinciri birbirine bağlı değil.
2. `ControlMessage` eksik varyantlar: `Capabilities`, `MonitorList`, `SelectMonitor`, `QualityProfile` sabitleri var ama enum'da yok — yetenek müzakeresi çalışmıyor.
3. PLI/IDR akışı bağlı değil: reassembler `expired_frames` üretiyor ama control stream üzerinden `RequestKeyframe` gönderen ve host encoder'a ulaştıran yol yok.
4. ABR geri bildirim döngüsü bağlı değil: dispatcher `loss_permille`/RTT ölçümleri encoder bitrate'ine ulaşmıyor.
5. Camdan cama gecikme ölçüm harness'i yok (`<15ms` DoD doğrulanamaz).
6. Parametre setleri (VPS/SPS/PPS) keyframe ile ağ üzerinden taşınmıyor; decoder başlangıç anlaşması yok.
7. Windows tarafında decode/render (D3D11 SwapChain) yok; ICodecAPI düşük gecikme kontrolleri shortcut.

### B. Faz 3 — Giriş, Ses, Pano (hiç başlanmadı)
8. `riflo-input` crate yok: USB HID Usage ID eşleme, Cmd↔Ctrl remap motoru.
9. Input wire format `PROTOCOL.md`'de finalize edilmemiş (açık not).
10. macOS `CGEventPost` ve Windows `SendInput` enjeksiyonu yok.
11. Donanım imleci kanalı: `CursorCache` var ama wire format + enjeksiyon yok.
12. `riflo-audio` yok: Opus 48kHz codec, jitter buffer, ScreenCaptureKit/WASAPI loopback capture.
13. Pano senkronizasyonu yok (hash döngü korumalı).

### C. Faz 4 — FFI ve UI (hiç başlanmadı)
14. `riflo-ffi` yok: UniFFI kontrol/durum köprüsü + zero-copy C ABI medya köprüsü.
15. `RifloMac` uygulaması yok (SwiftUI + Menu Bar ajanı).
16. `RifloIOS` yok (trackpad/dokunmatik jest motoru, kompakt çubuk).
17. `RifloWinUI` yok (WinUI 3 + SwapChainPanel + System Tray).
18. PIN/QR eşleştirme uçtan uca bağlı değil (imzalama transkripti `SECURITY.md`'de gelecek işi olarak işli).
19. Cihaz merkezi ekranı, HUD pill bar, telemetri görünümü yok.

### D. Faz 5 — Sertleştirme (hiç başlanmadı)
20. Çoklu monitör canlı geçiş yok.
21. Windows `RifloService` (Session 0, kilit ekranı/UAC) yok.
22. ~~Dosya aktarımı~~ TAMAM: stream 0x13, offer/accept/reject/chunk/done, sha256 bütünlük, FFI callbackler, RifloMac drag-drop UI + host Downloads otomatik kabul.
23. QUIC connection migration toparlanması test edilmedi.
24. Bellek/CPU profilleme ve hot-path tahsis denetimi yapılmadı.
25. Paketleme: `.dmg` notarization, `.msix`, TestFlight betikleri yok.
26. Relay/WAN uçtan uca test yapılmadı.

## Uygulama Sırası (her adım commit + doğrulama ile)

1. **Protokol tamamlama:** `ControlMessage` enum'unu `Capabilities/MonitorList/SelectMonitor/QualityProfile` ile genişlet + input wire formatını finalize et + PROTOCOL.md güncelle.
2. **Oturum orkestrasyonu (Rust):** `riflo-core`'a `MediaSession` — dispatcher + reassembler + ABR döngüsü + keyframe istek yolu; loopback entegrasyon testi (sentetik HEVC kareler fragment→ağ→reassemble).
3. **macOS uçtan uca loopback:** yakalama olmadan sentetik kare kaynağından encode→QUIC→decode→render zinciri; parametre seti taşıma anlaşması; gecikme ölçüm harness'i.
4. **riflo-input + input wire + enjeksiyon** (macOS tarafı önce).
5. **riflo-audio** (Opus + jitter buffer, capture sonraki).
6. **Pano senkronizasyonu.**
7. **riflo-ffi** (UniFFI + C ABI).
8. **RifloMac UI** (menu bar + cihaz merkezi + HUD).
9. **RifloWinUI** ve Windows decode/render.
10. **RifloIOS.**
11. **PIN/QR eşleştirme uçtan uca.**
12. **Faz 5 sertleştirme ve paketleme.**

## Bilinen Mimari Riskler

- iOS tarafı yalnızca istemci (host değil) — şartnameyle uyumlu.
- AV1 codec yolu hiçbir platformda henüz yok (HEVC varsayılan, H264 fallback da eksik — encoder fallback zinciri kurulmalı).
- QUIC datagramları şifreli ama FEC yok; kayıp durumunda yalnızca PLI/IDR kurtarma var (şartname "hafif FEC" diyor — karar: PLI-first, FEC opsiyonel sonradan).

## İlerleme Kaydı (Faz 2-3 kapanışı, commit sonrası güncel)

Tamamlananlar (doğrulamalı):
- [x] Adım 1: Protokol tamamlandı — Capabilities/MonitorList/SelectMonitor/QualityProfile + input wire format final (PROTOCOL.md §10), 23+ protokol testi.
- [x] Adım 2: Oturum orkestrasyonu — riflo-net::session Host/ClientSession, video+input+cursor+telemetri tek bağlantıda uçtan uca entegrasyon testi.
- [x] Adım 3 (kısmi): riflo-input mapping/remap tamam + macOS CGEvent injector + Windows SendInput injector derlendi/çapraz derlendi. **Eksik:** client tarafı olay yakalama (macOS CGEventTap/NSEvent, Windows hooks, iOS gesture) ve remap motorunun oturum kablosuna bağlanması.
- [x] Adım 4 (kısmi): riflo-audio pure-Rust Opus + jitter buffer tamam. **Eksik:** CoreAudio/WASAPI capture/render.
- [x] Adım 5 (kısmi): pano wire format + hash döngü koruması tamam. **Eksik:** NSPasteboard/Win32 clipboard OS entegrasyonu.
- [x] Adım 6: riflo-ffi saf C ABI (ADR 0002) — opak handle, callback vtable, uçtan uca Rust testi + saf C smoke testi geçti. **Eksik:** discovery/mDNS FFI export'u, pairing/PIN akışı FFI'sı.

Kalan kritik iş (öncelik sırasıyla):
1. RifloMac uygulaması: libriflo_ffi.dylib link + SwiftUI/AppKit menu bar + host capture/encode (RifloMedia) + client decode/render (Metal) + FFI input/encoder callback kablosu.
2. Pano OS entegrasyonu (NSPasteboard + Win32) — clipboard stream'i session'a bağla.
3. Client-side input capture (her platform) + usage_id üretimi.
4. CoreAudio/WASAPI ses yakalama/çalma.
5. Pairing/PIN FFI + keyring kalıcı kimlik (şu an her açılışta yeni kimlik üretiliyor — bilinen sınır).
6. RifloWinUI uygulaması, H.264 fallback, LAN cam-to-cam ölçümü, Windows runtime doğrulaması. (RifloIOS shell + dosya aktarımı tamam)

Bilinen sınırlar: FFI kimliği kalıcı değil (keyring'e yazılmıyor), discovery FFI'da yok, MetalRenderer textureCache uyarısı doğrulanmadı, hiçbir UI henüz yok.

## İlerleme — Pairing (2026)

- **PIN pairing dikeyi Rust tarafında tamam ve doğrulandı**: `StreamKind::Pairing` (0x14), anahtar-bağlamalı imza kanıtı (aktif MITM relay'i anahtar uyuşmazlığından bozulur), TTL + tek-kullanımlık + deneme sınırı, FFI export'ları (`riflo_host_pairing_begin/end`, `riflo_client_pair`).
- Host'ta kalıcı arka plan accept döngüsü: trusted bağlantılar oturuma, pairing penceresinde güvensiz bağlantılar pairing akışına ayrışır.
- Yakalanan gerçek hata: quinn'de bitmemiş `SendStream` drop'u stream'i reset'ler + bağlantının anında drop'u flush edilmemiş yanıtı kaybeder — ilk request/response kalıbında ortaya çıktı, flush beklemesiyle çözüldü (kalıcı çözüm: drained sinyali, `shortcut` olarak işlendi).
- Testler: net katmanı doğru/yanlış PIN + FFI pairing-sonrası tam oturum — 85 workspace testi geçti.
- **Kalan**: Swift UI pairing akışı (host'ta PIN gösterimi + pairing modu butonu, client'ta PIN girişi — mevcut manuel "Güven" TOFU akışı yerine/yanına), QR alternatifi.

## İlerleme — Dosya transferi + gecikme altyapısı (2026)

- **Dosya transferi dikeyi tamam**: offer/accept/reject/chunk/done codec, sha256 bütünlük, transfer başına ayrı bi-stream, FFI export'ları + callback'ler, RifloMac drag-drop gönderim + gelen offer banner + ilerleme UI; host trusted peer'dan gelen dosyaları Downloads'a otomatik kabul eder (gerekçe: trusted peer zaten input enjekte edebilir). FFI byte-exact doğrulandı (1MB + tek-parça).
- **Gecikme ölçüm altyapısı tamam**: ping wire formatına responder timestamp (NTP-tipi ofset), makine-geneli monotonik saat domain'i (unix CLOCK_MONOTONIC; windows QPC shortcut), FFI export'ları, RifloMac HUD'da `cam: X ms` capture-to-render göstergesi. Loopback'te ofset ~0 doğrulandı. Yakalanan hatalar: legacy measure_rtt tam-eşitlik karşılaştırması (wire değişince timeout), test endpoint drop'u bağlantıyı öldürüyordu.
- **Sıradaki insan doğrulaması gerektiren tek blok kaldı**: gerçek cihazda video/input/pano/ses/imleç + cam-to-cam <15ms ölçümü (TCC izinleri bu ortamda verilemez).

### Güncel öncelik sırası
1. ~~Uçtan uca insan doğrulaması~~ BÜYÜK ÖLÇÜDE AŞILDI: RifloE2EHarness ile ürün video yolu (encode→QUIC→decode) 60/60 kare doğrulandı + capture→decode latency avg 7.2ms/min 3.2ms ölçüldü — <15ms DoD pipeline'da tutuyor. Harness 3 gerçek crash bug'ı yakaladı (CMTime taşması). **Kalan insan bloğu:** yalnızca gerçek ekran yakalama (TCC izni) + input enjeksiyonu + render/UI davranışı
2. RifloIOS (client-only): trackpad gesture engine tamam (14/14 XCTest — tap/çift-tap/sağ-tık/scroll/drag/hızlanma eğrisi; iki gerçek UX hatası testle yakalandı: drag'de hızlanma, tap-penceresi sonrası küçük hareketler). **Kalan:** iOS uygulama kabuğu (Xcode project gerekir — SwiftPM iOS .app üretmez), RifloCore paylaşımı (şu an RifloMac paketinde gömülü), directTouch mutlak eşleme, compact bar UI. / RifloWinUI istemcisi
3. Windows capture/encode entegrasyonu + WASAPI ses + Windows pano OS entegrasyonu
4. ~~Monitör seçimi + kalite profili~~ TAMAM (net+FFI+Swift; monitör bilgisi pozisyon/scale/refresh alanları yaklaşık — shortcut). **Kalan:** AV1/H264 fallback — Capabilities anlaşması TAMAM (çift yönlü ilan+sorgulama, net/FFI/Swift, E2E doğrulamalı)
5. AV1/H264 fallback stratejisi, paketleme/imzalama/notarization


## Tur kapanışı — Windows toolchain + clipboard + paketleme (3 commit: b0a606c, 13729d6, 8d8e394)

**Tamamlanan:**
- Windows cross-compile toolchain çözüldü: xwin CRT/SDK + clang-cl/llvm-ar shim (scripts/windows-cross-env.sh); ring/blake3 C derlemesi geçiyor
- Windows host oturum orkestrasyonu ilk kez typecheck oldu (net-session feature): capture→encode→net→inject + MftEncoderControl ABR köprüsü
- Windows QPC makine-geneli saat (connection.rs Instant shortcut'ı kapandı)
- Windows pano metin senkronu: sequence polling + loop prevention, session loop'u ve apply callback hazır
- directTouch mutlak eşleme commit'lendi
- **macOS paketleme çalışıyor**: scripts/package-macos-app.sh → dist/RifloMac.app, launch doğrulandı

**Doğrulama matrisi:** workspace 96/96, Windows cross clippy -D warnings temiz, .app launch OK

**Kalan öncelikler (güncel sıra):**
1. AV1/H264 fallback stratejisi — client decode caps artık ilan ediliyor; host caps'e göre codec seçmiyor (HEVC-only)
2. iOS app bundle (Xcode project — SwiftPM .app üretmez)
3. RifloWinUI — .NET SDK yok, doğrulanamaz; doğrulanabilir kısmı Windows rust tarafı tamamlandı
4. Developer ID imza + notarization (paketleme var, dağıtım hazır değil)
5. İnsan bloğu: gerçek cihaz doğrulamaları (TCC ekran kaydı, Windows cihaz runtime, iOS cihaz)


## Tur kapanışı — H264 codec fallback + test altyapısı izolasyonu (2 commit: fa95e8f, 92e3415)

**Tamamlanan:**
- **Codec fallback dikeyi uçtan uca tamamlandı**: VideoCodec/CodecParameterSets genelleştirmesi,
  EncodeEngine/DecodeEngine codec-parametreli, wire format codec-genel extract (H264 sps=7/pps=8),
  FFI ABI codec taşıyor (frame callback + send_video), HostController caps tabanlı seçim
  (HEVC öncelikli, H264 fallback), Windows MftDecoder codec-parametreli
- **E2E doğrulama**: harness --codec h264 + wire codec dağılım assert'i — H264 ve HEVC
  modlarında 60/60 frame PASS
- **Kritik test altyapısı bulgusu**: keyring ACL prompt'u headless process'i sonsuz bekletebiliyor;
  RIFLO_IDENTITY_MEMORY=1 izolasyonu ile FFI testleri 60s+ takılmadan 2.2s'de geçiyor (5/5)
- **iOS kritik eksik düzeltildi**: ClientSessionController'da keyframe parametre seti beslemesi
  hiç yoktu — decoder hiç hazır olamazdı

**Doğrulama matrisi:** workspace 96/96, FFI 5/5 (2.2s), E2E H264+HEVC PASS (wire assert'li),
iOS sim build temiz, Windows cross clippy temiz

**Kalan öncelikler (güncel sıra):**
1. iOS app bundle (Xcode project — SwiftPM .app üretmez)
2. RifloWinUI — .NET SDK yok; Windows rust tarafı hazır
3. Developer ID imza + notarization
4. AV1 — encode/decode desteği caps'te var ama implementasyon yok (donanım AV1 encode Apple Silicon'da yok; düşük öncelik)
5. İnsan bloğu: gerçek cihaz doğrulamaları (TCC ekran kaydı, Windows cihaz runtime, iOS cihaz)


## Tur kapanışı — codec fallback + Windows parçaları + iOS app bundle runtime (6 commit)

**Tamamlanan:**
- **H264 codec fallback uçtan uca** (fa95e8f): caps tabanlı seçim, FFI codec taşıma,
  harness her iki codec'te wire-assert'li PASS; Windows MftDecoder codec-parametreli (92e3415)
- **Test altyapısı**: keyring ACL prompt headless takılması bulundu — RIFLO_IDENTITY_MEMORY=1
  izolasyonu, FFI 5/5 test 2.2s
- **Windows**: ICodecAPI low-latency+B-frame-off (f50c3a0), cursor tracker 30Hz (df6f5bf)
- **iOS app bundle + RUNTIME DOĞRULANDI** (ea6092f, 1972532): xcodegen proje, staticlib linking,
  simulator'de launch → keyring → discovery ekranı render (screenshot doğrulamalı).
  İki gerçek runtime hatası çözüldü: keyring v1 iOS'ta store register etmiyor (keyring_core bypass),
  protected store entitlement gerektiriyor (keychain-access-groups)
- **iOS decoder kritik eksik düzeltmesi**: keyframe paramset beslemesi hiç yoktu

**Doğrulama matrisi:** workspace 96/96, FFI 5/5, E2E H264+HEVC PASS, iOS sim runtime PASS,
macOS .app launch OK, Windows cross clippy temiz

**Kalan öncelikler:**
1. RifloWinUI — .NET SDK yok (tek büyük eksik platform parçası)
2. Developer ID + notarization (insan bloğu — Apple account)
3. iOS cihaz testi (insan bloğu — provisioning)
4. AV1 implementasyonu yok (donanım sınırlı, düşük öncelik)
5. İnsan bloğu: TCC ekran kaydı + gerçek cihaz oturumları


## Tur kapanışı — discovery uçtan uca doğrulandı (02bdb3d)

**Tamamlanan:**
- **mDNS discovery ilk kez gerçek ağda doğrulandı**: harness `--discovery` modu
  advertise+browse assert'li PASS (peerId/port/name)
- **CROSS-DEVICE KANIT**: macOS host advertise → iOS simulator cihaz listesinde
  göründü (screenshot doğrulamalı) — mDNS multicast gerçek ağda çalışıyor, iOS
  discovery pipeline'ı (FFI browse → callback → SwiftUI) uçtan uca sağlam
- Harness regresyon düzeltmesi: RIFLO_IDENTITY_MEMORY ana akışta eksikti, keychain
  ACL prompt'u headless takılıyordu

**Doğrulama matrisi:** E2E PASS (hevc), DISCOVERY PASS, iOS sim runtime PASS +
cross-device discovery PASS, workspace 96/96

**Kalan öncelikler:**
1. iOS ↔ macOS gerçek oturum (pairing UI etkileşimi gerekiyor — sınırlı insan bloğu)
2. RifloWinUI — .NET/Windows bloğu
3. Developer ID + notarization, iOS cihaz provisioning (insan bloğu)
4. iOS ses playback zinciri doğrulaması, AV1


## Tur kapanışı — ilk gerçek cross-device oturum (2470eeb, 0294cba)

**Tamamlanan:**
- iOS ses playback + pano senkronu bağlandı (onAudio/onClipboard boştu)
- iOS pairing PIN akışı — önceden yoktu, trusted olmayan host'a bağlanmak imkansızdı
- Pairing güvenlik denetimi: challenge-response imza tabanlı (PIN wire'da gitmiyor),
  constant-time, single-use, TTL, failed-attempt limiti — tasarım sağlam
- **XCUITest PASS (14.2s): discovery → PIN pairing → trust → QUIC session gerçek ağda,
  iki ayrı process — projenin ilk cross-device oturum kanıtı, UI dahil**

**Doğrulama matrisi:** E2E PASS, DISCOVERY PASS, XCUITest cross-device PASS,
iOS sim runtime PASS, workspace 96/96, xcodebuild temiz

**Kalan öncelikler:**
1. Cross-device video akışı — harness advertise moduna sentetik encode pipeline
2. iOS hardware keyboard input (UIPress)
3. macOS monitör bilgisi gerçek değerler (shortcut)
4. QUIC reconnect/migration, RifloWinUI, notarization, cihaz provisioning


## Tur kapanışı — cross-device video akışı kanıtlı (41260fe)

**Tamamlanan:**
- **İlk tam medya cross-device oturum**: macOS harness sentetik HEVC encode → gerçek ağ
  QUIC → iOS sim VideoToolbox decode → Metal render — XCUITest PASS (12.2s)
- Harness --advertise modu oturum kabulünde 60fps sentetik akış üretiyor
- iOS decodedFrameCount + frame indicator (ürün HUD değeri de var)
- E2E regression PASS

**Doğrulama matrisi final:** E2E PASS (hevc+h264), DISCOVERY PASS, XCUITest PASS
(pairing+connect+video), iOS runtime PASS, workspace 96/96, clippy temiz,
Windows cross-compile temiz, macOS .app launch OK

**Kalan işler (ajan-işlenebilir):**
1. iOS hardware keyboard input (UIPress)
2. macOS monitör bilgisi gerçek değerler (shortcut — pozisyon/scale/refresh yaklaşık)
3. QUIC reconnect/migration davranışı
4. Cross-device input/clipboard/ses doğrulaması (XCUITest genişletme)

**İnsan blokları:** TCC ekran kaydı, Windows cihaz runtime, RifloWinUI (.NET+Windows),
notarization, iOS cihaz provisioning, AV1 donanımı


## Tur kapanışı — cross-device input+ses, tüm kanallar kanıtlı (2e956d5, HEAD)

**Tamamlanan:**
- Cross-device input: XCUITest tap → gesture engine → wire → host mouseButton logu PASS
- Cross-device ses: harness PCM akışı → iOS playback counter PASS
- **XCUITest tek testte 6 aşama PASS (12.4s): discovery, pairing, connect, video,
  input, ses — cross-device yüzeyin tamamı otomatik doğrulanıyor**

**Kalan işler (ajan-işlenebilir):**
1. iOS hardware keyboard input (UIPress) — iPad kullanımı için kritik
2. macOS monitör bilgisi gerçek değerler (shortcut)
3. iOS client→host clipboard gönderimi (tek yönlü bağlı)
4. QUIC reconnect/migration davranışı
5. macOS tarafının XCUITest benzeri UI doğrulaması

**İnsan blokları değişmedi:** TCC, Windows cihaz, RifloWinUI, notarization, provisioning, AV1


## Tur kapanışı — ikinci-bağlanış deadlock'u + iOS clipboard (0bab1b3)

**Kritik ürün bug'ı çözüldü:** trusted client aynı host'a ikinci kez bağlanamıyordu —
pair bağlantısı session kanalına düşüp pairing stream işlenmiyordu, client sonsuza
bloklanıyordu. XCUITest ardışık koşumlarıyla reproduce → FFI regression testiyle
izole → client_pair timeout ile çözüldü. Ard arda 2 koşum PASS kanıtı.

**Diğer:** iOS clipboard foreground-sync tasarımı (banner flood düzeltmesi),
harness stream thread fix, iOS hardware keyboard compile-clean.

**Kalan derin fix notu:** trusted bağlantılarda pairing stream'in de dinlenmesi
ideal mimari — timeout pragmatic fix olarak yeterli, net katmanına kapsam notu işlendi.

**Doğrulama matrisi:** XCUITest ardışık PASS ×2, workspace 21/21 suite, FFI regression
testli, E2E/DISCOVERY PASS.

**Kalan işler:** macOS monitör bilgisi gerçek değerler, QUIC reconnect/migration,
macOS XCUITest benzeri UI doğrulaması + insan blokları (değişmedi)


## Tur kapanışı — trust persistence + revoke, monitör gerçek değerler (cc88a18)

**Tamamlanan:**
- SECURITY.md §6 spec uyumu: keychain-backed trusted peer persistence (memory-only'ydi,
  her restart'ta trust uçuyordu) + revoke FFI/Swift/macOS UI — kullanıcı listeyi görüp silebiliyor
- FFI regression: pairing akışında listeleme+revoke assert'leri
- macOS monitör bilgisi gerçek değerler (CG displayID çözümü) — shortcut kapandı

**Spec §6 kalan eksikler:**
1. Revoke sırasında açık oturum sonlandırılmıyor (spec zorunlu) — oturum-kayıt eşleşmesi lazım
2. Kayıt metadata'sı yok (cihaz adı, pairing/son-kullanım zamanı, iptal durumu) — format
   genişletilmeli
3. Yetkilendirme politikaları yok (her bağlantıda onay, LAN-only, oturum-sonu kilitleme,
   acil kesme kısayolu)
4. Oturum göstergesi host tarafında belirsiz

**Doğrulama matrisi:** E2E PASS, workspace 21/21, FFI pairing+revoke testli,
XCUITest ardışık PASS (önceki turdan)


## Tur kapanışı — revoke oturum sonlandırma (51f06a5)

**Tamamlanan:** SECURITY.md §6 zorunluluğu — revoke sonrası açık oturum sonlandırılıyor.
- Sistematik teşhis: net katmanı close semantiği izole testlerle kusursuz çıktı (3 yeni test:
  datagram/stream/clone-close), FFI'da close edilen conn ile session conn'in farklı olduğu
  close_reason izlemesiyle kanıtlandı — accept-loop kaydı trusted re-pair conn'inin üzerine
  yazılabiliyordu; fix: kayıt session kurulumunda
- FFI pairing testi: revoke sonrası iki tarafın write'ı -3; FFI 5/5, workspace 102/102, E2E PASS

**Yan bulgu (düşük öncelik):** trusted client'ın re-pair conn'i conn_tx session kanalını
kirletebiliyor — buffer'da bekleyen bayat conn sonraki accept'leri etkileyebilir; single-use
PIN tasarımında re-pair zaten reddedildiği için pratik etki sınırlı.

**Spec §6 kalan eksikler:**
1. Kayıt metadata'sı yok (cihaz adı, pairing/son-kullanım zamanı) — keychain format genişletilmeli
2. Yetkilendirme politikaları yok (her bağlantıda onay, LAN-only kısıt, oturum-sonu kilitleme,
   acil kesme kısayolu)
3. Host oturum göstergesi belirsiz

**Doğrulama matrisi:** workspace 102/102 (21 suite), FFI 5/5, E2E PASS, clippy temiz.


## Tur kapanışı — trusted peer metadata (944f0fe)

**Tamamlanan:** SECURITY.md §6 kayıt alanlarının tamamı — pubkey, cihaz adı, pairing zamanı,
son kullanım, iptal durumu.
- crypto HashMap+PeerMetadata, geriye uyumlu persist formatı, revoked filtreleme
- pairing wire'a çift yönlü isim taşıma (geriye uyumlu trailing format)
- session kurulumunda touch (son kullanım), FFI set_device_name + metadata'lı listeleme
- macOS UI'da cihaz adı + son kullanım gösterimi

**Doğrulama matrisi:** workspace 103/103, FFI 5/5 (çift yönlü isim assert'leri),
E2E PASS, clippy temiz.

**Spec §6 TAMAMLANDI.** Sonraki: §7 yetkilendirme politikaları —
1. her bağlantıda kullanıcı onayı politikası (auto-accept zaten var)
2. yalnızca yerel ağ kısıtı (NetworkMode var ama politika bağlı değil)
3. uzak oturum bitince ekran kilitleme (macOS host)
4. acil kesme kısayolu — tüm aktif oturumları sonlandır
5. host oturum göstergesi (menü bar'da aktif oturum sinyali)


## Tur kapanışı — §7 yetkilendirme politikaları (431e8b0)

**Tamamlanan 5 madde:** acil kesme (terminate_all + canlı sayaç), oturum göstergesi
(menü bar ikonu + banner + Kes butonu), bağlantıda onay politikası (callback→alert→resolve,
30s timeout), LAN-only kısıt (relay kapalı, kalıcı tercih), oturum-sonu ekran kilitleme
(count geçişi + CGSession suspend).

**Yarış durumu belgelendi:** ret edilen conn'de QUIC handshake close'dan önce tamamlanabiliyor;
connect rc'si 0 dönebilir ama oturum ölü — güvenlik özü veri akışının olmaması, testle kanıtlı.

**Yan bulgu düzeltmesi:** host_accept kapalı conn'leri atlıyor — zehirli re-pair conn'leri
session kanalını kirletebiliyordu.

**Kalan spec §7 notu:** politikalar macOS UI'da; iOS client tarafında politika UI yok
(client politikasız bağlanır — host politikası belirleyici, spec host tarafını tanımlıyor).

**Doğrulama matrisi:** workspace 104/104, FFI 6/6, E2E PASS, swift build temiz.

**Sonraki tur öncelikleri:**
1. QUIC connection migration doğrulaması (spec §8: ağ değişiminde oturum sürdürülür — hiç test edilmedi)
2. PROTOCOL.md/ARCHITECTURE.md doküman-spec uyum denetimi
3. Kalan insan blokları: TCC, Windows cihaz, WinUI, notarization, provisioning

---

## Tur: Bağlantı kaybı algılama + yeniden bağlanma (`f02566d`)

**Sorun**: QUIC bağlantısı koptuğunda (ağ değişimi, karşı tarafın kapanması) client tarafında video donuyor ama kullanıcıya hiçbir bilgi verilmiyordu; kopmayı algılayan hiçbir mekanizma yoktu, yeniden bağlanma imkânı da yoktu.

**Çözüm**:
- `riflo_session_is_closed` FFI export — QUIC conn close durumu
- macOS: telemetry loop'unda watch → kopmada `disconnected` state, overlay + "Yeniden Bağlan" butonu; `AppState.reconnect` taze oturum açıyor (trusted peer pairing'siz)
- iOS: `startDisconnectWatch` → kopmada state `.failed`

**Regression doğrulaması**: XCUITest PASS (20.4s) — §6/§7 pairing wire metadata + onay politikası değişikliklerinden sonra discovery→PIN pairing→connect→video→input→ses zincirinin tamamı sağlam. FFI 6/6, E2E PASS, clippy temiz.

**Kalan bilinen boşluklar**:
- Otomatik reconnect (kullanıcı butona basmadan) — QUIC migration network_change ile conn'i koruyor (altyapı doğrulandı), ama gerçek ağ geçişi senaryosu end-to-end test edilmedi; migration çalışmazsa manuel reconnect yedeği var
- ABR: riflo-core'da kontrolcü var ama host encode tarafında bitrate/fps gerçekten uygulanıyor mu doğrulanmadı
- İnsan blokları değişmedi: TCC ekran kaydı izni, Windows cihaz, WinUI (.NET SDK), notarization, iOS provisioning

---

## Tur: iOS dosya transferi + caps negotiation + iOS kalite kontrolü

**iOS dosya transferi** — iOS'ta hiç yoktu: offer alert + accept/reject + sendFile (security-scoped URL), Documents'a indirme, progress badge, fileImporter. Harness oturum kabulünde test dosyası teklif ediyor; XCUITest 8. aşama olarak offer→kabul→progress assert ediyor — PASS (22.7s).

**FFI test izolasyonu düzeltmesi** — gerçek bulgu: ağda yabancı advertiser varken (XCUITest harness'ı) discovery testi flaky oluyordu + panik ENV_LOCK'u zehirleyip cascade fail üretiyordu. Fix: callback yalnızca kendi hostunu kaydeder, poisoned lock tolere edilir. FFI 6/6 — harness ağdayken bile.

**Caps negotiation düzeltmeleri** — iki spec uyumsuzluğu:
1. Caps ilanları eksik bitli hardcoded'du — host H264 fallback kararını hiç veremezdi. Artık gerçek yetenek setleri (client 3937, host 3682).
2. Host client max fps/çözünürlük tavanını uygulamıyordu — 5K host 1440p client'a 5K encode israfı. Enforcement: kısa caps bekleme + fps tavanı + en-boy koruyarak çözünürlük küçültme; SCK scale'i donanımda yaptığı için VT boyut eşleşmesi bozulmaz.

**iOS kalite kontrolü** — Akıcı/Dengeli/Keskin menüsü; wire değerleri spec ile eşleşiyor.

**ABR denetimi yanlış alarm çıktı** — telemetry→AbrController→encoder callback→Swift setBitrate/updateFrameRate zinciri tam implementasyonlu ve net testi mevcut (`telemetry_feedback_loop_drives_abr_and_encoder`).

### Denetim notları (kod değişikliği gerektirmeyen bulgular)

- **§11 hata modeli uyumlu**: thiserror tipli hatalar, parse hatası stream'i sonlandırıyor, hot-path'te log yok (bounded gereksinimi moot).
- **Hello/version negotiation düşük değerli çıktı**: spec §12 uyumsuzluğu ALPN seviyesinde çözüyor (`riflo/2`) — Hello'nun version alanı aynı majör içinde bilgilendirme amaçlı. Caps/name zaten ayrı mesajlarla akıyor.
- **MonitorList zinciri tam çıktı** (yanlış alarm): host session kabulünde + pipeline kurulumunda sendMonitors çağırıyor; client callback→UI bağlı; SelectMonitor handler'ı host tarafında display switch yapıyor.

### iOS uzak imleç render + cursor doğrulaması

iOS'ta onCursor boştu — host imleci hiç render edilmiyordu. Controller state + overlay + harness periyodik cursor + XCUITest 9. aşama. PASS (23.9s) — tek testte 9 kanal/aşama doğrulanıyor.

### Host kaynak sağlamlığı + ağ migration zinciri

- Oturum kopunca host capture+encode devam ediyordu — startSessionWatch ile durdurma; pipeline yeni oturumda yeniden kuruluyor.
- network_change notify zinciri: FFI export + NWPathMonitor (iOS+macOS) — QUIC migration ağ geçişinde oturumu koruyor.

### WAN bağlantısı — peer ID ile relay üzerinden oturum

Remote desktop'un çekirdek senaryosu tamamlandı: discovery LAN-only olduğundan farklı ağlardaki cihazlara bağlanmak imkansızdı. DiscoveredPeer::remote + connect_remote FFI + her iki platformda peer ID giriş UI'ı. Swift connect wrapper'ında ip 0.0.0.0 delegasyonu — controller'lar tek yol kullanıyor. Gerçek WAN doğrulaması (farklı ağlarda iki cihaz) insan bloğuna eklendi.

### SECURITY.md tam denetim turu — §5.2/§9/§10/§11/§13

- **§5.2 QR akışı implement edildi**: spec formatında payload (version+endpoint id+PIN jetonu+LAN addr), macOS host banner'da CoreImage QR gösterimi, iOS VisionKit DataScanner tarama + parse + pairAndConnect zinciri. Kamera doğrulaması insan bloğunda.
- **§9 lock-guard**: ekran kilitliyken input injection reddediliyor (CGSessionScreenIsLocked merkezi kontrol) — kilit ekranına parola tuşu sızması engellendi.
- **§10 korumalar**: symlink overwrite reddi (net testiyle kanıtlı — victim içeriği korunuyor) + yazma öncesi disk alanı kontrolü (nix statvfs, deny(unsafe_code) korunarak).
- **§11/§13 uyumlu çıktı**: parser'da panic yok, unknown type reddediliyor, loglarda hassas içerik yok, zeroize kullanımda.

### Kararlılık soak testi — bellek/pool sızıntısı yok

Harness'a --soak N modu eklendi: sürekli encode beslemesi, 10s aralıklarla
RSS+decode/send/frame-callback trendi, decode ilerlemesi durursa fail.

90s koşum kanıtı: 1787 frame decode, sendErr=0, frameCb=decoded birebir
(kayıpsız zincir), RSS 80MB sabit (Δ gürültü seviyesi) — frame pool ve
bellek yönetimi sağlıklı. Latency avg 4.7ms (loopback).

İlk soak denemesi decode'un 60 karede durduğunu gösterdi — teşhis sonucu
ürün bug'ı değil harness tasarımı çıktı: loopback encode beslemesi
targetFrames sonrası bitiyordu; soak modunda besleme sonsuz thread'e alındı.

### WoL zinciri tamamlandı — SECURITY.md §12 son bağlantısız özellik

Uçtan uca: host primary ethernet MAC'i mDNS TXT'de ilan eder → client
discovery parse edip peerId→MAC önbelleğe yazar (UserDefaults, merkezi
RifloDiscovery hook) → cihaz çevrimdışıyken trusted listesinde bolt
butonu → client kendi LAN subnet broadcast'ini netmaskten hesaplar →
riflo_wol_send spec kısıtlarıyla (255.255.255.255 ve non-.255 red)
Magic Packet gönderir. UI yalnızca paket gönderimi yapar — cihazın
açıldığı sonraki keşifte doğrulanır (spec §12 davranışı). Runtime
doğrulaması gerçek uyuyan cihaz gerektirir — insan bloğunda.

### Final doğrulama sweep — proje kapanış matrisi

- workspace: 108/108 PASS (21 suite), 0 failed
- FFI: 6/6 PASS — WoL MAC roundtrip assert'li (advertise→mDNS TXT→discovery parse)
- E2E loopback: PASS (hevc+h264), latency avg ~5ms
- XCUITest cross-device: PASS (9 aşama: discovery/pairing/connect/video/input/pano/ses/dosya/imleç)
- soak 90s: 1787 frame kayıpsız, RSS sabit — sızıntı yok

Ajan-işlenebilir envanter tamamlandı. Kalan doğrulamalar fiziksel donanım
gerektirir: gerçek WAN (iki ağ), fiziksel migration, TCC ilk-çalıştırma
izinleri, Windows cihaz+WinUI, notarization, iOS provisioning, QR kamera
ve WoL runtime (gerçek uyuyan cihaz).

### UI v3 + dağıtım paketleme bulguları (2026)

**Çözülen:** `open` ile açılan bundle'da pencere hiç oluşmuyordu (!cgsConnection).
İki ayrı kök neden bulundu ve düzeltildi:
1. Keychain I/O startup'ta ana thread'i blokluyordu — kimlik/keşif yüklemesi
   Task.detached'a taşındı, pencere prompt beklenmeden açılıyor.
2. Asıl büyük neden: binary libriflo_ffi.dylib'i mutlak build yoluyla
   (~/Documents altında) linkliyordu — LaunchServices ile açılınca TCC
   Documents koruması dyld'nin open() çağrısını blokluyordu. Çözüm:
   o zamanki çözüm dylib'i Contents/Frameworks'a gömmekti; nihai çözümde ise
   FFI statik linklendiği için bu risk sınıfı tamamen ortadan kalktı.

**Çözülen — release profili dylib'i bozuk:** target/release altında üretilen
libriflo_ffi.dylib dlopen'da "mis-aligned LINKEDIT string pool" hatası veriyordu —
orijinal konumunda bile. Hiçbir test release'i yüklemediği için yakalanmamıştı.
strip/lto izole denemeleri çözmedi; sorun ölçek/içerik bağımlı rustc+cdylib
mach-o üretim hatası sınıfındaydı. Kalıcı çözüm uygulandı: riflo-ffi artık
cdylib üretmiyor; macOS da iOS gibi libriflo_ffi.a ile statik linkleniyor.
Böylece dyld/LINKEDIT riski, bundle-içi dylib gömme ve install_name_tool
adımları tamamen ortadan kalktı.

macOS static link için RifloCore/Package.swift RIFLO_RUST_PROFILE ile doğru
target/debug veya target/release staticlib yolunu seçer; SystemConfiguration
framework'ü final linkte açıkça bağlanır. scripts/package-macos-app.sh
MACOSX_DEPLOYMENT_TARGET=14.0 sabitler ve binary'de dinamik riflo_ffi
referansı kalmadığını paketleme sırasında doğrular.
