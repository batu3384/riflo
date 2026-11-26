# Riflo Design System — v3 (Raycast/Linear disiplini)

> Bu dosya ilk pass'ten (teal/orange Aurora) kalma değil; v3 final dilidir.
> Araştırma özeti: muadiller (Screens 5, Jump Desktop, Parsec) dekorasyonla değil
> içerikle premium; Apple 2025 HIG cam-heryerde yaklaşımını anti-pattern ilan etti;
> Linear/Raycast formülü = nötr katmanlar + tek accent + hairline + tipografi hierarşisi.

## Prensipler

1. **İçerik kahraman** — dekoratif gradyan/glow/aurora YOK. Her piksel bilgi taşır.
2. **Derinlik katmanlardan** — surface ladder + 1px hairline; gölge ve glow değil.
3. **Tek accent** — semantik renkler yalnızca anlam için (yeşil=çevrimiçi, kırmızı=tehlike).
4. **Native-first** — SF Symbols, sistem tipografisi, 4/8px spacing grid.
5. **Boş durumlar tasarlanır** — her empty state tek cümle + tek CTA.

## Renk Token'ları (dark-first; light adaptive)

| Token | Dark | Kullanım |
|-------|------|----------|
| canvas | `#07080A` | zemin |
| surface | `#0D0D0D` | sidebar, gömülü alan |
| elevated | `#101111` | kart, input |
| card | `#121212` | raised kart |
| hairline | `#242728` | tüm border'lar (1px) |
| text | `#F4F4F6` | birincil metin |
| textSecondary | `#CDCDCD` | ikincil |
| textTertiary | `#9C9C9D` | caption, placeholder |
| accent (mavi) | `#57C1FF` | bağlantı aksiyonları, seçim |
| online (yeşil) | `#59D499` | yalnızca çevrimiçi/durum |
| danger | `#FF6161` | revoke, hata, acil kesme |
| warning | `#FFC533` | bekleyen onay |

**Primary CTA:** beyaz zemin + siyah metin (enabled) → ghost stile düşer (disabled).
**Destructive:** danger renkli metin, asla dolu kırmızı buton değil.
Radius: kart 10, buton/input 8. Border her zaman hairline, asla renkli glow değil.

## Tipografi

- Sayfa başlığı: title2 semibold + caption açıklama
- Bölüm başlığı: 11pt medium, textTertiary, wide tracking, uppercase
- Kart başlığı: body medium; meta: subheadline textTertiary
- Mono yalnızca PIN/kimlik/peer-id — digit-box PIN kutuları 34×44, radius 8

## İmza desenler

- macOS: hidden titlebar + custom sidebar (seçimde elevated pill, altta canlı durum satırı)
- iOS: immersive session fullScreenCover; liste header'ı sabit, içerik akar
- Kopyalama geri bildirimi: checkmark + symbolEffect micro-interaction
- iOS 26 scroll-edge inset sistem davranışıdır — ezilmez, uyulur

## Anti-pattern'ler (yasak)

- Gradyan mesh/aurora arka planlar, glow'lu kartlar, cam-heryerde
- Birden fazla vurgu renginin aynı ekranda bağırması
- Dekoratif ikon tile'a sıkışmış içerik (bilgi taşımayan renkli kutu)
- Ekran dışı boşluk bırakan leading-aligned dar kolonlar (içerik ortalanır)

## v4 yön kararı (kullanıcı onaylı) — AnyDesk/RustDesk modeli

Muadil seti AnyDesk+RustDesk olarak düzeltildi. v4 tasarım yönü:
- **Tek-ekran yoğunluk** — 4 sekmeli ayrım yerine tek pencerede her kontrol el altında
- **Kendi ID'n hero** — kocaman, tek-tık kopyalanabilir; karşı ID input'u yanında
- **Oturum içi HUD zenginliği** — latency/kalite göstergesi sürekli görünür, ses/pano toggle'ları tek tık
- **Cihaz kartlarında canlı/son-görülen ekran önizlemesi** (RustDesk favorileri gibi)
- Bilgi yoğunluğu > minimalizm; uzak masaüstü kullanıcısı hız ister

Durum (v4): macOS tek-ekran konsolidasyonu, iOS hero parity, macOS+iOS canlı oturum HUD'u ve macOS+iOS son-görülen önizleme cache'i implemente edildi. Güvenilen cihaz zinciri uçtan uca düzeltildi (client-store yönü, FFI trustedPeerIds parse hatası, canlı liste tazeleme); trusted kartlarda önizleme+Bağlan+çevrimiçi noktası var. Hata/connecting UX her iki platformda görünür; WAN/iroh yolu ve host onay zinciri (pre-approval sıfır frame, 30sn timeout enforcement) uçtan uca doğrulandı — pozitif çözümleme (resolveApproval(true) → frames=40), auto-accept (frames=58) ve aktif oturum kartı da kanıtlı; onay alerti cihaz adını host-store'dan çözüyor. Pairing PIN'i artık tüketim/TTL sonrası otomatik tazeleniyor — banner hiç bayat PIN göstermez. Canlı önizleme için protokol seviyesinde ayrı thumbnail servisi güvenlik modeli nedeniyle bilinçli olarak backlog'dadır; gizli ekran capture anlamına gelmemelidir (muadil analizi: RustDesk de yalnızca son-oturum thumbnail'i gösterir, mevcut implementasyonumuz parity'dedir).

## v5 (sıfırdan yeniden yazım)

v4'teki AnyDesk tarzı "kimlik + peer id alanı + ayarlar ana ekranda" yaklaşımı terk edildi. Ana ekran artık **cihaz kütüphanesi**: son oturum önizlemeli kartlar, "Yakındaki cihazlar" (eşleşmemiş, üstte) ve "Cihazlarım" (eşleşmiş). Tek dokunuş = bağlan; eşleşmemiş cihazda 6 haneli kod sorulur, ardından oturum hemen açılır. Hex kimlik yalnızca "Kimlikle bağlan" ve Ayarlar'da görünür.

- macOS: kenar çubuğu (Cihazlar / Bu Mac / Ayarlar). "Bu Mac" tek akış: uzaktan erişim anahtarı → izinler → yeni cihaz ekle (QR + kod) → bu Mac'e erişebilen cihazlar → seçenekler. Menü çubuğu ajanı pencere kapalıyken de çalışır.
- Oturum: görüntü tüm alanda; kontroller Liquid Glass. macOS'ta üst kenara yaklaşınca belirir, iOS'ta köşedeki tutamaktan açılıp 5 sn sonra kapanır.
- Renk: tek vurgu `Riflo.accent`, durum renkleri yalnızca durum bildirir. Kartlar `background.secondary`; cam kontrollerde ve kartlarda.
- Hareket, cam, hover parlaması, kart gölgesi ve yaşayan zemin (`AmbientBackground`) bu ürünün dili. Sadeleştirme bahanesiyle kaldırılmaz.
