# Riflo Mimari Şartnamesi

Durum: hedef şartname. 2026-11-26 uygulama: C ABI (`riflo-ffi`), UniFFI yok. Windows arayüzü `riflo-winapp` (tray + yerel pencere); WinUI 3 yok. `RifloService` yok. Oturum, pano ve dosya `riflo-net` içindedir. Güncel iş listesi `AGENTS.md`.  
Kapsam: macOS, Windows ve iOS arasında yerel ağ öncelikli, düşük gecikmeli uzak masaüstü.

## 1. Mimari Hedefler

Riflo üç ayrı uygulama değil, platform katmanları ince olan tek bir sistemdir. Ağ, protokol, kimlik, oturum durumu, giriş normalizasyonu, ses ve adaptif bitrate kararları Rust çekirdeğinde tutulur. Platform tarafı yalnızca şu işleri yapar:

- ekran ve sistem sesi yakalama,
- donanım video kodlama/çözme,
- GPU yüzeyine sıfır kopyalı sunum,
- OS giriş enjeksiyonu,
- OS güvenli anahtar deposu ve kullanıcı arayüzü.

Kesin sınırlar:

1. Electron, Chromium, WebView, React Native ve Flutter yoktur.
2. Medya yolunda CPU belleğine zorunlu olmayan kopya yoktur.
3. Telemetri yalnızca ölçülmüş değerleri gösterir; ölçülemeyen alan `N/A` olur.
4. Hot-path döngülerinde kare başına heap tahsisi yapılmaz; frame pool, ring buffer ve yeniden kullanılan encode buffer zorunludur.
5. Üretim kodunda `unwrap`, `expect`, `panic`, `unimplemented` yoktur.

## 2. Katman ve Crate Sınırları

```text
┌──────────────────────────────────────────────────────────────┐
│ Yerel UI                                                     │
│ macOS SwiftUI/AppKit · iOS SwiftUI · Windows WinUI 3         │
└──────────────▲────────────────────────────────┬─────────────┘
               │ UniFFI kontrol/durum           │ C ABI medya/giriş pointerları
┌──────────────┴────────────────────────────────▼─────────────┐
│ riflo-ffi                                                   │
│ oturum API'si, event callback'leri, zero-copy frame köprüsü │
└──────────────▲────────────────────────────────┬─────────────┘
               │ tipli sonuçlar                 │ ham frame/NAL/giriş bufferları
┌──────────────┴────────────────────────────────▼─────────────┐
│ riflo-core                                                  │
│ oturum durum makinesi, ABR, FEC/PLI, imleç, pano, dosya     │
├──────────────────────────────────────────────────────────────┤
│ riflo-net                                                   │
│ QUIC, LAN keşfi, NAT traversal, relay, WoL                  │
├──────────────────────────────────────────────────────────────┤
│ riflo-protocol                                              │
│ sabit ikili başlıklar, stream/datagram codec'leri           │
├──────────────────────────────────────────────────────────────┤
│ riflo-crypto                                                │
│ Ed25519 kimlik, OS key-store arayüzü, pairing ilkelleri     │
└──────────────────────────────────────────────────────────────┘
```

Platform host motorları çekirdeğin altına değil, platform adapter katmanına yerleşir:

- `RifloMac`: ScreenCaptureKit, VideoToolbox, Metal, CGEvent.
- `riflo-host-win` + `RifloService`: DXGI Desktop Duplication, MFT/NVENC/AMF/QSV, D3D11, SendInput, WASAPI.
- `RifloShared`: Apple tarafında ortak Metal renderer ve VideoToolbox decoder.

## 3. Bağlantı ve Oturum Kurulumu

Bağlantı önceliği sırasıyla:

1. **LAN:** `_riflo._udp.local.` mDNS kaydından `EndpointId` ve doğrudan UDP adresleri öğrenilir. QUIC doğrudan bu adrese bağlanır.
2. **P2P:** LAN yoksa iroh hole-punching akışı kullanılır. Relay yalnızca ilk karşılaşma ve NAT traversal yardımcısıdır.
3. **Relay:** Simetrik NAT veya kısıtlı ağda trafik şifreli QUIC olarak relay üzerinden akmaya devam eder. Relay düz metin medya veya giriş göremez.
4. **WoL:** Çevrimdışı/uykuda bilinen cihaz için yerel ağa Magic Packet gönderilir. WoL yalnızca katman-2 erişimi olan ağlarda anlamlıdır.

QUIC bağlantısı `riflo/1` ALPN ile kurulur. Ed25519 `EndpointId` bağlantının kimliğidir. Kimlik doğrulaması kadar yetkilendirme de zorunludur: host, peer `Trusted Peers` listesinde değilse oturumu kapatır.

## 4. QUIC Kanal Modeli

