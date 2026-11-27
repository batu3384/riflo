# Riflo Güvenlik Şartnamesi

Durum: hedef şartname. Uygulama notu 2026-11-26: eşleştirme transkripti, deneme kilidi ve güven listesi kodda var. Windows servisi (`RifloService`) yoktur; aşağıdaki servis maddeleri hedef davranıştır.

## 1. Güvenlik Hedefleri

Riflo uzak masaüstü olduğu için yüksek etkili bir saldırı yüzeyine sahiptir. Tasarımın temel hedefleri:

1. Yalnızca açıkça eşleştirilmiş cihazların bağlanabilmesi.
2. Relay veya ağ gözlemcisinin medya, giriş, pano ve dosya içeriğini okuyamaması.
3. Bir cihaz kimliğinin başka cihaz tarafından taklit edilememesi.
4. Giriş enjeksiyonu ve pano/dosya özelliklerinin kullanıcı rızası olmadan gizlice etkinleşmemesi.
5. Kimlik materyalinin düz metin dosyada bulunmaması.

## 2. Tehdit Modeli

Kapsam içi tehditler:

- LAN'da pasif dinleyen veya aktif MITM yapan saldırgan,
- internet üzerinde paket yakalayan/değiştiren saldırgan,
- kötü niyetli relay işleteni,
- bilinmeyen bir cihazın host'a bağlanma denemesi,
- çalınan cihaz kimliğiyle impersonation denemesi,
- uzak client tarafından klavye/fare enjeksiyonu kötüye kullanımı,
- pano ve dosya aktarımıyla veri sızıntısı,
- kötü biçimlendirilmiş paketlerle crash veya bellek aşımı.

Kapsam dışı / sınırlı varsayımlar:

- Host işletim sisteminde root/admin yetkisine sahip saldırgan tamamen engellenemez.
- OS kullanıcı hesabının yerel parolası veya ekran kilidi Riflo tarafından değiştirilmez.
- WoL Magic Packet kimlik doğrulaması taşımaz; bu nedenle yalnızca cihaz uyandırma amaçlıdır, oturum yetkisi vermez.

## 3. Cihaz Kimliği

Her cihaz ilk açılışta Ed25519 anahtar çifti üretir.

- Açık anahtarın kanonik gösterimi cihazın `DeviceId`/`EndpointId` değeridir.
- Özel anahtar macOS/iOS Keychain veya Windows Credential Manager/DPAPI üzerinden saklanır.
- Rust tarafı yalnızca 32 baytlık Ed25519 seed'i OS store'dan okur; kullanım sonrası bellek `zeroize` ile temizlenir.
- Özel anahtar hiçbir log, telemetri veya crash raporu içine yazılmaz.
- Anahtar kaybolursa cihaz yeni kimlik alır; eski trusted-peer kayıtları otomatik taşınmaz.

## 4. Bağlantı Kimlik Doğrulaması

QUIC/TLS 1.3 bağlantısı iroh üzerinden kurulur. TLS el sıkışmasında kullanılan kimlik Ed25519 endpoint anahtarına bağlıdır. Bu nedenle karşı tarafın açık anahtarı:

1. bağlantı sırasında kriptografik olarak doğrulanır,
2. host tarafında `Trusted Peers` listesiyle yetkilendirme kontrolünden geçer.

Kimlik doğrulaması tek başına yetki değildir. Bilinmeyen `EndpointId` için host bağlantıyı protokol oturumu başlamadan kapatır.

## 5. Eşleştirme Akışı

Bulut hesabı zorunlu değildir. İlk güven kurulumu host üzerinde kullanıcının gördüğü tek kullanımlık kanıtla yapılır.

### 5.1 PIN akışı

