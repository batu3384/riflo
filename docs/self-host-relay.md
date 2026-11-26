# Self-Host Relay (n0 bağımsızlığı)

Riflo varsayılan olarak iroh'un n0 public relay ağını kullanır: trafik uçtan uca
şifrelidir (relay içeriği göremez) ama bağlantı metaverisi n0 sunucularından geçer
ve erişilebilirlikleri n0'ın çalışmasına bağlıdır. Kendi relay'inizi çalıştırarak
tam bağımsızlık sağlayabilirsiniz.

## Relay kurulumu

iroh-relay resmi binary olarak veya kaynak koddan kurulur:

```
cargo install iroh-relay
iroh-relay --config-path relay.toml
```

`relay.toml` içinde HTTPS için sertifika gereklidir (kendi domain'iniz + Let's Encrypt
önerilir). Relay herkese açık bir portta (443) dinlemelidir; UDP hole-punching için
3478/udp de açık olmalıdır (STUN).

Ayrıntılar: https://github.com/n0-computer/iroh — `iroh-relay` crate'i.

## Riflo tarafında yapılandırma

Tüm cihazlarda `RIFLO_RELAY_URL` ortam değişkenini relay adresinize ayarlayın:

```
RIFLO_RELAY_URL=https://relay.example.com
```

- macOS: `launchctl setenv RIFLO_RELAY_URL https://relay.example.com` (oturumda kalıcı
  değil; kalıcı için LaunchAgent plist) ya da uygulamayı terminalden
  `RIFLO_RELAY_URL=... open dist/Riflo.app` ile başlatın.
- Windows: sistem ortam değişkenleri → `RIFLO_RELAY_URL` ekleyin, ya da
  `setx RIFLO_RELAY_URL "https://relay.example.com"` (yeni oturumda geçerli).
- iOS: ortam değişkeni yoktur — iOS istemcisi n0 ağında kalır. Self-host relay
  yalnızca masaüstü cihazlar arasında tam izolasyon sağlar.

## Sınırlar

- **İki taraf da aynı relay'i kullanmalı.** Biri n0'da diğeri özel relay'deyse
  relay üzerinden buluşamazlar; yine de doğrudan (hole-punched ya da LAN) bağlantı
  çalışırsa sorun olmaz.
- Adres keşfi (pkarr/DNS) yine n0 altyapısını kullanır — bu yalnızca hangi peer'ın
  hangi relay'de olduğunu yayınlar; trafik geçmez. Tam bağımsızlık için pkarr
  sunucusu da gerekir (kapsam dışı).
- LAN-only modu (`RIFLO_LAN_ONLY=1`) relay'i tamamen kapatır; internet erişimi
  gerekmezken en güçlü izolasyon budur.
