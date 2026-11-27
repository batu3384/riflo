# Riflo

*English: Riflo is a personal remote-desktop system — macOS/iOS/Windows — built
on QUIC (iroh) with end-to-end encryption, hardware video encode/decode,
multi-session support and zero-config LAN discovery. The macOS and Windows
code is GPL-licensed open source; see the License section below.*

Kişisel uzaktan masaüstü sistemi: Mac'inize iPhone, iPad, başka bir Mac veya
Windows PC'den uçtan uca şifreli, düşük gecikmeli erişim. Bağımlılık yok —
bulut hesabı, abonelik, merkezi sunucu yok; cihazlarınız doğrudan konuşur.

## Özellikler

- **Uçtan uca şifreleme** — QUIC/TLS 1.3; anahtarlar cihazda üretilir, hiçbir
  sunucu trafiği göremez (relay kullanılsa bile)
- **Donanım video** — macOS'ta VideoToolbox HEVC/H.264, Windows'ta Media
  Foundation; "keskin metin" profili 4:4:4 tam renk için yazılım x264 kullanır
- **120 fps'e kadar** akış, uyarlanabilir bitrate, istemci fps tavanı anlaşması
- **Çoklu eşzamanlı oturum** — tek host'a birden çok istemci; paylaşılan
  yakalama/kodlama hattı (fan-out)
- **Çoklu monitör span** — iki ekran tek birleşik tuvalde, span-aware girdi
- **Sıfır yapılandırma** — LAN'da mDNS/Bonjour keşfi, internette iroh relay
  (isterseniz kendi relay'iniz: `docs/self-host-relay.md`)
- **Eşleştirme güvenliği** — tek kullanımlık PIN veya QR; 5 yanlış denemede
  kilit; cihaz bazında erişim kaldırma
- **Pano** (metin + PNG görsel, 16 MiB), **dosya aktarımı** ve uzak **dosya
  gezgini**, **oturum içi sohbet**, **mikrofon** (istemci → host hoparlörü)
- **Gizlilik kalkanı** — bağlantı sırasında fiziksel ekranı karartma (macOS)
- **iOS arka plan sürekliliği** — sesli oturum arka planda yaşar
- Windows host + client: tray uygulaması, QR eşleştirme, LAN keşfi,
  tek başına çalışan exe (statik CRT)

## Mimari

```
crates/            Rust çekirdek — ağ, protokol, kimlik, Windows host/client
  riflo-net        QUIC (iroh) taşıyıcı, oturum, eşleştirme, keşif
  riflo-protocol   wire format: video/ses/girdi/pano/dosya/sohbet
  riflo-ffi        C ABI köprüsü (Apple tarafı için)
  riflo-winapp     Windows tray uygulaması (host + client)
  riflo-host-win   Windows yakalama/kodlama/enjeksiyon
apps/apple/        Apple tarafı (Swift)
  RifloCore        FFI sarmalayıcı
  RifloMedia       yakalama, VideoToolbox/x264 encode, decode, Metal render
  RifloKit         macOS+iOS ortak oturum motoru ve UI
  RifloMac         macOS uygulaması (menü çubuğu + host)
  RifloIOSApp      iOS uygulaması
docs/              mimari, protokol, güvenlik modeli, ADR'ler
```

Detaylar: `docs/ARCHITECTURE.md`, `docs/PROTOCOL.md`, `docs/SECURITY.md`.

## Derleme

Önkoşullar: Rust (stable), Swift 6 / Xcode 26, macOS için `brew install x264`
(keskin profil). Windows hedefi için `cargo-xwin`.

```sh
cargo test --workspace                              # Rust çekirdek testleri
cd apps/apple/RifloMac && swift build               # macOS uygulaması
scripts/package-macos-app.sh release                # dist/Riflo.app
scripts/testflight-ios.sh                           # iOS .ipa
cargo xwin build --release --target x86_64-pc-windows-msvc -p riflo-winapp
```

Yeni FFI sembolü eklendikten sonra Swift derlemeden önce
`cargo build -p riflo-ffi` gerekir (statik kütüphane yenilenir).

## Güvenlik modeli

Tehdit modeli, eşleştirme kriptografisi ve bilinen sınırlar
`docs/SECURITY.md` dosyasında dürüstçe belgelenmiştir. Özet: kimlik Ed25519
anahtar çifti, trust-on-first-use yok — her cihaz açıkça eşleştirilir,
PIN tek kullanımlıktır ve brute-force kilitlidir.

## Lisans

Bu depo **GNU GPL v3 veya sonrası** ile lisanslıdır (`LICENSE`).

- macOS binary'si x264 (GPL v2+) içerir — bu yüzden dağıtılan macOS
  uygulaması GPL koşullarına tabidir ve kaynak karşılığı bu repodur.
- iOS ve Windows binary'leri x264 kodu **içermez**.
- Üçüncü taraf atıfları: `NOTICE`.

Telif hakkı © 2026 Batuhan Yüksel.