| Kanal | Taşıma | Öncelik | Veri |
|---|---|---:|---|
| `AudioDatagram` | QUIC datagram | en yüksek | 20 ms Opus çerçeveleri |
| `VideoDatagram` | QUIC datagram | yüksek | MTU güvenli video NAL parçaları |
| `InputStream` | reliable stream | en yüksek | HID scancode, fare, imleç koordinatı |
| `ControlStream` | reliable stream | yüksek | capability, monitör, kalite, telemetri, PLI/IDR |
| `ClipboardStream` | reliable stream | normal | pano metadata ve içerik |
| `FileTransferStream` | reliable stream | düşük | kotalı dosya aktarımı |

Detaylı bit düzeni `PROTOCOL.md` içindedir.

## 5. Medya Boru Hattı

### 5.1 Gönderici: macOS

```text
ScreenCaptureKit SCStream
  └─ CVPixelBuffer (IOSurface-backed)
      └─ VTCompressionSession (HEVC/AV1/H.264, real-time low-latency)
          └─ encoded sample / NAL pool
              └─ riflo-net video fragmenter
                  └─ QUIC unreliable datagram
```

Kurallar:

- `showsCursor = false`; imleç ayrı kanaldan gider.
- B-frame kapalıdır.
- `RealTime = true`, `MaxFrameDelayCount = 1`, low-latency rate control açıktır.
- Capture timer ekran yenileme hızına uyur; değişiklik yoksa idle FPS düşürülür.

### 5.2 Gönderici: Windows

```text
IDXGIOutputDuplication
  └─ ID3D11Texture2D
      └─ MFT/NVENC/AMF/QSV encoder (aynı D3D11 device/context)
          └─ encoded bitstream pool
              └─ riflo-net video fragmenter
                  └─ QUIC unreliable datagram
```

`GetFrameDirtyRects` ve `GetFrameMoveRects` yalnızca yakalama/encode kararlarını iyileştirmek için kullanılır; bitstream bütünlüğünü bozan güvensiz kısmi güncelleme protokolü uygulanmaz.

### 5.3 Alıcı: Apple

```text
QUIC datagram reassembly
  └─ access unit / frame buffer pool
      └─ VTDecompressionSession
          └─ CVPixelBuffer
              └─ CVMetalTextureCache
                  └─ Metal shader NV12/P010 → RGB
                      └─ CAMetalLayer
```

### 5.4 Alıcı: Windows

```text
QUIC datagram reassembly
  └─ access unit / frame buffer pool
      └─ D3D11VA / Media Foundation decoder
          └─ ID3D11Texture2D
              └─ IDXGISwapChain1 / WinUI SwapChainPanel
```

## 6. Thread ve Zamanlama Modeli

Amaç, hiçbir thread'in UI'yı bloklamaması ve medya hot-path'lerinin kısa, öngörülebilir çalışmasıdır.

| Thread/görev | Sorumluluk | Kural |
|---|---|---|
| UI main | pencere, HUD, kullanıcı aksiyonu | network/encode/decode çağrısı bloklamaz |
| capture | OS frame callback | frame sahipliğini encoder kuyruğuna devreder |
| encoder | codec submission | blocking encoder callback'lerinde ağ I/O yapılmaz |
| network runtime | QUIC I/O, stream/datagram | bounded queue; tıkanınca eski video düşer |
| decoder | compressed frame decode | render'a yalnızca hazır yüzey teslim eder |
| render/present | Metal/D3D sunumu | vsync/ProMotion uyumlu, back-pressure uygular |
| input injector | OS input injection | sıralı ve düşük gecikmeli; dosya işiyle asla paylaşılmaz |
| audio | capture/playback | 20 ms sabit çerçeve, adaptif jitter buffer |

Tokio yalnızca ağ ve kontrol görevleri için kullanılır. GPU API callback'leri doğrudan Tokio runtime üzerinde uzun süre bloklamaz.

## 7. Gecikme ve Kaynak Bütçesi

LAN 1080p60 için camdan cama hedef `< 15 ms` şu şekilde bölünür:

| Aşama | Hedef |
|---|---:|
| capture teslimi | ≤ 2 ms |
| hardware encode | ≤ 4 ms |
| packetize + QUIC transmit | ≤ 1 ms |
| LAN propagation/jitter | ≤ 2 ms |
| reassembly + decode submit | ≤ 3 ms |
| render/present | ≤ 3 ms |
| **Toplam** | **≤ 15 ms** |

Kaynak hedefleri:

| Durum | Hedef |
|---|---:|
| macOS idle agent RAM | < 50 MB |
| Windows idle agent RAM | < 65 MB |
| iOS idle RAM | < 45 MB |
| aktif 1080p/1440p akış RAM | < 180 MB |
| aktif akış CPU | < %10 |

Bu değerler release profilde `footprint`, Instruments, Windows Performance Analyzer ve `tracing` ölçümleriyle doğrulanır.

## 8. Back-pressure ve ABR

Video datagramları güvenilir değildir. Eski video frame'i yeni frame'in önüne geçemez.

