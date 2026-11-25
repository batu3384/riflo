# ADR 0001: QUIC taşıma katmanı için iroh kullanımı

Durum: Kabul edildi  
Tarih: 2026-11-25

## Bağlam

Riflo; LAN doğrudan bağlantı, NAT traversal, zorunlu durumlarda şifreli relay ve QUIC datagram/reliable stream çoklaması gerektiriyor. `quinn` düşük seviyeli QUIC sağlar ancak hole-punching, relay koordinasyonu ve adres keşfi uygulamaya kalır. `iroh`, Ed25519 endpoint kimliği etrafında QUIC, relay ve NAT traversal bileşenlerini hazır sağlar.

## Karar

`riflo-net` taşıma katmanında `iroh 1.4.x` kullanılacaktır. Riflo kendi `_riflo._udp.local.` mDNS kaydını yayınlar ve LAN'da doğrudan `EndpointAddr` üretir. WAN senaryosunda iroh relay/hole-punching mekanizması kullanılır.

## Sonuçlar

Olumlu:

- Ed25519 kimliği QUIC/TLS bağlantısına doğrudan bağlanır.
- QUIC datagram ve stream API'leri tek bağlantıda kullanılabilir.
- NAT traversal ve relay davranışı ayrıca geliştirilmek zorunda kalmaz.
- Connection migration iroh/QUIC tarafından desteklenir.

Riskler ve sınırlar:

- iroh API değişiklikleri `riflo-net` içinde izole edilir; üst katmanlar iroh türlerine doğrudan bağımlı olmaz.
- Relay metadata gizliliği sıfır değildir; içerik şifreli kalır ancak trafik hacmi ve endpoint metadata'sı görülebilir.
- LAN mDNS hizmet adı Riflo'ya özel tutulur; genel iroh discovery formatına bağımlı kalınmaz.

## Alternatifler

- **quinn:** daha az bağımlılık ve daha doğrudan QUIC kontrolü sağlar; fakat NAT traversal/relay uygulama maliyeti ve güvenlik riski yüksektir.
- **TCP/TLS:** reliable stream basit olur ancak datagram gecikmesi, HoL blocking ve NAT traversal hedefleri karşılanamaz.
- **WebRTC:** medya taşımada güçlüdür; ancak yerel UI ve zero-copy platform pipeline ile entegrasyonu daha karmaşık, giriş/pano/dosya kanalları için ek protokol yükü gerektirir.