- Host 6 haneli, tek kullanımlık ve kısa ömürlü PIN üretir.
- PIN brute-force'a karşı deneme sayısı ve süre sınırına sahiptir. Beş başarısız imza kanıtı pencereyi kilitler; süre dolmadan yeni PIN üretilmez.
- PIN doğrudan oturum anahtarı değildir; yalnızca cihaz açık anahtarlarının karşılıklı kaydedilmesini yetkilendiren pairing transcript'inin parçasıdır.
- Pairing mesajları Ed25519 kimlikleriyle imzalanır.
- PIN başarıyla kullanıldıktan sonra veya süresi dolduğunda geçersiz olur.

### 5.2 QR akışı

QR payload en az şunları taşır:

- protokol sürümü,
- host `EndpointId` açık anahtar parmak izi,
- tek kullanımlık pairing nonce/jetonu,
- varsa LAN uç adresi.

QR payload'u gizli anahtar veya kalıcı oturum sırrı içermez.

## 6. Trusted Peers

Trusted peer kaydı en az şunları içerir:

- peer Ed25519 açık anahtarı,
- kullanıcı tarafından görülebilen cihaz adı,
- pairing zamanı,
- son kullanım zamanı,
- iptal edilmiş/inaktif durumu.

Kayıtlar platform korumalı depoda tutulur. Kayıt bütünlüğü bozulan peer bağlanamaz. Kullanıcı host arayüzünden peer'i silebilir; silme sonrası açık oturum da sonlandırılır.

## 7. Yetkilendirme ve Oturum Onayı

Host tarafında aşağıdaki politikalar desteklenir:

- trusted peer için otomatik kabul,
- her bağlantıda kullanıcı onayı iste,
- yalnızca yerel ağdan bağlantıya izin ver,
- uzak oturum bitince ekranı kilitle,
- acil kesme kısayolu ile tüm aktif oturumları sonlandır.

Oturum açıkken host kullanıcısına kalıcı veya kolay erişilebilir bir bağlantı göstergesi sunulur. Gizli oturum modu yoktur.

## 8. Taşıma ve Relay Gizliliği

- Tüm uygulama verileri QUIC/TLS 1.3 içinde şifrelenir.
- Relay yalnızca şifreli UDP/QUIC trafiğini taşır.
- Relay operatörü endpoint kimlikleri ve trafik hacmi gibi metadata görebilir; medya/giriş/pano/dosya içeriğini göremez.
- Doğrudan path mümkün olduğunda relay yalnızca fallback olarak kalır.
- QUIC connection migration ağ değişiminde aynı şifreli oturumu sürdürür.

## 9. Giriş Enjeksiyonu

Uzaktan gelen giriş verisi host için yüksek yetkili kullanıcı eylemidir.

- Input stream yalnızca aktif, yetkili oturumda kabul edilir.
- Oturum açıkken kilit ekranına girdi HID katmanından gider; uzak kullanıcı parola alanını ve tıklamayı kullanabilir. Kullanıcı henüz giriş yapmamışken (giriş penceresi servisi) girdi yoktur.
- `Ctrl+Alt+Del` gibi güvenli masaüstü eylemleri yalnızca kullanıcının açıkça başlattığı HUD komutuyla gönderilir.
- Enjekte edilen input'da makro/kayıt replay özelliği varsayılan olarak kapalıdır.
- Giriş injection API izinleri eksikse kullanıcıya net hata gösterilir; sessiz fallback yapılmaz.

## 10. Pano ve Dosya Aktarımı

- Pano metin ve PNG taşır. Tek çerçeve görsel tavanı yaklaşık 1 MiB'dir. Daha büyük PNG'ler en fazla 16 MiB olana kadar `0x03` parçalarıyla birleşir.
- Hash tabanlı echo suppression uygulanır; aynı içerik iki taraf arasında sonsuz döngüye girmez.
- Dosya aktarımında hedef yol traversal (`../`) ve symlink overwrite saldırıları engellenir.
- Dosya adı ve boyutu kullanıcıya gösterilir; executable içerik için platform uyarıları korunur.
- Aktarım kotası ve disk alanı kontrolü yazma işleminden önce uygulanır. Alıcı, ilan edilen boyutu aşan chunk'ı yazmaz.

