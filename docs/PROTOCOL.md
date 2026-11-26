# Riflo İkili Protokol Şartnamesi

Durum: v1 taslağı / Faz 1 uygulama referansı  
Protokol sürümü: `1`  
ALPN: `riflo/1`

## 1. Genel Kurallar

- Çok baytlı tamsayılar **big-endian** yazılır.
- Tüm sabit başlıklar alignment gerektirmeden bayt dizisi olarak okunur.
- Uzunluk alanları yalnızca payload bayt sayısını belirtir.
- Bilinmeyen zorunlu alan, geçersiz sürüm veya sınır aşan uzunluk bağlantı/akış hatasıdır.
- Datagramlar QUIC tarafından bütünlük korumalıdır; uygulama seviyesinde ayrıca MAC taşınmaz.
- QUIC datagramları güvenilir değildir; bu nedenle video/audio kurtarma mantığı sequence alanlarına dayanır.
- Reliable stream'lerde ilk 8 bayt stream preamble'dır. Preamble sonrası mesajlar length-prefixed frame'lerdir.

## 2. QUIC Kanal Haritası

### 2.1 Datagram türleri

| Tür | Değer | Güvenilirlik | Amaç |
|---|---:|---|---|
| `Audio` | `0x01` | unreliable | Opus ses çerçevesi |
| `VideoFragment` | `0x02` | unreliable | MTU güvenli video NAL/access-unit parçası |
| `Ping` | `0x7e` | unreliable | RTT ve path canlılık ölçümü |
| `Pong` | `0x7f` | unreliable | Ping yanıtı |

### 2.2 Reliable stream türleri

| Tür | Değer | Yön | Öncelik |
|---|---:|---|---:|
| `Input` | `0x10` | çift yönlü | en yüksek |
| `Control` | `0x11` | çift yönlü | yüksek |
| `Clipboard` | `0x12` | çift yönlü | normal |
| `FileTransfer` | `0x13` | çift yönlü | düşük |

QUIC stream kimliği uygulama türünü taşımaz. Her stream'in ilk mesajı aşağıdaki preamble'dır.

### 2.3 mDNS keşif kaydı

LAN keşfi `_riflo._udp.local.` servisiyle yapılır. TXT alanları:

| Anahtar | Zorunluluk | İçerik |
|---|---|---|
| `v` | zorunlu | keşif format sürümü; v1 için `1` |
| `id` | zorunlu | Ed25519 `EndpointId` metin gösterimi |
| `name` | opsiyonel | kullanıcıya gösterilen cihaz adı, en fazla 64 byte UTF-8 |
| `p4` | koşullu | IPv4 QUIC UDP portu |
| `p6` | koşullu | IPv6 QUIC UDP portu |

`p4` ve `p6` ayrıdır çünkü çift yığın endpoint'ler IPv4 ve IPv6 socket'lerini farklı ephemeral portlarda açabilir. İki alan da yoksa alıcı SRV kaydındaki portu iki aile için de kullanır. Alanlardan en az biri varsa yalnızca ilgili ailedeki port geçerlidir; portu bilinmeyen adres ailesi kullanılmaz. SRV portu IPv4 portu öncelikli olmak üzere birincil port olarak yazılır.

`id` güvenilir kimlik kaynağıdır; `name` yalnızca gösterim amaçlıdır ve doğrulanmamış kabul edilir.

## 3. Stream Preamble

Uzunluk: 8 bayt

```text
0                   1                   2                   3
0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                         'R' 'F' 'L' 'O'                       |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|    version    |  stream kind  |           reserved            |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```

- `magic`: ASCII `RFLO` (`0x52 0x46 0x4c 0x4f`)
- `version`: `0x01`
- `stream kind`: bölüm 2.2'deki değerlerden biri
- `reserved`: `0x0000`; alıcı sıfır olmayanı reddeder

Preamble yalnızca bir kez, stream açıldığında yazılır.

## 4. Reliable Stream Frame Zarfı

Preamble sonrası her mesaj 6 bayt başlık + payload taşır.

```text
0                   1                   2
0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|  message type |     flags     |          payload length        |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
| payload ...                                                     |
```

- `payload length`: maksimum `1 MiB` (`0x0010_0000`)
- `flags`: mesaj tipine özeldir; tanımsız bitler sıfır olmalıdır
- fragmentation stream seviyesinde yapılmaz; büyük dosya verisi ayrı chunk mesajlarına bölünür

## 5. Control Mesajları

`Control` stream için `message type` değerleri:

| Mesaj | Değer | Payload |
|---|---:|---|
| `Hello` | `0x01` | protocol version, capability bitset, cihaz adı |
| `Capabilities` | `0x02` | codec/monitör/giriş yetenekleri |
| `MonitorList` | `0x03` | aktif monitör listesi |
| `SelectMonitor` | `0x04` | seçilen monitör kimliği |
| `QualityProfile` | `0x05` | istenen kalite/FPS/bitrate profili |
| `Telemetry` | `0x06` | gerçek ölçülmüş telemetri |
| `RequestKeyframe` | `0x07` | decoder kurtarma talebi |
| `Disconnect` | `0x08` | normal oturum kapanışı |
| `ProtocolError` | `0x7f` | tipli protokol hatası |

### 5.1 `Hello` payload

```text
+---------------+-------------------------------+-------------------------------+
| version (u8)  | capabilities (u64)            | name_len (u8) | name UTF-8 ... |
+---------------+-------------------------------+-------------------------------+
```

Sabit kısım 10 bayt: `version(1) + capabilities(8) + name_len(1)`.

Capability bitleri:

| Bit | Anlam |
|---:|---|
| 0 | HEVC hardware decode |
| 1 | HEVC hardware encode |
| 2 | AV1 hardware decode |
| 3 | AV1 hardware encode |
| 4 | H.264 hardware decode |
| 5 | H.264 hardware encode |
| 6 | sistemi host edebilir |
| 7 | sisteme client olabilir |
| 8 | donanım imleci bitmap cache desteği |
| 9 | Opus ses |
| 10 | pano senkronizasyonu |
| 11 | dosya aktarımı |
| 12-63 | ayrılmış, sıfır |

### 5.2 `Telemetry` payload

Telemetri yalnızca gerçekten ölçülen alanlarla gönderilir. `valid_mask` biti olmayan alan payload'da bulunmaz.

```text
+-------------------------------+----------------------------------------------+
| valid_mask (u32)              | ardışık opsiyonel alanlar ...                |
+-------------------------------+----------------------------------------------+
```

| Bit | Alan | Tür | Birim |
|---:|---|---|---|
| 0 | `rtt` | u32 | mikrosaniye |
| 1 | `jitter` | u32 | mikrosaniye |
| 2 | `loss_permille` | u16 | binde kayıp |
| 3 | `fps_x100` | u16 | FPS × 100 |
| 4 | `bitrate` | u32 | bit/saniye |
| 5 | `path` | u8 | 0=N/A, 1=LAN, 2=P2P, 3=Relay |
| 6 | `codec` | u8 | 0=N/A, 1=HEVC, 2=AV1, 3=H.264 |

Sıra bit numarasına göredir. Alıcı bilinmeyen bit görürse mesajı reddeder; sürüm yükseltmesi gerekir.

## 6. Datagram Ortak Başlığı

Tüm unreliable datagramlar 4 bayt ortak başlıkla başlar.

```text
0       1       2       3
+-------+-------+-------+-------+
| ver=1 | type  | flags | hdrlen|
+-------+-------+-------+-------+
```

- `hdrlen`: payload başlangıcına kadar olan toplam bayt sayısı; ortak başlık dahildir
- alıcı `hdrlen < 4` veya `hdrlen > datagram_len` ise reddeder
- ileride type-specific alanlar genişletilirse `hdrlen` doğru şekilde artırılır

## 7. `Ping` ve `Pong`

`hdrlen = 20`

```text
+-------+-------+-------+-------+-------------------------------+
| ver=1 | type  | flags | 20    | nonce (u64)                   |
+-------------------------------+-------------------------------+
| sender_time_ns (u64)          |
+-------------------------------+
```

- `nonce`: tahmin edilemez olmak zorunda değildir; yalnızca eşleştirme amaçlıdır
- `sender_time_ns`: gönderenin monotonic/nanosecond zaman damgasıdır
- `Pong`, `Ping` alanlarını değiştirmeden geri yansıtır
- RTT yalnızca nonce sahibi tarafında, pong alındığında ölçülür

## 8. `VideoFragment`

Faz 1 sabit başlığı: `hdrlen = 24`

```text
0       1       2       3
+-------+-------+-------+-------+-------------------------------+
| ver=1 | 0x02  | flags | 24    | frame_seq (u32)               |
+-------------------------------+-------------------------------+
| frag_idx (u16)| frag_cnt(u16) | capture_ts_ns (u64)           |
+-------------------------------+-------------------------------+
| codec (u8)    | stream_id(u8) | reserved (u16)| payload ...   |
+-------------------------------+-------------------------------+
```

Toplam type-specific alanlar: 20 bayt; ortak 4 bayt ile `hdrlen = 24`.

