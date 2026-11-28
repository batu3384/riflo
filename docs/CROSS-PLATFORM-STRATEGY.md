## Faz 1 spike — WINDOWS FIZIBILITESI KANITLANDI (2026-11-28, tam)

PC'de (BATU, yavas disk+internet): Flutter 3.50.1 + cargo 1.100.1 + VS2022 BuildTools zinciriyle
`flutter build windows --debug` BASARILI (511sn) — `riflo_ui.exe` derlendi ve 8sn crash'siz calisti.
Bu, iroh+QUIC Rust core'un Windows'ta Flutter'a linklendiğinin kanıtı. macOS'ta zaten kanıtlıydı
(endpoint bind, mDNS stream, pair+connect, 43fps HEVC frame akışı Dart'a).

**Pivot TAMAMEN DE-RISKED (2026-11-28, commit d10cbb4).** Video decode+texture spike kanıtlı:
VT native decode %100 efficiency (wire=1042 decoded=1042 drops:0). Tüm sorular cevaplandı:
iroh async ✓ discovery stream ✓ pair/connect ✓ frame stream ✓ native decode ✓ Windows build ✓

Kritik spike bulguları: wire format length-prefixed (hvcc), annexb DEĞİL. Texture registration
engine run sonrası olmalı. FlutterEngine texture registry (view controller değil).
macOS flutter app direct binary launch pencere açmıyor — flutter run veya open kullan. Kalan Faz 2 işi: video decode/render
(native VideoToolbox/MFT + Flutter texture), input injection, clipboard, audio, session lifecycle.

### Faz 2 video render tasarımı (implementasyon planı)
1. Rust → Dart HEVC frame stream zaten çalışıyor (43fps kanıtlı)
2. Dart → native method channel: frame bytes + keyframe flag (macOS Runner Swift'te)
3. Native decode: macOS VideoToolbox (VTDecompressionSession), Windows MFT — mevcut
   RifloMedia/MftDecoder pattern'lerinin Flutter runner'a portu
4. Texture: CVPixelBuffer/ID3D11Texture2D → FlutterTextureRegistry (FlutterMetalTexture)
5. Dart: Texture widget — input gesture'lar bu widget üzerinde yakalanır

 Kalan Faz 2 işi: video decode/render
(native VideoToolbox/MFT + Flutter texture), input injection, clipboard, audio, session lifecycle.

PC toolchain kurulum notları (tekrar gerekirse):
- flutter zip zip64 — tar.exe ve Expand-Archive açamaz, 7-Zip gerekli (`C:\flutter-extract\flutter`)
- PC'ye dosya aktarımı: scp büyüyen dosyada partial kopyalar — sha256 doğrula
- repo senkronu: `git bundle` + PC'de clone (auth'suz, LAN hızında)

# Cross-Platform Strateji Değerlendirmesi (2026-11-28)

Endüstri araştırması + Riflo mimarisinin adversarial incelemesi.
Sorulan soru: "Kurumsal firmalar mac/iOS/Windows uygulamasını birbirinden bu kadar
farklı mı yazıyor, yoksa aynısını mı?"

## 1. Endüstride gerçek pratik — kanıtlı

### Doğrudan rakip/alaşım analizi

| Ürün | Core | UI stratejisi | Kaynak |
|---|---|---|---|
| **RustDesk** | Rust (capture/codec/net, `libs/`) | **Flutter tek codebase** — Windows/macOS/Linux/Android/iOS. Önce Sciter (HTML/CSS/JS) kullandılar, 2 yıl sonra **"painful" diyerek terk ettiler** | github.com/rustdesk/rustdesk#103, AGENTS.md |
| **TeamViewer** | C++ | **Qt/QML tek codebase** tüm desktop platformlarda | Wikipedia/Qt |
| **AnyDesk** | Custom C++ (DeskRT codec, zero-copy) | Kendi in-house UI toolkit'i — platform başına ince shell | linux-community.de |
| **Parsec** | Cross-platform C (SDK) | Native ince shell platform başına; core %95+ paylaşımlı | parsec.app/technology |
| **Jump Desktop** | Custom codec engine (shared) | Platform başına native UI (Swift/Cocoa Mac'te, ayrı Windows) — küçük ekip, kalite odaklı, ama UI işini 3x yapıyorlar | docs.jumpdesktop.com |

### Çıkan pattern — tartışmasız ortak noktalar

1. **Core her zaman tek ve shared native** (C/C++/Rust): capture, codec, network, protokol, input.
   Kimse platform başına protokol/codec yeniden yazmıyor. **Bizde bu doğru** — `crates/` shared Rust core.
2. **Hiçbir ciddi firma platform başına elle ayrı UI yazmıyor** — iki istisna dışında:
   Jump Desktop (native ama bunun maliyetini küçük ekipte bilerek ödüyorlar) ve Parsec (inceden shell).
   Ana akım: tek UI toolkit (Qt, Flutter) ya da shared core + ince native shell.
3. **HTML/webview tabanlı özel UI kullanan yok.** RustDesk tam bizim yaptığımız şeyi denedi
   (Sciter = HTML/CSS/JS gömülü UI) ve **açıkça "painful" deyip Flutter'a geçti**.
   Gerekçe: platform davranış farkları, debug zorluğu, native görünüm tutturamama.
4. **WebView kullananlar bile** (Electron değil profesyonel ürünlerde) UI'yı tek yazıyor —
   platform başına ayrı webview içeriği yazan yok.

### Apple tarafında bizim durum

`RifloKit` ortak Swift package — macOS ve iOS aynı UI component'lerini paylaşıyor
(SessionChrome, LibraryView, PairingSheet tek dosya). Bu **endüstri standardının üstünde**
bir paylaşım; doğru mimari.

## 2. Adversarial review — Riflo Windows mimarisindeki bozukluklar

Üç persona ile incelendi. Bulgular severity sıralı.

### P0 — Yapısal (strateji hatası)

**F1. Windows UI macOS'tan bağımsız, elle yazılmış ikinci implementasyon.**
1954 satır tek HTML dosyası, inline CSS+JS. Her macOS tasarım değişikliğinde elle port gerekir —
drift garantisi. Bu oturumdaki "pixel parity" turları bunun kanıtı: hue hash, mesh renkleri,
glyph boyutları tek tek karşılaştırma capture'larıyla kovalandı. Kurumsal hiçbir ekip bunu
yapmıyor çünkü **sürdürülemez** — bu oturum bile kanıt; parity bitmez, bitiyormuş gibi görünen
iş yeni macOS değişikliğinde sıfırlanır.

**F2. UI'nin hiçbir otomatik testi yok.** winapp'te **0 test**. Kanıtlar ephemeral: CDP/ssh
scriptleri `/tmp`'de, repo'da değil; her oturumda yeniden yazılıyor. RustDesk'in bile Flutter
widget testleri + CI gate'i var. "Çalışıyor" kanıtımız screenshot'a bakmak — regresyon
yakalanamaz. macOS tarafında XCUITest altyapısı var, Windows'ta eşdeğeri yok.

**F3. IPC katmanı string interpolation ile JS injection'a açık yapı.**
`webui.rs:805` — `format!("rifloUpdate('{escaped}')")`. escaping elle yapılıyor; bir gün bir
alan (cihaz adı, chat mesajı — **uzaktan gelen veri**) kaçışı atlarsa webview'de keyring/
dosya erişimi olan context'te JS çalışır. Chat mesajları uzaktan geliyor ve bu kanala akıyor.
Kurumsal standartta: structured IPC (postMessage JSON) ya da compile-time validation.

### P1 — Mimari kırılganlıklar

**F4. Video taşıma custom-protocol + fetch polling.** WebCodecs beslemek için ring buffer +
`?since=N` polling. Bu bir workaround zinciri: latency var (poll interval), frame sıralama
garantisi uygulama seviyesinde elle yönetiliyor, hata durumunda recovery yok (gap → keyframe
bekle). Endüstride bunun çözümü biliniyor: datagram/stream üzerinden pull değil **push**
(iframe'a binary postMessage ya da WebCodecs'e doğrudan pipe edilen worker).
Fetch polling remote-desktop video'su için kurumsal hiçbir üründe yok.

**F5. Decode pipeline tek codec varsayımı + annexb dönüşümü in-band.**
`length_prefixed_to_annexb` her frame'de yeniden alloc; ring buffer 48 frame sabit;
codec string hardcoded (`hev1.1.6.L150.90` — level 150 = 5.0, 4K stream'de decode reddedilir).
H264/HEVC negotiation bitfield ile var ama fallback davranışı test edilmemiş.

**F6. Process/thread modeli dokümante edilmemiş ve kırılgan.** FFI reentrant block_on krizi
(2 gün önce) bunun kanıtı — callback context'inde async runtime'a girmek UB-benzeri tuzak.
Kural AGENTS.md'ye yazıldı ama **type system ile enforce edilmiyor** — yeni bir FFI fonksiyonu
aynı tuzağa düşebilir. RustDesk'te bunun çözümü: net katmanı tamamen async, UI katmanı
senkron IPC; sınırda asla `block_on` yok.

### P2 — Süreç/standart eksikleri

**F7. Windows hedefi için CI yok.** Derleme `cargo xwin` ile geliştirici makinesinde,
doğrulama manuel ssh+scp. Repo'da Windows test/build pipeline'ı yok. macOS tarafında
package+testflight scriptleri var, Windows'ta installer/imzalama hiç yok (bilinen,
AGENTS.md'de kayıtlı).

**F8. egui ölü kodu hâlâ ağacı kirletiyor** — app.rs 2601 satır, video_gl.rs 314 satır,
webui bunların içinden UiEvent/uilog çekiyor. "Fallback" diye tutulan kod aslında ikinci
bir UI implementasyonu — F1'in iç kötü örneği, kaynak kodu içinde.

**F9. Tek dosya HTML asset (1954 satır)** — CSS/JS/HTML inline. Diff'ler okunamaz,
merge conflict kaçınılmaz, hiçbir lint/typecheck yok (JS syntax hatası ancak runtime'da
yakalanıyor — bu oturumda iki kez production'a syntax-hatalı build deploy edilmekten
son anda dönüldü).

**F10. ls10n/design token tek kaynağı yok.** Renkler, spacing, radius değerleri hem
SwiftUI Theme.swift'te hem HTML'de **elle kopya**. macOS'ta bir değer değişse Windows
sessizce eskide kalır. Endüstri çözümü: design token'lar tek kaynaktan (JSON/yaml)
üretilip her iki tarafa codegen.

## 3. Neyi doğru yaptık — korunacaklar

- **Shared Rust core** (`crates/`): protokol, net, crypto, host-win — endüstri standardının ta kendisi
- **RifloKit ortak Apple UI** — macOS/iOS tek codebase, standardın üstünde
- **FFI sınırı net** — Swift tarafı Rust'a ince sarmalayıcıyla bağlanıyor
- Wire formatı, pairing, trust modeli platform-bağımsız — doğru soyutlama seviyesi

## 4. Karar matrisi — Windows UI ne olmalı

| Seçenek | UI reuse | Performans | Maliyet | Risk |
|---|---|---|---|---|
| **A. Durum quo + disiplin** (webui kalır, token codegen, test altyapısı) | %0 — drift sürer | İyi (WebCodecs) | Düşük görünür ama her özellikte çift iş | Yüksek — F1/F3/F4 kalıcı |
| **B. Flutter UI** (RustDesk modeli, flutter_rust_bridge) | Windows+Linux tek codebase; gelecekte macOS da taşınabilir | Native render, FFI throughput kanıtlı | Orta — Dart öğrenme + FFI köprü kurulumu | Düşük-orta — endüstride doğrulanmış |
| **C. Qt/QML** (TeamViewer modeli) | Tek codebase desktop | Native | Yüksek — lisans (LGPL sınırı/ticari) + C++ toolchain | Orta |
| **D. Native WinUI 3** | %0 | En iyi Windows entegrasyonu | Çok yüksek — üçüncü UI codebase | Çok yüksek |

**Öneri: B — Flutter.** Gerekçe:
1. RustDesk'in kanıtladığı tek başarılı open-source remote desktop pattern'i bu;
   aynı sorunu yaşayıp (HTML UI "painful") buraya konmuşlar. flutter_rust_bridge mature,
   async Rust ile doğal çalışıyor — F6'daki reentrant tuzağı yapısal olarak kapanır.
2. Tek kişilik ekipte bile sürdürülebilir: Windows + gelecek Linux tek UI.
   İleride macOS/iOS'un da Flutter'a taşınması **seçenek** olur (zorunluluk değil) —
   o zaman tüm platformlar tek UI'da birleşir. SwiftUI tarafı zaten iyi; dokunulmaz.
3. Açık ara en düşük uzun-vade maliyeti: yeni özellik bir kez yazılır.

**Geçiş stratejisi (big-bang değil):**
- Faz 0 (hazırlık): design token codegen (F10), IPC'nin structured hale getirilmesi (F3) —
  bunlar webui'de de değerli, Flutter'da da taşınır
- Faz 1: Flutter shell iskeleti + device list + pairing — en basit akışla FFI bridge doğrulanır
- Faz 2: video session (texture widget + rust frame callback; WebCodecs yerine native decode
  — zaten MFT decoder var, video_gl'de render altyapısı mevcut)
- Faz 3: chat/files/settings — webui feature parity
- Faz 4: webui emekliye ayrılır, installer/signing

## 5. Önce yapılacaklar (hangi yol seçilirse seçilsin)

1. **F3 fix**: IPC structured yapılmalı — string interpolation kalksın (1-2 saat)
2. **F2**: Windows smoke test repo'ya — CDP script'leri `/tmp`'den `scripts/windows-e2e/` altına
3. **F10**: design token tek kaynak + codegen (hem webui hem SwiftUI okusun)
4. **F8**: egui ölü kod silinsin — F1'in iç örneği


## 6. Flutter spike sonuçları (2026-11-28) — Fizibilite KANITLANDI

Faz 1+2 spike tamamlandı, pivot teknik olarak doğrulandı:

**Kanıtlar (screenshot'lı):**
- iroh+QUIC+tokio async zinciri FRB 2.11.1 ile çalışıyor
- mDNS discovery rust→dart stream — 3/3 cihaz (macOS harness, Mac mini, Windows PC)
- PIN pairing uçtan uca (accepted=true)
- ClientSession + video frame stream: **~43fps HEVC bitstream Dart'a akıyor**

**Kritik tuzaklar (dokümante, AGENTS.md'de):**
- sync frb fn'de tokio::spawn panic'ler — static runtime pattern şart
- FRB pub struct serialize taraması — state struct'ları private tutulmalı
- macOS sandbox/izin katmanları, cargokit crate-adı konvansiyonu

**Kalan teknik işler (pivot yol haritası):**
1. Video decode+render: ham HEVC bitstream akıyor ama decode/render yok.
   Windows'ta MFT decoder hazır (winapp) — flutter bridge'e taşınabilir.
   Render: flutter texture widget + RGBA frame (zero-copy idealde; spike'ta
   Vec<u8> kopya 1.5-2MB/sn — 43fps'de çalışıyor ama ürün için texture/zero-copy şart)
2. Windows build: PC'de toolchain hazır (VS2022+rustup+cmake), flutter SDK extract ediliyor
3. Input/chat/clipboard/file komutları — ClientSession callback'leri hazır, wiring işi
4. Session lifecycle (disconnect/reconnect) + ABR telemetry zaten ClientSession içinde
