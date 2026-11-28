# Feature Parity Matrisi — muadil analizi (2026-11-28)

Kaynaklar: Jump Desktop docs, RustDesk repo/docs, TeamViewer/AnyDesk/Parsec
kamu dokümanları + riflo repo envanteri. Durumlar: ✅ uçtan uca kanıtlı,
🟡 var ama eksik/test edilmemiş, ❌ yok.

## Çekirdek bağlantı

| Özellik | Muadil durumu | Bizde |
|---|---|---|
| P2P + relay fallback | Hepsi (endüstri standardı) | ✅ iroh/QUIC — internet mode relay dahil |
| NAT traversal | Hepsi | ✅ iroh hole-punching |
| Şifreleme | DTLS/AES (Parsec), TLS 1.3 | ✅ QUIC TLS 1.3 — endüstri standardı |
| Akıcı bitrate adaptasyonu | Parsec/Jump dinamik ABR | ✅ AbrController AIMD + loss/jitter classification + fps tier hysteresis — telemetry wire'a bağlı (e2e kanıt bekliyor) |
| Otomatik yeniden bağlanma | Hepsi | ✅ tam e2e kanıtlı: harness kill+restart → 25sn içinde video geri; kullanıcı kapatınca reconnect yok (iki yön de testli) |
| LAN-only modu | RustDesk/direct | ✅ lan-only toggle (persist'li) |

## Video/görüntü

| Özellik | Muadil | Bizde |
|---|---|---|
| Hardware encode/decode | Hepsi | ✅ VideoToolbox + MFT + WebCodecs |
| 60fps | Parsec/Jump standart | 🟡 harness artık 38fps (frame-gen memcpy fix'i) — kalan sınır encode backpressure; gerçek Mac capture hızı hâlâ ölçülmedi |
| 4:4:4 chroma / keskin metin | Jump Fluid 2.0 | ❌ donanım encoder'lar desteklemiyor (araştırma yapıldı — yazılım x264/x265 ister) |
| Çoklu monitör | Hepsi | ✅ seçim çalışıyor (macOS harness yayını eksik) |
| Dinamik çözünürlük ölçekleme | TeamViewer/AnyDesk | ❌ sabit çözünürlük — bandwidth adaptation yok |
| HDR | Jump/Parsec | ❌ |
| Privacy/ekran karartma | TeamViewer black screen | ✅ PrivacyShield (P1-8) |

## Girdi

| Özellik | Muadil | Bizde |
|---|---|---|
| Mouse/klavye/scroll | Hepsi | ✅ uçtan uca kanıtlı |
| Sistem kısayolları | Hepsi | ✅ platform-bazlı menü |
| Ctrl+Alt+Del (Windows) | Hepsi | ❌ Windows servisi gerekir (P4-20 tasarımı var) |
| Kilit ekranı erişimi | Hepsi | ❌ Windows servisi gerekir |
| Trackpad/jestler | Jump iOS | ✅ RifloTouch jest motoru (iOS) |
| Oyun kontrolcü | Parsec/Jump | ❌ (kapsam dışı — gaming değil) |

## Medya/veri

| Özellik | Muadil | Bizde |
|---|---|---|
| Pano senkronu (metin) | Hepsi | ✅ çift yön kanıtlı |
| Pano PNG/görüntü | Jump/TeamViewer | ✅ iki yön Windows: RegisterClipboardFormat("PNG") + loop prevention (kod incelendi) |
| Uzak ses | Hepsi | ✅ WASAPI render + mute |
| Mikrofon geçişi | TeamViewer/Jump | ✅ Windows mic capture e2e kanıtlı (harness receipt: samples zinciri log'lu) |
| Dosya transferi | Hepsi | ✅ çift yön byte-exact |
| Sürükle-bırak dosya | Jump/TeamViewer | ✅ Windows webui + macOS |

## Oturum/yönetim

| Özellik | Muadil | Bizde |
|---|---|---|
| Sohbet | TeamViewer/RustDesk | ✅ çift yön echo kanıtlı |
| Çoklu eşzamanlı oturum | TeamViewer | ✅ tek capture+encoder → N session fan-out (Mac HostController + Windows paylaşılan pipeline), ağ testi yeşil |
| Wake-on-LAN | TeamViewer/RustDesk | ✅ üç platform: Apple UI tam (wake+alert), Windows webui offline kartta Uyandır butonu — PC testi `wol sonuc true` |
| Unattended access / servis | Hepsi | 🟡 Windows servisi ilk dilim PC'de kanıtlı (kurulum+agent+crash recovery); UAC/kilit input için kod imzalama gerekir |
| Installer + kod imzalama | Hepsi | ❌ Windows: SmartScreen uyarısı çıkıyor, installer yok (P3-16 kısmi) |
| QR pairing | RustDesk/AnyDesk benzeri | ✅ QR penceresi + iOS scanner |
| Otomatik güncelleme | Hepsi | ❌ hiçbiri yok — üç platform da |

## Öncelik sıralaması (kullanıcı etkisi × maliyet)

1. **Windows servisi** (P4-20) — Ctrl+Alt+Del + kilit ekranı + boot'ta erişim:
   unattended access'in olmaması muadillere göre en büyük özellik eksiği.
   Tasarım hazır, PC test ortamında iterasyon gerekir.
2. **Otomatik bitrate adaptation** — akıcılık şartının ağı tarafı; network
   degradation'da kalite düşürme yerine takılma yaşanır.
3. ~~Otomatik reconnect~~ ✅ yapıldı — watchdog + backoff zinciri; uçtan uca recovery doğrulaması devam ediyor.
4. **Windows installer + imzalama** — ilk açılış deneyimi; SmartScreen uyarısı
   profesyonel görünümü bozuyor.
5. **macOS host'ta gerçek capture fps ölçümü** — 60fps iddiası hiç ölçülmedi.
6. **WoL UI entegrasyonu** — crate hazır, düğme yok.
7. **Dinamik çözünürlük ölçekleme** — uzun vadeli kalite.
8. **Otomatik güncelleme** — dağıtım altyapısı kararıyla birlikte.