- `frame_seq`: gönderen oturumunda monoton artar
- `frag_idx`: sıfır tabanlıdır
- `frag_cnt`: en az 1; `frag_idx < frag_cnt` zorunludur
- `capture_ts_ns`: encoder/capture kaynağından gelen gerçek zaman damgasıdır
- `codec`: `1=HEVC`, `2=AV1`, `3=H264`
- `stream_id`: çoklu monitör/video akışı ayrımı
- `flags` bit 0: keyframe/access-unit başlangıcı içerir
- `flags` bit 1: frame'in son fragmenti; ancak alıcı bunu güvenlik için tek doğrulama kaynağı saymaz, `frag_idx + 1 == frag_cnt` da doğrulanır
- `reserved`: sıfır

Maksimum datagram boyutu path MTU keşfiyle belirlenir. MTU bilinmiyorsa video payload için muhafazakâr hedef 1100 bayttır; bu, 1200 byte QUIC/UDP bütçesi içinde başlık ve koruma payı bırakır.

## 9. `Audio`

`hdrlen = 12`

```text
+-------+-------+-------+-------+-------------------------------+
| ver=1 | 0x01  | flags | 12    | seq (u32)                     |
+-------------------------------+-------------------------------+
| timestamp48k (u32)            | Opus payload ...              |
+-------------------------------+-------------------------------+
```

- `seq`: 20 ms ses çerçeveleri için monoton artar
- `timestamp48k`: 48 kHz sample zamanı
- `flags` bit 0: DTX/discontinuous transmission işareti
- payload yalnızca tek Opus paketini taşır

## 10. Input Mesaj Ailesi

Input stream mesajları stream frame payload'ı olarak taşınır; tüm çok baytlı alanlar big-endian'dır.

| Mesaj | Değer | Payload düzeni |
|---|---:|---|
| `Key` | `0x01` | `usage_id u32` (USB HID usage id, en fazla `0xffff`) + `action u8` (0=up, 1=down) — 5 bayt |
| `MouseMove` | `0x02` | `mode u8` (0=mutlak sanal masaüstü pikseli, 1=göreli delta) + `x i32` + `y i32` — 9 bayt |
| `MouseButton` | `0x03` | `button u8` (0=sol, 1=sağ, 2=orta, 3=x1, 4=x2) + `action u8` — 2 bayt |
| `Scroll` | `0x04` | `dx i16` + `dy i16` (1/120 wheel birimi) — 4 bayt |
| `CursorShapeRef` | `0x41` | `hash u64` — 8 bayt, önbellekteki bitmap'i işaret eder |
| `CursorBitmap` | `0x42` | `hash u64` + `hotspot_x i16` + `hotspot_y i16` + `width u16` + `height u16` + `rgba[ width*height*4 ]` |
| `CursorPosition` | `0x43` | `x i32` + `y i32` — 8 bayt |

`CursorBitmap` ve `CursorShapeRef` host → client, kalanları client → host yönündedir (`CursorPosition` host → client). Modifier tuşları ayrı mesaj götürmez; Ctrl/Shift/Alt/Cmd kendi USB HID usage id'leriyle sıradan `Key` olayıdır. Cursor bitmap boyutu en fazla 256×256 RGBA'dır; `width*height*4` dışında payload reddedilir.

Input stream client tarafından bidirectional açılır. Client → host yönünde klavye/fare olayları, host → client yönünde imleç bitmap/hash ve koordinat güncellemeleri taşınır. Stream reliable olduğu için kaybolan hareketler telafi edilir; yüksek frekanslı hareketler 8 ms coalescing penceresiyle birleştirilebilir. Tuş basma/bırakma olayları asla düşürülmez.

## 10.1 Pano

Metin `0x01`, tek parça PNG `0x02`. Yükü `1 MiB − 8` baytı aşan PNG `0x03` parçalarıyla gider: `index u8`, `count u8`, `total u32`, veri. Toplam görsel en fazla 16 MiB. Alıcı parçaları birleştirip tek PNG olarak iletir. Eski uç `0x03` görmezden gelir; küçük PNG `0x02` olarak kalır.

## 11. Güvenlik Sınırları

- Maksimum stream frame: `1 MiB`
- Maksimum cihaz adı: `64 byte UTF-8`
- Maksimum video datagramı: path MTU sonucu; hiçbir durumda `64 KiB` üstü kabul edilmez
- Maksimum audio payload: `4 KiB`
- Parse edilen her uzunluk önce sınır kontrolünden geçer, sonra okunur
- Bilinmeyen `stream kind`, `datagram type`, zorunlu reserved alan veya codec değeri reddedilir

## 12. Sürüm Uyumluluğu

- `version` alanı majör protokol sürümüdür.
- Aynı majör içinde yalnızca opsiyonel control alanı eklenebilir.
- Datagram type-specific sabit alanlar genişletilirse `hdrlen` büyütülür; eski alıcı bilmediği `hdrlen` içindeki ek baytları atlayabilir ancak anlamlandıramadığı zorunlu davranışı uygulayamaz.
- Uyumsuz değişikliklerde ALPN `riflo/2` olur.