## 11. Protokol Güvenliği

- Bütün length alanları okunmadan önce sınırlandırılır.
- Stream frame üst sınırı `1 MiB`'dir.
- Datagram parse işlemi zero-copy olsa bile lifetime açıkça input buffer'a bağlıdır; parser ownership kopyası üretmez.
- Bilinmeyen zorunlu mesaj türleri reddedilir.
- Parser ve network katmanı üretim kodunda panic kullanmaz.
- DoS koruması için stream sayısı, frame boyutu, reassembly buffer ve datagram queue bounded'dır.

## 12. Wake-on-LAN

Magic Packet formatı: 6 bayt `0xff` + hedef MAC adresinin 16 tekrarı (toplam 102 bayt).

- WoL ayrıcalık veya oturum yetkisi vermez.
- Yanlış MAC alanları reddedilir.
- Broadcast adresi kullanıcıya ait LAN subnet'i üzerinden seçilir; genel internet broadcast'i gönderilmez.
- WoL başarısı kesin olarak ölçülemez; UI yalnızca “paket gönderildi” durumunu gösterebilir, cihazın açıldığını ancak sonraki keşif/bağlantı doğrulayabilir.

## 13. Log ve Crash Raporu Politikası

Loglara yazılabilir:

- kısaltılmış endpoint/public key fingerprint,
- bağlantı durumu, hata türü, ölçülmüş ağ istatistikleri.

Loglara asla yazılamaz:

- Ed25519 seed/private key,
- PIN veya pairing transcript secret,
- pano içeriği,
- dosya içeriği,
- klavye ile girilen metin,
- video frame içeriği.

## 13.1 Oturum Önizleme Cache'i

Cihaz kartlarında gösterilen son-oturum önizlemeleri yalnızca istemci cihazda, uygulamaya özel Application Support dizininde küçük JPEG thumbnail olarak saklanır.

- Önizlemeler hiçbir zaman relay'e, log'a, telemetriye veya başka bir ağ ucuna gönderilmez.
- Kullanıcı ayarlardan kapattığında yeni önizleme yazılmaz ve mevcut cache silinir.
- Önizleme cache'i oturum videosunun tam kopyası değildir; yalnızca düşük çözünürlüklü son-görülen karelerdir.
- iOS'ta önizleme dosyaları complete file protection ile yazılır ve yedeklemeye dahil edilmez.

## 14. Platform Notları

### macOS/iOS

- Keychain item erişimi mümkün olduğunda uygulama grubuyla sınırlandırılır.
- Screen recording ve Accessibility izinleri ayrı ayrı kontrol edilir.
- İzin yoksa capture/injection başlatılmaz.

### Windows

- Credential Manager/DPAPI kullanıcı bağlamına bağlanır.
- `RifloService` henüz yoktur. Kilit ekranı ve UAC girdisi bu yüzden çalışmaz. Hedef: Session 0 servisi, kullanıcı oturumundaki ajan, yalnızca yerel ve kimliği doğrulanmış named pipe. Servis, uzak peer'ın ham verisini doğrudan ayrıcalıklı bağlama taşımaz.

## 15. Uygulanan güvenlik kapsamı

Kodda olanlar:

- Ed25519 kimlik, imza ve QUIC uç kimliğiyle eşitlik kontrolü,
- OS keyring ve testler için bellek içi store,
- güven listesi, iptal ve açık oturumu kesme,
- imzalı PIN transkripti, tek kullanımlık TTL, beş denemede kilit,
- çerçeve, datagram, sohbet, pano ve dosya boyutu sınırları,
- dosya adının yol parçalarından arındırılması ve symlink'e yazmayı reddetme,
- WoL MAC format doğrulaması.

Olmayanlar: Windows servisi, giriş penceresi servisi. Keskin profilde 4:4:4 yazılım kodlayıcı vardır; kilit ekranı girdisi yalnızca açık kullanıcı oturumunda vardır.
