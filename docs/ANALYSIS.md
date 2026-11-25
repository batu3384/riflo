# Riflo Uçtan Uca Analiz ve Eksiklik Envanteri

Tarih: Faz 2 kapanışı sonrası. Bu belge, şartnameye göre mevcut durumu, tüm eksikleri ve öncelikli uygulama sırasını tanımlar. Her madde tamamlandıkça işaretlenir.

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
22. Dosya aktarımı (kotalı FileTransferStream) yok.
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