- Her access unit `frame_seq` taşır.
- Fragmenter MTU güvenli yük kullanır; varsayılan üst sınır 1200 byte UDP payload hedefiyle uyumludur.
- Reassembler, süresi geçen veya tamamlanamayan frame'i düşürür.
- Eksik keyframe veya uzun süre tamamlanamayan frame durumunda `RequestKeyframe` control mesajı gönderilir.
- ABR 100-200 ms ölçüm penceresinde RTT, jitter artışı ve kayıp oranını değerlendirir.
- Bitrate düşüşü 200 ms içinde uygulanır; gerekirse FPS kademesi 120 → 60 → 30 biçiminde iner.
- File transfer stream'i düşük önceliklidir ve ayrıca byte/sec kotasıyla sınırlanır.

## 9. Telemetri Gerçekliği

UI yalnızca şu kaynaklardan gelen değerleri gösterir:

- QUIC connection RTT ve kayıp istatistikleri,
- gerçek decode/render frame zamanları,
- encoder tarafından raporlanan bitrate/FPS,
- aktif path bilgisi (`LAN`, `P2P`, `Relay`) — path gözlemlenemediği durumda `N/A`,
- codec bilgisi — encoder capability negotiation sonucunda doğrulanmış codec.

Hiçbir alan varsayılan olarak `60 FPS`, `4 ms` veya benzeri sabit değerle başlatılmaz. Ölçüm yoksa UI alanı gizlenir veya `N/A` gösterir.

## 10. FFI Sınırı

İki ayrı köprü kullanılır:

1. **UniFFI:** cihaz listesi, pairing, oturum aç/kapat, ayarlar, tipli hatalar, güncel telemetri.
2. **C ABI:** yüksek frekanslı medya ve giriş verileri. Ham pointer + uzunluk veya paylaşımlı ring buffer kullanılır. Rust tarafında sahiplik açıkça belgelenir; callback sonunda pointer geçersiz olur.

UniFFI hot-path medya verisi taşımaz.

## 11. Hata Modeli

- Crate sınırlarında `thiserror` ile tipli hatalar kullanılır.
- UI'ya yalnızca güvenli, kullanıcı tarafından anlaşılır hata metni çıkar.
- Protokol parse hataları bağlantıyı reddeder; bellekte kısmi obje bırakılmaz.
- Network hot-path hataları bounded log örnekleme ile raporlanır; her paket için log yazılmaz.

## 12. Faz 1 Uygulama Kapsamı

Faz 1'de gerçeklenenler:

- `riflo-protocol`: ALPN, stream preamble, frame codec, datagram codec, ping/pong, video/audio fragment başlıkları.
- `riflo-crypto`: Ed25519 cihaz kimliği, imzalama/doğrulama, keyring tabanlı OS güvenli depolama arayüzü, bellek içi test store.
- `riflo-net`: iroh/QUIC endpoint, doğrudan LAN bağlantısı, `_riflo._udp.local.` mDNS advertiser/browser, trusted-peer kontrolü, stream yardımcıları, datagram ping/pong RTT ölçümü, WoL Magic Packet.
- LAN entegrasyon testleri: karşılıklı Ed25519 kimlik doğrulaması, reliable stream mesajlaşması, datagram RTT ölçümü.

Medya codec, giriş enjeksiyonu, ses ve UI bu fazın kapsamı dışındadır.

## Faz 2 Durumu

- `riflo-core`: MTU uyumlu video fragmenter, pool tabanlı reassembler (sıfır hot-path heap tahsisi), AIMD tabanlı ABR kontrolcüsü (kayıp/jitter tabanlı, 120/60/30 fps kademeli), oturum durum makinesi, hash önbellekli donanım imleç modeli.
- `riflo-net::DatagramDispatcher`: tek datagram kanalında ping/pong RTT ölçümü, video fragment ve ses yönlendirmesi; kanal doluyken eski-video düşürme ve gerçek düşme sayaçları. Faz 1'deki tek-tüketici sınırı kaldırıldı.
- `apps/apple/RifloMedia` (Swift): ScreenCaptureKit yakalama (showsCursor=false, NV12 IOSurface), VideoToolbox HEVC low-latency encode (B-frame kapalı, gerçek zamanlı), VTDecompressionSession decode, Metal NV12→RGB sıfır kopyalı çizim. Donanım encode→decode roundtrip'i sentetik NV12 karelerle test edildi; ekran yakalama yolu sistem izni gerektirdiği için bu ortamda çalıştırma doğrulaması yapılamadı.
- `crates/riflo-host-win` (Rust/windows-rs): DXGI Desktop Duplication yakalama (dirty-rect metaverisiyle) ve Media Foundation donanım HEVC encoder (NVENC/AMF/QSV, `MFCreateDXGISurfaceBuffer` ile GPU dokusundan sıfır kopyalı örnekleme). `x86_64-pc-windows-msvc` hedefinde çapraz derleme ve clippy temiz; Windows donanımında çalıştırma doğrulaması bu ortamda yapılamadı. ICodecAPI düşük gecikme/B-kare kontrolleri shortcut olarak işlendi.
