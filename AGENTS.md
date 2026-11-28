# Riflo — Agent Bilgi Tabanı

## GÜNCEL MİMARİ (2026-12, FAZ5 tamam) — ÖNCE BUNU OKU

**Windows uygulaması Flutter'dir; legacy winapp/webui tamamen silindi.** FAZ5
infazı yapıldı: `crates/riflo-winapp` (tray + wry/WebView2 + webui), webui
iterate harness'i ve tüm CDP test sürücüleri (scripts/windows-e2e/cdp-*.js,
pc-motion-test.sh) repo'dan kaldırıldı.

Yaşayan mimari:
- Windows app: `apps/flutter/riflo_ui` — Flutter UI + FRB bridge
  (`rust_lib_riflo_ui`, workspace üyesi). Host+client PC'de canlı kanıtlı.
  UI otomasyonu flutter vm-service semantics üzerinden (CDP/DOM YOK).
- Windows capture/encode/input: `crates/riflo-host-win` (degismedi).
  Session-0 lifecycle: `crates/riflo-winservice`.
- PC deploy/test: `scripts/windows-e2e/` (deploy.sh + pc-deploy.ps1 +
  harness-restart.sh) — HEAD archive → PC'de flutter build → scheduled task.
- Windows tray durum metni: dart tarafı push eder (`riflo/shell` MethodChannel,
  lib/src/app/tray_status.dart) — l10n + oturum sayısı dart'ta çözülür.

**ÖLÜ YOLLAR — aşağıdaki tarihsel bölümlerde geçen şunların HİÇBİRİ artık yok;
talimat olarak KULLANMA:** `crates/riflo-winapp` (ve altındaki her yol),
`assets/webui/index.html`, `scripts/webui-iterate/`, `scripts/windows-e2e/cdp-*`,
`cargo xwin build/check -p riflo-winapp`, `RIFLO_WEBUI_HTML`, `RIFLO_CDP`,
`WEBVIEW2_USER_DATA_FOLDER`, msedgewebview2 zombi/profil tuzakları, CDP 9222
tunnel otomasyonu. Webui dönemi tarihsel bölümler tuzak dersleri için korunuyor
(MFT annexb→avcc, keyframe gate reset, ssh/scheduled-task izolasyonu, scp
partial-copy, keyring/DPAPI blocking gibi dersler flutter mimarisinde de canlı)
ama ürün kodu talimatı içermez.

## FLUTTER PIVOT — resmi durum (2026-12, session-drop COZULDU)

**Session-drop regression KAPANDI (canli PC kaniti):** kok neden protokolde session
acknowledgement olmamasiydi — client stream'ler acilir acilmaz PASS basiyor, host
untrusted close'u sonra dusuyordu. Fix: host ilk control mesaji olarak Hello gonderir,
client ack beklemeden success donmez (typed errors: HostRejectedUntrusted,
SessionAckTimeout, ClosedBeforeAck; ack timeout 35sn — approval akisi 30sn surebilir).
Canli kanit: pair sonrasi 15 tick kesintisiz akis (frames 24->442, drop=0, audio),
reddedilme durumunda artik sahte PASS yerine "host rejected session: untrusted".

**Flutter pivot TAMAMLANDI (FAZ5 infaz edildi):** winapp/webui wholesale silindi —
bu bölümdeki "silinecek" notları tarihseldir. Flutter app durumu: theme replica
(token extraction pixel-dogrulamali), shell+library+pairing, session core (video
pipeline e2e %100 decode efficiency 56-59fps, normalized input, stomp-proof monitor
picker, chat, clipboard), parity (file transfer id-bazli, reconnect backoff, cursor
overlay, WoL) + settings/approval/shield/tray/service/migration. Windows PC
host+client canlı kanıtlı.
PC erisim: ssh -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146 (BATU hostname CALISMAZ).
Flutter SDK: /Users/batuhanyuksel/flutter-sdk/bin/flutter (PATH'te degil).
Detayli faz durumu: docs/EXECUTION-LEDGER.md.

**COMMIT KURALI (2026-11-28, kullanici talimati)**: Commit mesajlarina hicbir arac imzasi/trailer'i ekleme — "Generated with ...", "Co-Authored-By: ..." satirlari YASAK. Author/committer her zaman `batu <batu3384@gmail.com>`. `batuhan@users.noreply.github.com` gibi uydurma noreply adresleri GitHub'da baska kullanicilara eslenir — 2026-11-28'de tum commit gecmisi bu yuzden filter-repo ile temizlenmek zorunda kalindi (129 committe Devin trailer'i, 2 committe yanlis email). Tekrari halinde yine history rewrite + force push gerekir.

## GUNCEL DURUM (2026-11-28, commit e39e239 sonrasi) — tarihsel snapshot; güncel mimari için en üstteki FAZ5 bölümü

Uc platform feature parity TAMAMLANDI ve e2e kanitli. Windows client tam matris
(video 60fps HEVC, ses, input, chat, dosya, pano, cursor, mic, trust self-heal,
churn); Windows host matrisi de tamam (Mac/iOS client'tan: video decode, input,
pano, ses playback, chat cift yon, mic playback). XCUITest iOS PASSED, smoke 6/6.
Son kapanan buyuk gap'ler: windows host wire format (annexb->avcc, decoded=0
bug'i), host chat drawer (MessageBox yerine), host uzak mic playback (dispatcher
hic yoktu — datagramlar dusuyordu). Asagidaki eski bolumlerin cogu TARIHI —
"Açık büyük işler" listesi stale; guncel acik isler:

1. UI parity fine-pass: yapisal parity tamam — pixel polish + filtre chipleri
   karari (Windows'a ozgu, macOS'ta yok; kullanici karari)
2. Cursor shape/bitmap fidelity — v1 yalniz pozisyon; protokol hazir
3. h264 modu dogrulamasi — windows host path'te hic test edilmedi (hevc hep testli)
4. Windows servisi (kilit ekrani/UAC) — buyuk faz, tasarim asagida
5. Kullanici kararlari bekliyor: Flutter pivot, kod imzalama, production Mac pair
6. 4:4:4 chroma keskin metin — yazilim encoder gerektirir (Jump Desktop parity)

mic parity notu: client mic capture (winapp) + host playback her iki platformda
e2e kanitli — harness 440Hz sine -> pc "uzak mic akisi basladi"; pc mic ->
harness "clientaudio peak>0". iOS/macOS client mic butonu uzun suredir var.

Bilinen Windows PC test ortami tuzaklari (hepsi dogrulanmis):
- keyring bu ortamda fail edebiliyor — identity+trust dosya fallback'ine duser,
  kalicilik yine de saglanir (trusted-*.store)
- discovery task'ine keyring erisimi SOKMA — blocking kitler (OnceLock cache zorunlu)
- MFT encoder annexb uretir, wire standardi length-prefixed (avcc) — HER encoder
  output'u annexb_to_length_prefixed'den gecmeli. annexb gonderilirse apple client
  hic decode baslatamaz (extractParameterSets length parse eder). MFT sequence
  header attribute'unu expose ETMEZ; vps/sps/pps ilk keyframe'den cache'lenip
  sonraki keyframe'lere prepend edilir (MFT yalniz ilk IDR'ye gomer)
- mac->pc e2e harness'i: RIFLO_CONNECT_PEER=<hex-prefix> RifloE2EHarness --connect
  (video+input+pano+ses hepsi olcumlu). input/pano ssh winstation'indan
  okunamaz — pc host log'u tek guvenilir kanit



Windows client remote cursor uçtan uca doğrulandı: harness periyodik cursor
akışı → wire → atomik slot → state push → DOM overlay. İki ölçümde pozisyon
değişimi kanıtlı (908,435 → 228,352), display:block, video paralel akıyor.
Kalan polish: object-fit/letterbox piksel hizası (v1 canvas rect yaklaşımı),
cursor shape/bitmap varyasyonları (macOS sendCursorBitmap zenginliği).
Feature parity matrisi artık cursor'ı da içeriyor — bilinen büyük gap kalmadı.

## Windows client input e2e kanıtlı (bu oturum)

PC → harness input zinciri uçtan uca doğrulandı:
- mouseMoveAbsolute koordinat mapping pixel-perfect (canvas merkezi → 640,360 @ 1280x720)
- mouseButton down/up çiftleri wire'a ulaşıyor
- keyboard UNICODE_KEY_FLAG|codepoint formatında — protokol standardı (input.rs),
  cross-platform uyumlu; winapp webui encoding'i doğru

Windows client feature parity kanıt matrisi (hepsi gerçek PC + harness e2e):
video 60fps HEVC ✓, ses pcm ✓, input mouse+keyboard ✓, chat çift yön ✓,
dosya transferi her iki yön byte-exact ✓, pano e2e ✓ (pc-pano-e2e-777/888 harness input log'da — clipboard harness'ın stdout'una DEĞİL /tmp/riflo-host-input.log'a yazıyor, teşhis tuzağı), self-heal ✓,
churn 8-cycle ✓.

## Chat parity durumu (bu oturum doğrulandı)

Windows CLIENT chat e2e kanıtlı: PC → harness → echo zinciri çift yön çalışıyor
(webui chat render + wire). winapp host.rs:366'da host-side chat callback de
implemente — ama Windows HOST olarak chat henüz e2e doğrulanmadı (harness
client-mode ile test edilebilir). "Windows host chat sessiz" notu stale —
implementasyon var, eksik olan doğrulama.

## Windows smoke 6/6 TAM YEŞİL + session-churn bug adayı (push sonrası, aynı oturum)

Temiz exe restart'ında smoke tam geçiyor: `video-surekli +120 kare/2sn` (60fps
sustained), `stats 60 fps · 466 kbps`. Smoke testine temiz-zincir fix'i eklendi:
connect tıklamadan önce `closeSession()` — açık session varken tıklama eski/yeni
çakışması yaratıyordu (video-surekli fail artefaktı).

**ÇÖZÜLDÜ — session churn zombi birikimi**: kök, webui disconnect handler'ının
`active_session = None` yapıp session'ı KAPATMAMASIYDI — task'ler (reassembly,
audio callback) ve QUIC connection yaşamaya devam ediyor, host'a zombi session
birikiyordu (ses sayacının churn boyunca kesintisiz artması kanıttı). Fix:
`ClientSession::shutdown`/`HostSession::shutdown` artık `&self` (Arc'ten
çağrılabilir) + connection.close() içeriyor; webui disconnect `session.shutdown()`
çağırıyor. Doğrulama: 8 connect/disconnect cycle sonrası 60fps PASS (churn-test
protokolü: /tmp/churn-test.js kalıbı), smoke 6/6 yeşil.

## Asimetrik trust deadlock — GERÇEK ÇÖZÜM e2e kanıtlı (2026-11-28 gece, push faa7954) — EN GÜNCEL

Önceki self-heal implementasyonu (996f82e) detection'ı yalnızca setup-error
path'ine koymuştu — PC e2e testi zincirin üç yerinden koptuğunu gösterdi:

1. **Deadlock'un asıl üreticisi**: pairing-armed host untrusted client'ı pairing
   connection'ı olarak kabul eder; client session stream'i açınca eski kod sessizce
   `return Ok(false)` diyordu — hiçbir close sinyali yok, client "session started"
   sanıyor, host application hiç görmüyor. Fix: pairing.rs non-pairing stream'de
   CONNECTION_CLOSE_AUTH_FAILURE close. **Pairing-armed hostlar untrusted client'ı
   endpoint'te reject ETMEZ — trust policy `pairing.is_armed()` yüzünden geçer.**
2. **Post-setup race**: ClientSession::new host yanıtı beklemez — close setup
   tamamlandıktan SONRA gelir. winapp'te 100ms poll monitor + ffi'de post-setup
   is_closed kontrolü eklendi.
3. **webui race-protection tuzağı**: 1.5sn stale-drop penceresi LAN'da milisaniye
   içinde dönen untrusted rejection'ı hep yutuyordu — untrusted artık stale
   kontrolünden ÖNCE işleniyor.

E2E kanıt zinciri (gerçek PC): deadlock → detect → revoke → re-pair sheet →
pin pair → host trust file persist (`afe70ae7a7 BATU` girdisi) → connect →
video akışı. cdp-pair.js notu: trusted+online cihazlarda pair butonu OLMAZ —
"esles tikla: yok" + empty-peer pair hatası bu durumun semptomu.

## Windows video pipeline bulguları (aynı oturum)

- **WebView2 bg throttling**: kilitli/occluded konsolda Chromium timer'ları 1Hz'e
  düşer — video 1fps + stall watchdog sahte reconnect loop'u. Fix: üç browser
  argümanı (Discord/Teams kalıbı) + watchdog document.hidden guard. Sonrası
  kilitli konsolda ~62fps.
- **HEVC decode Windows'ta ÇÖZÜLDÜ — "hardware kare yutuyor" teşhisi YANLIŞMIŞ**:
  asıl kök webui keyframe-gate reconfigure bug'ıydı. hvcc async fetch (ve vps/sps/pps
  sync extract) decoder'ı close edip yeniden configure ederken `_keySeen` resetlenmiyordu
  — fresh decoder'a delta chunk basılıyor, error loop'a giriyordu (keyframe required
  spam'i). Fix sonrası sustained **60fps hevc** ölçüldü (decodeQueueSize=0, spam 0).
  Caps'e hevc bit'i geri eklendi. Genel ders: decoder her close/reconfigure edildiğinde
  keyframe gate resetlenmeli — fresh decoder her zaman keyframe ister.
- **Windows ses e2e kanıtlı**: harness 20ms pcm akışı → wire → reassembly →
  audio_pcm_callback → WasapiRender.write_pcm zinciri kesintisiz (pcm frame #1000+,
  hata yok). Gözlemlenebilirlik: `ses: pcm frame #N` logları riflo-ui.log'da.
  Harness pcm'i sessiz (repeating 0) — plumbing testi, duyulabilirlik değil.
- ssh tunnel Windows'a: `localhost` IPv6'ya çözülüp sessizce fail edebilir —
  `127.0.0.1` explicit kullan; ölü ssh'lar portu tutar, lsof ile kontrol.
- wmic windows 11'de yok — EncodedCommand veya scp ps1 dosyası.

## Windows PC deploy/CDP tuzakları (2026-11-28 akşam) — TARİHSEL, webview2 dönemi

- **Zombi webview2**: `taskkill /IM riflo.exe` parent'ı öldürür ama msedgewebview2
  child süreçleri hayatta kalır — user-data-dir kilitli kalır, yeni instance CDP
  debug portunu (9222) açamaz. Deploy protokolü her ikisini de öldürmeli
  (deploy.sh güncellendi). Semptom: log "CDP acik" diyor ama netstat listening
  göstermiyor ya da port kısa süre sonra kapanıyor (FIN_WAIT/CLOSED artıkları).
- **CDP port instabilitesi**: art arda hızlı kill/restart döngüleri sonrası port
  bir türlü stabil listening'e gelmeyebilir — user-data-dir corrupt/locked
  şüphesi. Çözüm adayı (denenmedi): user-data-dir'i silip temiz başlatmak ya da
  PC'yi yeniden başlatmak. Derin debug'a girme — test infra'sı, ürün kodu değil.
- ssh tunnel: `ssh -N -L 9222:localhost:9222` — local port bazen ölü ssh'de
  takılı kalır, farklı local port (9223) denemek yerine önce pkill.

## Asimetrik trust self-heal (2026-11-28, push 996f82e) — EN GÜNCEL

Senaryo: host client'ı unutmuş (reinstall/keychain wipe) ama client host'u trusted
biliyor — eski davranışta client sonsuz "ulaşılamadı" döngüsüne giriyordu çünkü
rejection generic ağ hatasından ayırt edilemiyordu.

Zincir: endpoint accept katmanı untrusted peer'ı `CONNECTION_CLOSE_AUTH_FAILURE`
(0x5246_0001, riflo-net endpoint.rs) ile reject eder. `RifloConnection::
closed_as_untrusted()` primitive'i typed ayırt eder (legacy code 1 de normalize).
Integration test: `untrusted_rejection_is_distinguishable_for_self_heal`.

- FFI: distinct error code -10 → Swift `RifloError.untrustedByHost`
- Swift self-heal: RemoteSession stale trust kaydını revoke eder +
  `.rifloTrustDidChange` notification'ı DeviceDirectory'yi tazeler — cihaz
  eşleşmemişe düşer, dokunma pairing sheet açar
- winapp client: aynı revoke; webui: SessionFailed `untrusted` flag'i gelince
  reconnect loop'una GİRMEZ — re-pair sheet'i hedef cihaz için açıklamayla açılır

DİKKAT: trust yalnızca auth-failure close'da silinir — code 5 (user rejected)
veya ağ hatalarında silmek yanlış trust kaybı olur.

## Windows video decode — cozuldu (383e883)

HEVC hardware decode PC'de 56fps sustained calisiyor. Kesin kok zinciri:
- Windows MF HEVC decoder annexb stream'i yutuyor — W3C hevc registration spec:
  description'li decode'da chunk length-prefixed canonical OLMALI
- hvcC builder rust'ta (riflo-host-win/src/wire.rs, birim testli): emulation
  prevention strip + SPS ptl parse sart, js denemesi corrupt record uretiyordu
- codec string hvcc'den dinamik (VideoToolbox level 93, hardcoded L150 mismatch)
- connect'te keyframe istegi: ring cap 48 < keyframe interval ~112 — decoder
  acilamama durumu vardi
- tuzak: h264 25fps/hevc 1.5fps ayirt edici testi hevc-specific gosterdi;
  input 235fps output 1-2fps + queue bos + CPU dusuk = decoder yutuyor demek

## Oturum kazanımları (2026-11-28 sabah, push d11f7d7) — EN GÜNCEL

- **Internet mode relay path kanıtlı**: tüm transport testleri LanOnly'ymış — relay/discovery zinciri ilk kez testli (26/26 yeşil). Kritik timing: remote connect ancak `host.online()` sonrası güvenilir (iroh discovery publish gecikmesi). `RifloEndpoint.online()` expose edildi — production'da "uzaktan erişilebilir" durumu bununla işaretlenmeli.
- **WoL üç platformda tam**: Windows webui offline kartta "Uyandır" butonu (PC testi `wol sonuc true`), Apple tarafı zaten implementeydi.
- **Windows PNG pano** iki yön implementeymiş — matris kaydı stale'di, düzeltildi.
- **Flutter PC toolchain**: zip zip64 yüzünden tar.exe/Expand-Archive açamadı; çözüm 7-Zip. `C:\flutter-lan.zip` sha256 Mac'le eşleşiyor. Extract hedefi `C:\flutter-extract\flutter`. rustup+VS2022+cmake hazır.
- Bilinen tuzak: PC'ye scp BÜYÜYEN dosyada partial kopyalar — sha256 doğrula.
- **Windows installer kanıtlı**: Inno 6.7.4 PC'de kurulu (`C:\Program Files (x86)\Inno Setup 6`), `scripts/windows-installer.iss` ile `riflo-setup-0.1.0.exe` 5.9MB build edildi. Tuzaklar: iss `scripts/` altında çalıştırılmalı (`..\dist` path'i), winrm session'da GUI kurulum takılır — elevated scheduled task (RunLevel Highest) çalışıyor.
- **Flutter PC build fizibilitesi TAM**: toolchain + build + launch hepsi kanıtlı.

## Cross-platform strateji (2026-11-28 aksam, commit de6a637+) — TARİHSEL karar kaydı (pivot onaylandı ve FAZ5 ile tamamlandı)

Endustri arastirmasi tamam (docs/CROSS-PLATFORM-STRATEGY.md): hicbir ciddi
firma platform basina elle UI yazmiyor — RustDesk Sciter'i (HTML UI, bizim
webui'nin tek endustri benzeri) "painful" deyip terk edip Flutter'a gecti;
TeamViewer Qt; AnyDesk kendi toolkit'i. Flutter pivot onerildi, kullanici
onayladi, FAZ5'te webui silindi. F1-F10 adversarial bulgular dokumanda.

Kapanan borclar (hepsi push'lu): F3 IPC object-literal injection fix; F8 egui
~2900 satir olu kod silindi (shared.rs/frameslot.rs, eframe zinciri cikti);
tray "goster" zinciri webui'ye baglandi; F4 kismi keyframe recovery
(seq-gap + decoder-error'da CONTROL_REQUEST_KEYFRAME — protokolde zaten vardi,
webui hic kullanmiyordu); F2 e2e altyapisi repo'da (scripts/windows-e2e/:
deploy.sh, cdp-pair.js, cdp-smoke.js, harness-restart.sh); video wire kritik
bug fix — multi-frame concat len-aware parse (oncesi len okunmadan tum buffer
tek kare saniliyordu, bitstream corruption decoder kilitlenmesinin kokuydu);
macOS encoder MaxKeyFrameIntervalDuration=2sn (oncesi periyodik keyframe HIC
yoktu — wire'da sifir keyframe'in sebebi).

VIDEO PIPELINE KESIN TESHis (2026-11-28 aksam, olcumlu): wire'dan seqRate=126fps
geliyor ama decoder output 3fps — %97.6 frame decoder'da drop. Host/encoder
SAGLIKLI (yuksek fps uretiyor), sorun client WebCodecs tarafinda: keyframe'ler
decode ediliyor, delta'lar sessizce drop (queue=0, configured, error callback
ateslenmiyor). Supheliler oncelikli: (1) timestamp seq*33333 — 30fps spacing
varsayiyor ama stream 126fps geliyor, monotonic-olmayan spacing decoder'i
karistiriyor olabilir; (2) annexb conversion coklu-NAL frame'lerde; (3) HEVC
reference chain (VPS/SPS/PPS inline yalnizca keyframe'lerde — delta'larin
decode edilebilmesi teoride onceki reference'a bagli, keyframe sonrasi ilk
delta'larin bile drop'u reference tutarsizligina isaret). Ilk test: timestamp'i
monotonic artan sayacla degistir (seq yerine frame counter * gercek fps araligi).
Kalici mimari cozum yine F4: push-based binary pipe + proper jitter buffer.

## Windows webui auto-reconnect durumu (2026-12) — TARİHSEL; backoff/watchdog tasarımı flutter reconnect_controller'a parity olarak taşındı

- Implementasyon tamam ve push'lu: 5sn video-stall watchdog + 1/2/4/8sn backoff x 4 deneme,
  reconnecting UI durumu, kullanici-kapatti ayrimi (macOS RemoteSession parity).
- Kanitli: harness kill -> 5sn -> 'Baglanti koptu — 1/4 yeniden deneniyor' + connect cmd'lerinin
  Rust tarafina ulastigi riflo-ui.log'da goruldu.
- in-flight race fix'i yapildi: connect gonderildikten sonra timeout suresince watchdog paralel
  zincir baslatiyordu (log'da 1/4->2/4->1/4 pattern'i) — artik in-flight connected/4-deneme/
  closeSession'a kadar kaliyor.
- Recovery kanit durumu (2026-12): reconnect zincirinde ayni peer'a yeni session KURULDU
  (riflo-ui.log'da tekrar 'session started' + harness dosya transferi control channel'dan geldi).
  connect timeout 10sn'ye indirildi (iroh default 30sn+ idi — recovery latency'yi bu belirliyordu).
- KRITIK DOM BUG FIX: scheduleReconnect 'session-status' DIV'ine textContent yaziyordu —
  child'lari (spinner+session-status-text) kalici siliyor, sonraki openSession null'a yazip
  patliyordu. Recovery'nin calismamasinin asil sebebi buydu, QUIC degil.
- TAM E2E RECOVERY KANITLANDI (2026-12): harness kill + restart -> 25sn icinde video
  kullanici mudahalesi olmadan geri geldi (frames 286->dondu->101->677 surekli artis).
  Zincir: RIFLO_IDENTITY_FILE + RIFLO_TRUST_FILE env'leri harness'ta kalici kimlik/trust
  sagliyor (ad-hoc signed binary keychain yazamiyordu). Restart script bunlari kullaniyor.
  Son kritik fix: connected handler'da VideoPlayer.start() cagrilmiyordu — reconnect'te
  session kurulmasina ragmen video olu kaliyordu.
- olu Bonjour kayitlari TTL 120sn 'online' gorunur — test /tmp/riflo-test-peer hedeflemeli.

## webui oturum notlari (2026-11-28 gecesi, commit 8b086b3 sonrasi) — TARİHSEL (EN GUNCEL değil; FFI ring-buffer/threading dersleri canlı)

KANITLI ozellikler (hepsi uctan uca): video (HEVC WebCodecs), input (mouse+klavye, letterbox dogru),
clipboard, chat cift yon (echo testi), dosya transferi (listeleme/navigasyon/pull byte-exact),
traffic light minimize, uzaktan erisim toggle'i (gercek atomic), filtreler, unut (revoke), kalite
profili, monitor secimi (tek monitorde disabled item), sidebar collapse, webui default.

FFI tuzagi: riflo_session_send_* fonksiyonlari callback icinden cagrilinca reentrant block_on panic —
block_on_anywhere helper kullan (riflo-ffi lib.rs runtime() altinda). Yeni send_* FFI fonksiyonu ayni
helper'i kullanmali.

UIA: ssh interactive desktop'u goremez — scheduled task (uia-run.ps1); aria-label peer prefix encode'lu.
(Flutter doneminde UI otomasyon kanali vm-service semantics — UIA notlari webui
donemi dogrulamalarinin tarihsel kaydidir.)

tb-settings artik gercek: Metin gonder (unicode injection, inline modal — prompt() kullanma) + baglantiyi kes.

Dosya gonderme (client->host): tb-send butonu + surukle-birak. GetOpenFileNameW modal dialog
event loop'u BLOKLIYOR — ayri thread'de aciliyor, secim Cmd::FileDrop olarak geri donuyor.
send_files() toast bildirimi basar (state.notice). windows crate feature: Win32_UI_Controls_Dialogs.

Video decoder output durmasi COZULDU (c5b6d3a): kok neden tek-slot wire tap'in frame
kaybettirmesiydi — ring buffer (48 kare) + multi-frame concat response + seq gap tespiti.
Ayrica _keySeen/lastSeq session kapanisinda resetlenmiyordu (yeni connect'te decoder
keyframe'siz delta ile boguluyordu). Kanit: output surekli, 17-18fps stabil.
DERS: frame zinciri tasiyan polling tasarimlari her zaman ring buffer olmali, tek slot asla.

webui durum (2026-11-28, c532e74): kanitli ozellik matrisi tam — video (ring buffer,
surekli decode), input (mouse/key/scroll/typetext/shortcuts/modifier), chat cift yon,
dosya cift yon (pull byte-exact + push), clipboard, audio mute, stats, fullscreen,
dil secimi (TR/EN persist language.txt). shortcuts: macos KeyText.swift birebir,
host platformuna gore liste. auto-hide toolbar: ust-64px + drag-region hit-test fix.
BILINEN KUCUK ISRAF: webui'de native decode thread wiretap yaninda bosa calisiyor
(CPU) — video pencere acilmiyor ama decode ediliyor; wiretap varken skip edilebilir.
KALAN BUYUK: mic capture windows (hic yok), egui kaldirma (app.rs cerrahisi — UiEvent/
uilog shared, client.rs video window kodu karisik), zombie firewall dialog (kozmetik).

Yaris fix (2026-11-28): disconnect sonrasi hizli reconnect'te bayat closed/failed push'u yeni
session'i kapatiyordu — Connect cmd'sinde stale state dusuruluyor + js'de openSession 1.5s guard'i.

Pixel parity kaynak degerleri (macos Theme.swift): accent rgb(46,168,255), cyan rgb(64,219,242),
hue bandi 0.50-0.82 (sum%1000/1000*0.32 — tam wheel DEGIL), mesh bg white 0.05-0.07 + rgb(10,25,51)
lacivert (mor/magenta YOK). kart glyph: %40 width, stroke 1.1, url(#gg) beyaz-gri gradient,
zemin golgesi elipsi %60 y, aspect 16/10, radius 22.

## WebUI milestone durumu (2026-11-28, commit 7d3f3ed+) — TARİHSEL (EN GUNCEL değil)

TAMAMEN KANITLI (uçtan uca, harness ile):
- Video: HEVC WebCodecs decode + canvas — `video ilk kare render edildi 1280x720` log'u + capture kaniti
- Dosya transferi: dizin listeleme (mac home pc'de), klasor navigasyonu (Desktop invoke → path degisti), indirme byte-exact (22 byte test dosyasi), host-initiated send_file yakalaniyor
- Chat client→host: bubble capture'da gorundu
- Clipboard client→host: harness logunda dogrulandi
- Pairing: UIA InvokePattern ile PIN akisi tamamlandi
- Traffic light'lar: minimize UIA ile kanitli (window-state: Minimized)
- webui artik DEFAULT — argumansiz calistirma webui acar, egui `--egui` fallback

KRITIK MIMARI BILGILER:
- Dosya alimi KALICI accept loop ile — pull yaniti offer stream'i PullResult'tan SONRA gelir, gecici loop yarisi kaybeder (bu bug cozuldu)
- UIA InvokePattern input injection'in yapamadigini yapar — kartlar role=button + aria-label (online + peer8), dosya klasorleri klasor-<name> label'i
- UIA ssh'den interactive desktop'u GOREMEZ — scheduled task zorunlu; cikti dosyaya yazilip scp ile okunur
- Pencere class'i `Window Class` isim `Riflo` (winit degil!) — FindFirst NameProperty ile
- Video: object-fit contain + letterbox-correct scale (aspect korunuyor)
- mousemove 16ms throttle, chat input focus'tayken tuslar host'a GITMEZ (input leak fix)

KANIT BEKLEYEN (kullanici testi):
- Mouse/keyboard input uctan uca — zincir statik tam, harness /tmp/riflo-host-input.log ile dogrulanacak
- Chat host→client — macos menu cubugundan gonderilecek, badge+bubble gorunmeli

---

## Tiling artifact — GUNCEL DURUM (decode.rs stride fix commit'li ama BELIRSIZ)

Lock2D satir-satir kopya eklendi (decode.rs). Son capture: karolu yapi degisti — artik
dikey gri bandlar var ama harness pattern'i (yatay yumusak gradyan + tek wrap cizgisi)
ile birebir eslesmiyor. `decode: pitch=` logu HIC gelmedi — Lock2D cast muhtemelen
basarisiz (HEVC store decoder yazilim — contiguous IMFMediaBuffer veriyor olabilir,
yani stride=width zaten packed ve artifact'in nedeni BASKA bir sey).

Yonetime adaylari (siradaki oturum icin, oncelikli):
1. NV12 buffer'i decode sonrasi dosyaya dump edip lokalde ffmpeg/py ile gorsellestir —
   artifact decoder ciktisinda mi renderer'da mi kesinlesir.
2. Renderer UV plane offset'i: video_gl tightly-packed w*h + w*h/2 varsayiyor —
   harness chroma U=(128+idx) uniform oldugundan bandlar chroma'dan gelmez; LUMA
   tarafinda satir basina ekstra/missing byte varsa bandlar aciklanir.
3. Output dimensions 1280x896 mi kontrol — 896 SATIR UV icin h/2=448 dogru ama
   MF 16-aligned height kullanirsa (896 zaten aligned) sorun yok.

## Video renderer tiling artifact — KESIN SUPHELI (siradaki is)

Belirti (2026-11-28 capture): Windows client'ta harness videosu 2x2 karolu/bloklu gorunuyor
— ust/alt yarida chroma farki, ortada dikey yarilma. Video akiyor, decode calisiyor; bu saf render/stride sorunu.

Kok neden adayi (kanit zinciri hazir): decode.rs ~satir 425 — output sample
`IMFMediaBuffer::Lock` ile contiguous kopyalaniyor. MFT decoder output'u IMF2DBuffer;
stride width'ten buyukse (alignment) veya UV plane offset'i aligned height'a goreyse
padding/offset yanlis yorumlanir — tam bu artifact'i uretir.

Fix yolu: `buffer.cast::<IMF2DBuffer>()` -> `Lock2D(&mut ptr, &mut pitch)` — pitch'i logla,
stride != width ise satir satir kopyala (Y: height satir x width, sonra UV: height/2 satir
x width, plane baslangici pitch*height_degil ALIGNMENT'li olabilir — pitch ve total_length
uzerinden hesapla). Renderer tightly-packed varsayiyor (video_gl.rs) — decode tightly-packed
uretirse renderer'a dokunmak gerekmez.

Kesin teshis icin tek build: pitch + width + total_length + height loglanmasi yeterli
(beklenen total = pitch*height*3/2 mi yoksa width*height*3/2 mi — fark stride'i verir).

Firewall notu: ilk acilista Windows Guvenlik Duvari dialogu cikiyor (kod imzasiz) —
test PC'de "Izin ver" tiklanmali; installer/imzalama fasinda cozulecek (P3-16).

## Windows host video — COZULDU (commit 04cf7a6, 2026-11-28)

Host encode pipeline uctan uca calisiyor: harness connect testi HEVC frame akisi aliyor
(pair OK, CONNECT PASS, ~4fps statik masaustunde — DXGI degisim-bazli, dogal).

Kalinan gercekler (hepsi commit'li):
- Encoder MFT DXGI surface'i DXGI_ERROR_INVALID_CALL ile reddediyordu: BGRA duplication
  texture'i NV12 bekleyen encoder'a dogrudan verilemez + D3D device manager eksikti.
  Cozum: convert.rs VideoProcessor BGRA->NV12 (round-robin 2 texture) + SET_D3D_MANAGER.
- SET_D3D_MANAGER E_NOTIMPL donebilir — soft-fail sart, bazi MFT'ler implemente etmez.
- MF_E_BUFFERTOOSMALL: output buffer GetOutputStreamInfo().cbSize'dan gelmeli (test
  makinesi 3.9MB istiyordu, hardcode 2MB yetmiyordu). Tazeleme yolu da ayni boyutu kullanmali.
- MF_E_NOTACCEPTING (0xc00d36b5) fatal degil — backpressure; drain+skip yap, loop olmesin.
- Streaming mesajlari zorunlu: NOTIFY_BEGIN_STREAMING + NOTIFY_START_OF_STREAM.
- Encoder stream info: PROVIDES_SAMPLES flag'i yoksa sample bizden, varsa MFT'den okunur.

Windows PC deploy/test altyapisi (KANITLI, bu sekilde):
- ssh: `ssh -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146` (kullanici `batuhan`)
- ssh config'de winpc YOK — tam komut bu. PowerShell her zaman .ps1 dosyasi olarak scp ile
  gonderilip `powershell -NoProfile -ExecutionPolicy Bypass -File %USERPROFILE%\Downloads\x.ps1`
  ile calistirilmali — ssh->cmd->powershell zincirinde inline quoting bozuluyor.
- Hazir scriptler Downloads'da: winop.ps1 (yeni exe'yi aktif et), winrun.ps1 (logu sil,
  RIFLO_HOSTCONN_TEST=1 ile scheduled task baslat), winpin.ps1 (yeni oturumdan pin+host satirlari),
  winread.ps1 (log oku). Gercek log: %LOCALAPPDATA%\riflo-ui.log
- Test dongusu: build → scp riflo-new.exe → winop.ps1 → winrun.ps1 → pin'i logdan oku →
  /tmp/riflo-app-pin'e yaz → harness --connect. Harness'in Mac'in kendisini bulmasini onlemek
  icin dist/Riflo.app (-uitest-demo) ve advertise harness'i kill edilmeli.
- exe stale kontrolu: len + LastWriteTime eslesmeli. target/release/riflo.exe guncel olan.

Agac disi not: 0x887a0001 DXGI_ERROR_INVALID_CALL, 0x80004001 E_NOTIMPL,
0xc00d36b1 MF_E_BUFFERTOOSMALL, 0xc00d36b5 MF_E_NOTACCEPTING, 0xc00d6d72 NEED_MORE_INPUT.

Kalan optimizasyon (fonksiyonel degil): fps'i statik-ekran yanilsamasindan ayirt etmek icin
Windows masaustunde hareketli icerikle test; input view'lar frame bazli yaratiliyor (maliyetli).

# Riflo — Agent Knowledge Base

## Structure (v5)

- `crates/` — Rust core (QUIC/iroh, identity/trust/pairing, protocol, Windows host). FFI: `crates/riflo-ffi` (+ `include/riflo.h`).
- `apps/flutter/riflo_ui` — Windows app: Flutter UI + `rust_lib_riflo_ui` FRB bridge (workspace üyesi). Dart tarafı `lib/src/` (app/data/rust/theme); windows runner `windows/runner` (tray, video texture, WASAPI audio, shell channel).
- `apps/apple/RifloCore` — FFI Swift wrapper; `RifloMedia` — capture/encode/decode/Metal/input injection (includes the x264-based `CSharpEncoder` for the 4:4:4 sharp profile, macOS-only).
- `apps/apple/RifloKit` — shared macOS + iOS package: `DeviceDirectory` (device list), `RemoteSession` (session engine), `UI/` (library, pairing, session screens). Also `L10n` (tr/en localization) and the `RifloTouch` gesture engine.
- `apps/apple/RifloMac` — macOS app: `HostService` (remote access to this Mac), `HostController` (capture pipeline, multi-monitor spanning, fan-out multi-session), menu bar, `MainWindow`. `RifloE2EHarness` test host.
- `apps/apple/RifloIOSApp` — iOS shell (xcodegen: run `xcodegen generate` after `project.yml` changes).
- Test hooks live only in `DebugAutomation.swift` files (DEBUG); never put test code into product screens.
- Targets: macOS 26 / iOS 26. iOS discovery is Bonjour (`BonjourDiscovery`), macOS discovery is Rust mDNS.

## Localization contract

- UI strings are Turkish source keys wrapped in `L10n.s()` / `L10n.f()`; the English table lives in `RifloKit/L10n.swift`. Missing entries fall back to the Turkish source — never crash, but must be caught in review.
- Views that build strings programmatically carry `@AppStorage(L10n.defaultsKey)` so language changes re-render live.
- When adding a user-facing string: wrap it AND add the English entry in the same commit.
- Flutter/Windows uses the mirrored key-table pattern in `apps/flutter/riflo_ui/lib/src/app/riflo_l10n.dart` (tr+en tables, semantic keys, `S` surface in `riflo_strings.dart` — table/surface parity is audit-tested in `test/l10n_test.dart`).

## Windows parity wave (2026-11-27, commit 5dd4b5b)

DONE (all verified with xwin release build, dist/windows/riflo.exe is fresh):
- Chat both directions: host shows incoming messages in a MessageBox on its own
  thread; the client reads stdin lines and prints incoming chat (windows-subsystem
  apps inherit stdin/stdout when launched from a terminal)
- Remote file browser: host runs file_accept_loop per session (auto-accept into
  Downloads per the documented trust relaxation); client CLI: `riflo.exe
  browse/pull/push [path] [peer]`
- System audio streaming: WasapiLoopbackCapture fan-out to all sessions
  (the capture API existed but was NEVER WIRED before this wave)
- Monitor selection: F8 cycles on the client (bounded by monitor_list count),
  capture loop switches via the active_output atomic; invalid indices revert
- Display wake: ES_DISPLAY_REQUIRED|ES_SYSTEM_REQUIRED while controlled (tray loop)
- Privacy shield: click-through black layer + WDA_EXCLUDEFROMCAPTURE — locals see
  black, the client still sees the real desktop; tray toggle "blank screen while controlled"
- Cursor position streaming: CursorTracker is now wired — serialized fan-out
  from one tokio task (never tokio::spawn from a runtime-less std thread — panics)

DEFERRED (architectural work, do not write blind — PC testing comes first):
- Microphone chain (client mic -> host speakers): riflo-net HostSession has NO
  inbound datagram demux — HostSession::new takes no audio callback. Requires a
  host-side audio receive path in riflo-net first, then WASAPI eCapture on the
  client plus render on the host
- H264 encoder fallback: encode.rs is HEVC-only; wire codec negotiation and the
  decoder side must change together — caps bits exist but bitstream tagging must
  be verified
- x264 sharp mode (4:4:4): Windows port — CPU cost plus cross-compile toolchain
- Multi-monitor spanning: DXGI duplication is per-output; merging is large work
- Cursor BITMAP (shape) sync: position streams now; shapes need GetIconInfo bitmaps
- Device list/management UI: still tray + QR window only, no windowed management UI

## Verification commands

- iOS end-to-end XCUITest:
  ```
  cd apps/apple/RifloIOSApp && xcodebuild test -project RifloIOSApp.xcodeproj \
    -scheme RifloIOSApp -destination 'platform=iOS Simulator,name=iPhone Duo' \
    -only-testing:RifloIOSAppUITests
  ```
  Prerequisite: the harness must be running by absolute path (writes its identity to `/tmp/riflo-test-peer`, code to `/tmp/riflo-test-pin`) —
  `RIFLO_IDENTITY_MEMORY=1 RIFLO_TRUST_FILE=/tmp/riflo-e2e-trust <repo>/apps/apple/RifloMac/.build/debug/RifloE2EHarness --advertise`
  (with a relative path the harness never spawns and the test fails — check process/path first).
  RIFLO_TRUST_FILE is REQUIRED: the ad-hoc-signed harness can't write the keychain, so host-side trust
  records vanished on every restart — with the stable peer id (RIFLO_IDENTITY_FILE default) the iOS client
  remembers the harness as trusted but the host forgets the client → asymmetric trust deadlock: the pin
  field never appears, connect silently fails, no file offer arrives (the line-51 test failure was this).
  With the persistent trust file, restarts after the first pairing work as trusted-reconnect. On a FRESH
  SIMULATOR or trust mismatch: `xcrun simctl erase` the device — first run pairs with pin, later runs connect directly.
  Harness zombie encoder loops: in a long-running harness, accumulated loops killed the live session's
  video loop via the shared global err-streak (wire frames=0 while the session stayed alive — looked like
  a video decode regression, but was never a product regression). Fixed: per-session streak + deterministic
  isClosed reaping. If in doubt restart the harness — the decode chain can be validated on loopback via the
  connect-mode DecodeValidator output (frames/decoded/paramSets).

Datagram-path latent risks (read-only audit, 2026-11-28 — not active bugs, hardening backlog):
- `sendVideoOk` only proves admission into noq's queue: send uses drop=true semantics, queued datagrams
  can be silently discarded under backpressure — client-side frame arrival is the only honest signal.
- iroh force-enables multipath (8 paths) + NAT traversal in ALL modes incl. LanOnly; datagram frames are
  never retransmitted, so a blackhole candidate path (relay hairpin etc.) eats datagrams while streams
  (retransmitted) stay healthy — exactly the "streams work, datagrams vanish" shape. All riflo-net tests
  run LanOnly; harness/apps run Internet/N0 — Internet-mode high-volume datagram flow is untested at rust level.
- FFI video channel cap 256 with try_send: at 60fps bursts (~600-1800 frag/sec) consumer lag drops fragments;
  one dropped fragment kills its whole frame (150ms expiry → keyframe request). Watch video_dropped in telemetry.
- No runtime validation of fragment size vs connection.max_datagram_size() — static margin is only ~26-38 bytes
  at min MTU 1200; add session-start validation if sizing ever changes.
- `receiver.process_datagram` errors are silently swallowed in the client pipeline (session.rs) — log first N.

- Rust: `cargo test` (workspace), `cargo test -p riflo-ffi` (FFI suite ~10s)
- macOS build: `cd apps/apple/RifloMac && RIFLO_RUST_PROFILE=debug swift build`
- Swift unit tests: `cd apps/apple/RifloKit && swift test`, `cd apps/apple/RifloMedia && swift test`
- iOS package build: `cd apps/apple/RifloKit && xcodebuild -scheme RifloKit -destination 'generic/platform=iOS Simulator' build`
- Windows cross-check: `source scripts/windows-cross-env.sh && cargo xwin check -p rust_lib_riflo_ui --target x86_64-pc-windows-msvc` (plain cargo fails on ring; xwin required). Windows host crate'leri icin: `cargo xwin check -p riflo-host-win --target x86_64-pc-windows-msvc --features net-session`. Flutter app build'i cross degil PC'de: `flutter build windows` (deploy zinciri scripts/windows-e2e/).
- Flutter: `cd apps/flutter/riflo_ui && ~/flutter-sdk/bin/flutter test` + `flutter analyze`
- Packaging: `scripts/package-macos-app.sh release` → `dist/Riflo.app` (only the packaged app is a reliable test surface)

## Known traps

- After adding FFI symbols, `cargo build -p riflo-ffi` must refresh the staticlib or Swift builds fail with missing symbols.
- macOS window capture coordinates: capture = in-window + ~23px shadow padding.
- CGEvent coordinate clicking is unreliable because of click-through — prefer DEBUG hooks (macOS: `-uitest-hostmode`, `-uitest-autoapprove`, `-uitest-noapproval`, `-uitest-autoconnect`, `-uitest-remoteconnect`, `-uitest-badconnect`; iOS: `-uitest-autoconnect`, `-uitest-badconnect`).
- Killed harnesses' Bonjour records can look "online" for ~2 minutes (address record TTL 120s); tests pick devices by identity (`device-<peerId>`).
- iPhone Duo simulator screenshot: `xcrun simctl io <udid> screenshot --display=1 file.png`
- Protocol mouse buttons: 0=left, 1=right, 2=middle. Scroll unit is lines (clients convert pixels to lines).
- cargo test flake: a running harness's mDNS advertisement confuses loopback tests — stop the harness before testing.
- Bundle ids: iOS `com.batuhanyuksel.riflo`, macOS `com.batuhanyuksel.riflo.mac`. Team `7YVWLQPCG4` (automatic signing). The packaging script signs with a Developer ID certificate when present (`RIFLO_SIGN_IDENTITY` override).
- DEBUG `-uitest-demo` loads demo devices for design review (both platforms).
- iOS Info.plist keys live in `project.yml` › `info.properties`; xcodegen rewrites `Support/Info.plist` on every generation (hand-added keys are lost).
- iOS TestFlight: `scripts/testflight-ios.sh` (only .ipa → `dist/ios/Riflo.ipa`), `scripts/testflight-ios.sh upload` (uploads to App Store Connect). Build number is a timestamp.
- Xcode runs scripts with a restricted PATH; `Support/build-rust.sh` adds `~/.cargo/bin` itself. Simulate the GUI environment: `env -i HOME="$HOME" PATH=/usr/bin:/bin xcodebuild …`
- Remote pairing test: `.build/debug/Riflo -uitest-remotepair` (identity + code only, no IP/relay path with the harness).
- x264 licensing: x264 (GPL v2+) is statically linked into the macOS binary only (`#if TARGET_OS_OSX` guards — iOS compiles empty stubs). macOS distribution is therefore GPL-covered; iOS/Windows binaries contain no x264. See `NOTICE`.

## Current state (2026-11-27)

All feature phases through multi-session fan-out are complete and verified
(22/22 Rust suites, RifloKit/RifloMedia unit tests, iOS XCUITest end-to-end).
The repo is GitHub-ready: GPL v3 LICENSE, NOTICE, English docs, full tr/en
localization with in-app language picker. Open items that depend on the user's
environment: real Windows PC test of `dist/windows/riflo.exe`, code-signing
decision, iPad hardware-keyboard test. P4-20 (Windows service) has a design
in git history; deliberately not implemented without PC access.

## Windows UI render sorunu — SSH/zamanlanmış görev tuzağı (2026-11-27)

- Zamanlanmış görev (schtasks /it, şifresiz=S4U) ile başlatılan process interaktif
  masaüstünde pencere AÇABİLİYOR ama egui/eframe sunumu çalışmıyor: update() yalnızca
  ~2 frame çalışıyor, ekrana hiçbir şey düşmüyor, process canlı kalıyor, panic yok.
  DXGI capture aynı oturumda sorunsuz — sorun yalnızca pencere sunumu.
- Kullanıcının çift tıklamasıyla başlatılan aynı exe NORMAL ÇALIŞIYOR (eski UI'ı
  gördüler). Yani kod sağlam, başlatma bağlamı bozuk. RustDesk'in servis+agent
  mimarisi tam bu yüzden var.
- **Keyring/DPAPI tuzağı (ÇÖZÜLDÜ):** TrustedPeers::persistent + load() UI creation
  callback'inde senkron çağrılınca S4U oturumunda asılı kalıyordu — ilk frame hiç
  çizilmiyordu. Çözüm: arka thread'e taşındı (commit'te). UI thread'inde ASLA
  senkron keyring/DPAPI çağrısı yapma.
- wgpu backend'i bu ortamda da sunum yapamadı — glow'a geri dönüldü.
- Uzaktan test altyapısı PC'de hazır: C:\Users\batuhan\wshot2.ps1 (öne getir+screenshot),
  riflo-test/riflo-shot scheduled task'ları, rt2.ps1 (deploy+run). Ekran görüntüsü
  alma: schtasks riflo-shot çalıştır → shot.png scp. AMA render sorunu yüzünden
  gerçek doğrulama ancak kullanıcı oturumunda (çift tık/logon) mümkün.
- Doğru ürün çözümü: autostart Run key ile logon'da başlatma (registry zaten var:
  autostart.rs) — logon oturumu tam interaktif. Test için: kullanıcıdan bir kez
  logoff/logon ya da çift tık istenir, sonrasında UI canlı kalır.

## Windows egui UI — kritik dersler (2026-11-27)

- **egui'de `Area` her zaman panellerin ÜSTÜNE boyanır** (dokümante: "Any Windows and Areas will cover the top-level CentralPanel"). Tam ekran arka plan için ASLA Area kullanma — `ctx.layer_painter(egui::LayerId::background())` ile background layer'a doğrudan çiz. Bu bug tüm UI'ın görünmez olmasına yol açtı.
- **Custom FontFamily her zaman fallback'li kaydedilmeli**: `FontFamily::Name("bold")` hiç fonta bağlanamazsa epaint panic atar; eframe panic'i yutunca panel çizimi sessizce ölür, update loop çalışmaya devam eder — teşhis çok zor. Fallback zinciri sonuna default fontları ekle.
- Uzaktan Windows doğrulama: `ssh -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146`; exe `C:\Users\batuhan\riflo.exe`; deploy hash doğrulamalı yap. Pencere yakalama: PrintWindow (PW_RENDERFULLCONTENT=2) ile `wshot3.ps1` — z-order'dan bağımsız çalışır; zamanlanmış görevle interaktif oturumda çalıştır (riflo-cap2 task kalıbı). EnumWindows yalnızca aynı desktop'taki pencereleri görür.
- macOS'ta görsel iterasyon harness'ı: `/tmp/uiharness` — app.rs kopyası + mock backend; egui macOS'ta da çalışır. DİKKAT: harness gerçek riflo-crypto kullandığı için macOS keychain prompt'u tetikler ve process sessizce ölür — UI render doğrulaması ilk ~5 saniyede yapılmalı.
- Windows PC %125 DPI scaling kullanıyor — egui logical≠physical piksel.
- allocate_exact_size, ui.set_max_width cap'ini AŞABİLİR; sağ marj için available_width'ten aritmetik düş.

## PC host throughput — 60fps kapasitesi KANITLI (2026-11-28)

Motion injection testi (scripts/windows-e2e/pc-motion-test.sh): webui DOM'una
fullscreen animasyon enjekte edilip ekran surekli degistirildi, harness connect
ile frame rate olculdu.
- Statik desktop baseline: ~29-30fps (webui'nin kendi CSS animasyonlari — icerik-driven)
- **Motion doneminde: 48-72fps sustained** — pipeline 60fps sinifi throughput'u
  kaldiriyor, ~30fps gozlemi pipeline siniri degil icerik orani
- DXGI duplication degisim-driven: statik ekranda frame uretmemek dogru davranis
  (bandwidth/CPU tasarrufu); hareketli icerikte 60fps+ teslim ediliyor
- Acik gozlem: motion bitince frame akisi tam durdu (571'de donma) — rAF/interval
  throttle test artifact'i olabilir ya da ekran uyku/lock gurultusu; tekrar-testte
  pair "closed" verdi. Deterministic stall kanitlanmadi — onceki oturumlarda
  statik donem sonrasi input/files testleri hep video ile calisti.

## Windows host dinamik çözünürlük — E2E KANITLI (2026-11-28)

macOS ile aynı esiklerle implemente edildi ve PC'de dogrulandi:
- Nv12Converter.scaled(): input native kalir, output texture kucuk — D3D11 video
  processor donanimsal scaler conversion sirasinda ucretsiz uygular
- Capture loop scale karari: <2.5Mbps 3sn -> %66 -> %50; >6Mbps 20sn -> geri
  (hysteresis). Scale degisiminde converter+encoder yeni boyutta restart + keyframe
- RIFLO_FORCE_SCALE=100|66|50 test hook'u (LAN'da ABR dusmedigi icin zorlama)
- **Kanıt**: RIFLO_FORCE_SCALE=50 ile `host: scale %50 — 960x540` (1920x1080'den),
  harness client oturumu kesintisiz devam etti (decoder yeni parametre setleriyle
  boyut degisimini kaldirdi) — frame akisi 25/83/141 devam etti
- Iki platformda da dinamik cozunurluk tamam: muadil parity gap'i kapali
- ssh+powershell tuzagi: remote komutta $env cift tirnak icinde yenir — single-quote
  kullan ya da dosyayi scp ile gonder (riflo-launch.ps1 ornegi)

## P1-4 KAPANDI — Windows host e2e KANITLI (2026-11-28)

Harness --connect client-mode ile PC host'a (BATU/afe70ae7) gercek oturum:
mDNS discovery -> pair (PIN CDP'den okunur) -> CONNECT PASS -> ~30fps sustained
video (260 frame/9sn). Windows host capture+encode+network+pairing zinciri ilk
kez gercek bir client'tan dogrulandi.

**Test protokolu** (tekrarlanabilir — adim 1 webui donemine ait; flutter'da pair
UI'dan ya da vm-service semantics ile arm edilir, PIN Bu Cihaz sayfasinda):
1. PC'de pair arm + PIN oku
2. PIN'i Mac'te /tmp/riflo-app-pin'e yaz
3. `RIFLO_CONNECT_PEER=<hex-prefix> .build/debug/RifloE2EHarness --connect` —
   peer filter LAN'daki diger host'lara gitmeyi onler (harness'a eklendi)
4. Cikti: tick basina frame sayisi — video akisi + oturum stabilitesi

**Not**: PC host ~30fps veriyor (harness 56fps degil) — capture hedef fps'i
veya encoder sinirlamasi olabilir, ayrica incelenmeli. Bu test yolu Windows host
dinamik cozunurluk e2e'sinin de zeminidir: frame boyut degisimi client'ta gozlenir.

## Dosya transferi e2e KANITLI (2026-11-28)

Windows webui <-> macOS harness her iki yon byte-exact dogrulandi:
- **Pull (host->client)**: files panel -> Indir -> request_pull -> host file_accept_loop
  send_file -> PC Downloads'a byte-exact (PULL-KANIT-1795827654)
- **Push (client->host)**: file_drop/send_file -> harness offer handler accept ->
  /tmp/riflo-recv/'e byte-exact (RIFLOPUSH-UNIQUE-99887766)
- **Directory listing**: files_list -> build_listing — PC, Mac'in /Users/batuhanyuksel
  dizinini 81 satirla browse etti (subdir navigasyonu + pull butonlari calisiyor)
- Test: scripts/windows-e2e/cdp-files.js. AGENTS.md'deki "files hala stub" notu
  stale'idi — zincir zaten tam implementeymis, eksik olan e2e dogrulamaydi.
- **Harness identity bug fix**: advertiseOnlyMain MEMORY store kullaniyordu — her
  restart yeni peer id, PC'de zombi trusted kayitlari birikiyordu (4 adet). Simdi
  RIFLO_IDENTITY_FILE=/tmp/riflo-e2e-adv-identity kalici. TUZAK: /tmp/riflo-test-peer
  peer-id OUTPUT dosyasidir, identity store degil — ayni path kullanmak kimligi eziyor.
- cdp-pair.js cross-platform path (TMPDIR/TEMP fallback) + zombi temizleme calisiyor.

## UI parity durumu + iterate harness (2026-11-28, devam)

- **UI parity büyük ölçüde sağlanmış**: webui library/Bu PC/Ayarlar/session view hepsi
  macOS tasarım dilini takip ediyor (koyu tema, sidebar, pill kartlar, floating toolbar).
  Chrome iterate harness ile doğrulandı (scripts/webui-iterate/shot.sh — FAZ5'te
  silindi, tarihsel kayıt): mock state injection + headless screenshot.
- Platform değeri rust'ta std::env::consts::OS ('macos'/'windows' küçük harf); webui'ye
  apply_peer_found'da kopyalanıyor, platformLabel includes() ile eşliyor — zincir sağlam.
- CDP captureScreenshot WebView2'de GPU composite'i yakalayamıyor (corrupt renkler,
  içerik boş) — görsel verification macOS Chrome iterate ile yapılmalı.
- **Dinamik çözünürlük IMPLEMENTE EDİLDİ** (muadil parity gap'i kapandı):
  CaptureEngine.updateResolution (SCK updateConfiguration width/height) +
  EncodeEngine auto-restart — encode input boyutu session'dan farklı gelince
  VT session restart + keyframe zorlanır (testEncodeAutoRestartsOnResolutionChange
  yeşil: restart keyframe + yeni parameter sets). Karar: HostController
  evaluateResolutionScale — <2.5Mbps 3sn stabilse %66'ya, orada kalırsa %50'ye;
  >6Mbps 20sn stabilse kademeli yukarı (flap hysteresis). Client tarafı: WebCodecs
  decoder boyutu bitstream'den okur, displayWidth/Height callback'i zaten canvas
  resize ediyor. SINIRLAR: span (çift monitör) pipeline scale kapsamıyor; Windows
  native MftDecoder sized-init — boyut değişiminde kırılır ama webui WebCodecs
  yolu bağışık. E2E doğrulama production Mac pair blocker'ına takılı — ABR'yi
  düşük bitrate'a zorlayan network koşulu gerekir.

## Latency decomposition bulguları (2026-11-28, devam)

- **Input roundtrip ölçümü ÇALIŞIYOR** — scaling-invariant dikey geçiş çizgisi: harness
  mouse-x solunu parlak(235) sağını koyu(25) full-height encode eder; client canvas orta
  satırında geçiş fraction'ını okur. Upscale immune. cdp-latency.js: ort=232ms baseline,
  fraction'lar hedeflerle birebir (0.150/0.320/0.490...). Clock-independent (send+readback
  PC clock).
- Harness frame 1280x720 OLMALI — input decode koordinat uzayında gelir; 640x480'de
  mx>640 saturasyonu fraction mapping'i bozuyordu.
- **Encode pipeline depth masum**: input pts → sendVideo = 6.6ms (encDepthOrt harness
  logunda). Host-side toplam ~25ms (input receipt→frame boundary 17ms + encode 6.6ms + net).
- **Backlog client tarafında**: ring cap 48 @56fps = 857ms tampon; fetch throughput
  üretime yetişemeyince ring dolu kalıyor, decode geriden geliyor. İkinci ölçüm 854ms
  ile birebir uyumlu. Fix: cap 8 (worst-case 143ms + gap/keyframe recovery).
- Backlog pts ölçümü (latestWirePts-decodedPts) GÜVENİLMEZ: parse loop microtask'ında
  output callback çalışınca hep ~0 çıkar — pipeline derinliğini ölçmüyor.
- **DEPLOY TUZAĞI**: scp exe çalışırken sessizce başarısız (Windows file lock) —
  timestamp doğrulaması şart: kill → scp → LastWriteTime kontrol → start.
- Ring residence 2-5ms (fetch masum), ringlen=16 sürekli dolu — burst write pattern:
  wire read batching veya input delivery path kalan şüpheli. inpCapOrt 8.6ms +
  encDepthOrt 5.4ms = host input→wire 14ms, tamamen masum.
- Roundtrip run-to-run değişkenlik vahşi (227/513/807ms aynı kodda) — PC-side
  contention veya measurement artifact (getImageData GPU sync 4ms poll) elenmedi.


## Latency ölçüm metodolojisi (2026-12, commit 8c558c5)

- WIRE_TAP artık capture_ts_ns taşır; ring slot + video batch header'a pts_ns eklendi
  (header 22 byte: [codec][key][seq u64][pts u64][len u32]). JS decode chunk timestamp'i
  wire pts'ye bağlı — output frame.timestamp aynı clock domain'inde.
- **Backlog ≠ end-to-end latency**: latestWirePts - decodedPts yalnızca pipeline derinliğini
  ölçer. Decoder wire'a yetişiyorsa 0 çıkar (kanıt: 56.5fps sustained, backlog 0ms).
  Gerçek capture→display latency Mac clock (pts) ile PC clock (display anı) farkı ister —
  clock skew kompanzasyonu olmadan ölçülemez.
- Sonraki adım seçenekleri: (a) input-reactive harness pattern (luma row encoding harness'a
  eklendi ama scaling kırılgan — harness 640x480, upscale'de bit pattern bozuluyor),
  (b) clock sync: host session stats'a host timestamp ekle, PC fetch roundtrip ile skew tahmini.
- cdp-latency.js: peer dinamik (online+trusted), connect kart click, awaitPromise şart.
  PC'de exe home dizininde (C:\Users\batuhan\riflo.exe), C:\riflo-e2e YOK.
  CDP port 9222. scp C:/riflo-e2e'ye yazamaz — home'a yaz, winrun.ps1 basar.

## riflo-winapp video teşhis durumu (2026-11-27, commit b9f990b)

DÜZELTİLDİ ve doğrulandı:
- Pairing uçtan uca çalışıyor (d24233a): set_open(true) eksikliği + LAN direct connect
- Endpoint ömrü (c4c93bb): endpoint setup() sonunda drop olup bağlantıyı öldürüyordu
- MFT decoder aktivasyonu (b9f990b): MF_MT_FRAME_SIZE zorunlu (MF_E_ATTRIBUTENOTFOUND),
  output type GetOutputAvailableType'tan, MF_E_TRANSFORM_STREAM_CHANGE yenileme,
  keyframe isteği gönderimi (macOS requestKeyframeNow ile aynı)
- Decoder artık kuruluyor ve decode() hatasız dönüyor

AKTİF SORUN — video hâlâ boş:
frame_cb yalnızca ilk ~3 kare için çağrılıyor (len 511/453/417 byte — çok küçük),
sonra callback TAMAMEN duruyor. Keyframe isteğinden ÖNCE de böyleydi — sebep o değil.
Teşhis logları: decode ok — 0 frame cikti (decoder NEED_MORE_INPUT veriyor — keyframe
hiç ulaşmıyor çünkü akış 3 karede tıkanıyor). Şüpheler öncelik sıralı:
1. video_tx sync_channel/dispatcher tıkanması — frame_cb içinde decode() blokluyor
   olabilir (sync MFT corrupt/tiny input'ta takılabilir) — dispatcher ölür, akış durur
2. Reassembler büyük fragmentli karelerde (keyframe ~50KB) jam oluyor olabilir
3. Harness gerçekten keyframe üretmiyor olabilir — EncodeEngine keyframe isteğini
   işliyor mu kontrol edilmeli
GÜNCEL KANIT (20sn'lik run): ProcessOutput 40+ kez çağrılıyor — yani decode() ve
frame_cb SÜREKLİ çalışıyor, pipeline tıkanmıyor! Önce NEED_MORE_INPUT (0xc00d6d72),
sonra hata 0xc00d36b1'e dönüşüyor (= MF_E_TRANSFORM_TYPE_NOT_SET — output type geçersizleşmiş).
Hiç "stream change" logu YOK ama refresh başarısızlığı da yok — stream change tetikleniyor
ama refresh_output_type NV12 bulamadan sessizce başarısız oluyor olabilir (Err döndüğünde
log var ama Ok(false) yolu yok — incele). MUHTEMEL KÖK: stream change sonrası output type
yenileme düzgün çalışmıyor → decoder TYPE_NOT_SET'te kalıyor → sonsuza dek 0 kare.
Ayrıca "decode ok" satırı yalnız 3 — frame 4+'lar decode ok basmıyor ama hata da basmıyor;
cbn<30 gate'iyle çelişki — decode() içinde erken return yollarını tekrar incele.

FİNAL TEŞHİS (26a89c8 sonrası deneyler):
- Keyframe'ler ULAŞIYOR (frame #0/#27 key=true) — keyframe istek yolu çalışıyor
- Bitstream DOĞRU: ilk keyframe hex 0000001a 4001... = len 26 + nal type 32 (VPS) —
  length-prefixed HEVC, VPS/SPS/PPS in-band. wire.rs dönüşümü doğru
- TYPE_NOT_SET stream-change olarak ele alınınca refresh ÇALIŞTI ("output type yenilendi")
- AMA input frame size kaldırılınca sonsuz stream-change döngüsü (decode hiç dönmüyor)
  → input type'ta frame size ZORUNLU, ama 1920x1080 dummy gerçek 640x480 ile uyuşmuyor
DOĞRU ÇÖZÜM (kanonik MFT pattern): input type'ı MSDN'e göre yalnız MAJOR+SUBTYPE ile kur,
OUTPUT TYPE'I HİÇ BAŞTAN SET ETME — ilk ProcessOutput stream-change döndürür, o noktada
GetOutputAvailableType gerçek boyutlu tip verir, onu set et. Dummy frame size'a hiç
girme. Gerekirse SPS'ten gerçek boyutu parse et (HEVC SPS parsing) ve input type'ı onunla kur.
Ayrıca stream-change refresh döngüsüne max-iterasyon koruması koy (sonsuz loop engelle).

## Windows host+client — ÇÖZÜLDÜ (2026-11-28, commit 882644c sonrası)

Uçtan uca kanıtlı çalışanlar (Windows PC 192.168.1.146 ↔ macOS harness):
- video: H264+HEVC decode, egui glow renderer (native pencere yok), tam-ekran oturum
- input: mouse move/button uçtan uca (harness /tmp/riflo-host-input.log kanıtlı);
  klavye aynı input_tx kanalından (kod zinciri tam, gerçek-klavye testi kullanıcıda)
- clipboard: metin PC→harness kanıtlı (clipboard:text logu)
- TR/EN canlı geçiş: language.txt değişince bir sonraki frame'de geçerli; tablo tam
- pairing/accept/connect: Windows host modu dahil uçtan uca (CONNECT PASS + frame akışı)

Test köprüleri KALDIRILDI (artık yok): riflo-autoconnect.txt, riflo-autopair,
hostconn-test PIN köprüsü, keyframe dump, heartbeat spam, frame_cb periyodik loglar.
Doğrulama artık GERÇEK akışla: Bu PC sayfasından PIN göster → karşı cihazda pair →
kart tıkla → bağlan. uilog() ürün teşhis kanalı olarak kalıyor (%LOCALAPPDATA%\riflo-ui.log).

TEST ALTYAPISI (korunan — winapp donemi kaydi; güncel deploy zinciri
scripts/windows-e2e/deploy.sh — flutter build PC'de):
- deploy: ssh -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146 — taskkill /F /IM riflo.exe,
  scp exe, winstart.ps1 (scheduled task, interaktif oturum). capture: wincap.ps1 →
  Downloads\desk.png. .ps1 dosya pattern'i şart (inline quoting bozuluyor)
- harness: .build/debug/RifloE2EHarness --advertise (RIFLO_IDENTITY_MEMORY=1 ile kimlik
  restart'ta değişir — peer id harness çıktısından okunur)
- firewall: allow kuralları eklendi (in+out). Zombie "Windows Güvenliği" dialogu çıkarsa
  kullanıcı tek kez tıklar — release'te kod imzalama çözer

## WEBVIEW PIVOT (2026-11-28) — TARİHSEL: winapp/webui FAZ5'te silindi, talimat değil

Kullanıcı kararı: egui'nin tavanı yetersiz (epaint font rasterization, native blur yok,
animasyon sınırlı) — "macOS ile tamamen aynı" egui ile imkansız. Pivot: **wry (WebView2/WKWebView)
+ HTML/CSS/JS replica**. client.rs/host.rs backend AYNEN kalır, yalnızca UI katmanı değişir.

Mevcut durum:
- crates/riflo-winapp/src/webui.rs — wry+tao iskelet, ipc handler stub, `--webui` flag
- assets/webui/index.html — macOS LibraryView BIREBIR replica (sidebar, ambient mesh bg,
  glass cards, pills, filter bar, 16:10 device cards, hue-spot) — demo veriyle render ediyor
- wry 0.57.4 + tao 0.34 bağımlı (0.58 Rust 1.92 istiyor). serde/serde_json eklendi
- macOS lokal: cargo run -p riflo-winapp → webui::run() (cross-platform — iterasyon BURADA,
  Windows roundtrip'i gereksiz)

BİLİNEN AÇIK SORUN: macOS'ta pencere açılıyor (görevde görünüyor) ama (1) içerik siyah/boş —
with_html render edilmedi ya da timing; (2) pencere öne gelmiyor/kayboluyor — LSUIElement ya da
NSApplication activation policy sorunu olabilir (cargo binary'si bundle değil). Debug yolu:
wry'nin macOS'ta NSApplication sharedApplication activate gerektirdiğini kontrol et; tao'da
EventLoopBuilder::with_user_event vs; basit test: with_html yerine with_url("data:text/html,...")
ya da gerçek http server. WKWebView'de backdrop-filter ÇALIŞIR (Safari motoru).

Sonraki adımlar sıralı:
1. render+activation fix (üstteki)
2. IPC: rifloUpdate(devices json) ← Rust push; connect/pair/open_connect_sheet → Rust handler
   (app.rs discovery/DeviceEntry state'ini webui'ye taşı — daemon thread zaten var)
3. Windows xwin build: webview2-com crate derlenmesi test edilmeli — RISKLI nokta, erken doğrula
4. video: NV12 frame'leri WebGL texture'a — mevcut BT.709 shader GLSL olarak taşınabilir,
   frame'ler base64/binary IPC ile değil SharedArrayBuffer veya custom protocol stream ile
5. egui app.rs ancak webui feature-parity olunca emekliye ayrılır — parallel yaşam

## Kalan işler (2026-11-28, test köprüleri temizliği sonrası)

Çözülen büyük işler (detay tarihçesi silindi — hepsi doğrulanmış durumda):
- MFT decode pipeline (H264+HEVC), DXGI acquire, NV12 convert, encoder buffer boyutları
- egui video integration, glow renderer, input/clipboard zincirleri

KALAN — öncelik sıralı:
1. Oturum kontrolleri sheet gerçek akış doğrulaması (kalite/monitör/chat/dosyalar —
   kod zincirleri tam ama sheet'in kendisi hiç görsel test edilmedi; tıklama enjeksiyonu
   güvenilmez, kullanıcı testi veya uilog doğrulaması gerekir)
2. Klavye input gerçek-klavye doğrulaması (kanal mouse ile aynı, payload farklı)
3. UI polish devam: capture karşılaştırma zinciri kurulu (wincap.ps1 → desk.png).
   Bilinenler: firewall zombie dialogu capture'ları kirletebilir (kullanıcı 1 tık),
   offline kartlar dimmed. macOS referansı: /tmp/macref.png yeniden çekilmeli
4. P3-16 kalan: installer + kod imzalama (firewall/SmartScreen dialoglarını bitirir)
5. Chat host tarafı: Windows host'ta chat mesajı alındığında bildirim yok (macOS'ta
   menü çubuğu paneli var) — tray balonu eklenebilir


## WebUI pivot — kanıtlı state (2026-11-28) — TARİHSEL (devam eden çalışma değil; webui silindi, flutter üstteki GÜNCEL MİMARİ bölümünde)

**Pivot kararı**: egui tavanı yetersiz (font/blur/animasyon) → wry (WebView2) + HTML/CSS/JS. macOS SwiftUI'nin birebir replikası. Backend (client.rs/host.rs) değişmeden kalıyor.

**Kanıtlı çalışanlar**:
- wry xwin cross-compile ÇALIŞIYOR (webview2-com 0.39.1)
- WebView2 runtime PC'de kurulu: v158.0.4370.45
- **`0x80070578` invalid window handle ÇÖZÜLDÜ** — Win11 26H2'de CreateCoreWebView2Controller hiç gösterilmemiş HWND'de fail oluyor (wry/Handy issue #2320, yarış durumu). Çözüm: `window.set_visible(true)` + webview creation'ı event loop içinde `RedrawRequested`/`Resumed`'a taşımak. wrytest.exe ile "WRY TEST OK" ekranda kanıtlı, sonra riflo.exe'de de webview kuruldu.
- Application manifest zorunlu olabilir: `assets/riflo.exe.manifest` (supportedOS Win8/8.1/10/11 + PerMonitorV2 + longPathAware) — `riflo.rc`'ye `1 24 "riflo.exe.manifest"` ile gömülü.
- **HTML render zinciri**: headless Chrome ile hızlı iterasyon — `/Applications/Google Chrome.app/Contents/MacOS/Google Chrome --headless --screenshot=/tmp/x.png --window-size=1140,780 --hide-scrollbars --virtual-time-budget=2000 file://...` — `--disable-gpu` backdrop-filter'ı KIRIYOR (glass sheet'ler transparan görünüyor), gpu'lu modda doğru. Test kopyaları: page active class swap ile.
- **JS bug yakalandı**: `function ipc()` global tanımı `window.ipc`'yi shadow'luyordu — hem demo veri hiç yüklenmiyordu hem wry IPC kırılacaktı. `sendCmd` olarak rename edildi, demo koşulu `!(window.ipc && window.ipc.postMessage)`.
- CSS bug: `radial-gradient(circle 62% at ...)` geçersiz (circle yüzde almaz) — ellipse ile değiştirildi.

**HTML durumu** (`crates/riflo-winapp/assets/webui/index.html`, tek dosya):
- Sayfalar: devices (nearby pills + saved grid + remote entry + filtreler), Bu PC (uzaktan erişim toggle, yeni cihaz ekle/kod göster, kimlik, paired list), Ayarlar (dil seg, pano toggle, lan-only toggle, kimlik, paired)
- Sheet'ler: connect (kimlik input), pairing (6 haneli kod) — glass blur çalışıyor
- Session view: fullscreen siyah + spinner "Bağlanıyor…" + overlay toolbar (kalite/monitör/dosya/sohbet/ayarlar/kapat), hover'da görünür, Escape kapatır
- TR/EN: L10N tablosu + `applyL10n()` + `data-l10n` attribute'ları + render() T() kullanıyor — EN testinde tüm UI İngilizce kanıtlı
- Demo veri: `window.ipc` yoksa 4 demo cihaz render edilir

**Rust backend entegrasyonu** (`webui.rs` yeniden yazıldı):
- host daemon thread spawn ediliyor, tokio runtime ayrı thread
- mDNS MdnsBrowser task → state.devices (DeviceJson: peer_id/name/platform/online/trusted)
- TrustedPeers persistent("riflo-default-trusted") riflo-crypto'dan (riflo-net değil!)
- PeerMetadata'da platform YOK — sadece name/paired_at/last_used/revoked; platform mDNS'ten gelir
- IPC komutları mpsc channel → event loop drain: connect/pair/pair_start/pair_end/disconnect/forget/setting
- pair_start → `host::request_pairing_arm()` (YENİ helper host.rs'de — tray kalıbı pin_cache ile) → state.pair_code → JS push
- connect → `client::connect_shared(peer, uievent_tx)` hazır fonksiyon — SessionStarted/SessionFailed UiEvent'leri işleniyor
- Push: `evaluate_script("rifloUpdate('...')")` — 200ms WaitUntil pump, dirty flag ile
- l10n: `save_preference("tr"/"en")` + `preference()` helper'ları eklendi (persist_pref u8 kullanır)
- identity::load_identity() → public_key().as_bytes() → PeerId::from_bytes (Result!)

**Test/deployment zinciri**:
- Build: `cargo xwin build --release -p riflo-winapp --bin riflo --target x86_64-pc-windows-msvc` (~1.5dk+link)
- ÖNEMLİ: process ssh session'ından başlatılırsa interactive desktop'ta GÖRÜNMEZ (session 0). Her zaman scheduled task ile başlat: runtask.ps1 pattern'i (batuhan Interactive principal)
- Capture: runcap.ps1 (scheduled task → desk.png Downloads'a) — enum da aynı şekilde interactive session'da olmalı
- uilog: `%LOCALAPPDATA%\riflo-ui.log`, stderr redirect: Start-Process -RedirectStandardError

**Açık işler (öncelik sıralı)**:
1. Video pipeline YAZILDI (test edilmedi): mimari — client.rs WIRE_TAP static (frame_cb'de wire bitstream) → webui.rs WIRE_STORE (annexb'ye cevrilir, length_prefixed_to_annexb) → custom protocol `riflo` /video endpoint (binary: [1B codec][1B keyframe][8B seq][annexb], ?since=N ile 204) → JS fetch polling + WebCodecs VideoDecoder (avc1.640033 / hev1.1.6.L150.90, annexb description'sız) → canvas drawImage. Input forwarding: canvas mouse/key → sendCmd input → active_input_tx. UNICODE_KEY_FLAG|codepoint tek karakterler, HID Enter/Escape/Backspace/Tab/ok/F tuşları. Escape local'de kalır (session kapatır). URL formatı Windows: `http://riflo.localhost/video` (wry workaround). RİSK: HEVC WebCodecs Windows'ta HEVC HW decoder gerektirir — çalışmazsa h264'e codec tercihi negotiation'dan eklenmeli.
2. Session komutları (quality/monitor/files/chat) — SessionAction stub'ı var, session kanalına bağlanmadı
3. egui kaldırma — webui default olunca app.rs/eframe drop edilecek
4. Firewall dialogu: her exe deploy'da hash değiştiği için tekrar çıkıyor — test ortamında manuel "İzin ver" ya da installer+signing (P3-16)
5. Pixel-perfect polish — headless Chrome karşılaştırma zinciri hazır

## UI otomasyon durumu (2026-11-28 — input injection çalışmıyor)

**Kanıtlı çalışanlar**: mDNS discovery uçtan uca (batuhan Mac mini + riflo-e2e-adv harness nearby'de görünüyor, "5 cihaz · 3 çevrimiçi"), Rust→JS state push, riflo penceresi webui ile render ediyor.

**UIA BREAKTHROUGH (2026-11-28 — input injection rathole'u çözüldü)**: UI Automation Invoke pattern input injection olmadan çalışıyor! UIAutomationClient/UIAutomationTypes assembly'leri yükle, root'tan riflo process'ini ProcessIdProperty condition ile bul, FindAll Descendants ile elementleri gez, InvokePattern.Invoke() ile tıkla. WebView2 DOM içeriği UIA'da görünüyor (button/text elementleri). Kanıtlı akış: pair sheet açma + PIN yazma + Eşleş invoke → `webui: pair ok` loglandı. Kartlar `role="button"` + aria-label ile invoke edilebilir (aria-label'da online durumu + peer_id prefix encode ediliyor — role=button children'ı presentational yapar, iç text'ler UIA'dan düşer!). Encoding: PowerShell Türkçe karakterleri bozuyor — isim match yerine UTF8 hex dump pattern'i kullan (/tmp/uiadump.ps1 pattern'i). Firewall dialogu UIA root children'da GÖRÜNMEZ — shell consent surface, kapatılamaz; ama network'ü engellemiyor, sadece capture'ı kirletiyor.

**Connect video zinciri kanıtları (2026-11-28 03:04)**: UIA invoke → `webui: connect` → `webui: session started` → `js[info]: video protokol ilk kare geldi` — custom protocol fetch polling CANLI. AMA: decoder hiç configure olmadı (keyframe gate takılı olabilir veya poll loop ölü) — wiretap/js teşhis logları eklendi, sonuç bekleniyor.

**WEBCODECS SECURE CONTEXT (kritik bulgu)**: `VideoDecoder` undefined idi — neden: `with_html()` ile yuklenen HTML-string'in origin'i yok, secure context sayilmiyor (Microsoft dokumani: "Navigate to an HTML string" senaryosunda secure-context API'leri No). Cozum: html'i custom protocol `/` `/index.html` endpoint'inden servis et + `with_https_scheme(true)` + `with_url("https://riflo.localhost/index.html")` — sayfa https origin'li olur, WebCodecs acilir. Codec negotiation: Windows client caps'ten HEVC bit'i kaldirildi (bit0) — h264 garantili yol, hevc donanimi her PC'de yok; dinamik isConfigSupported sonraki faz. Teşhis loglari: wiretap seq/keyframe logu (seq=1,90,180...), js poll nabiz, unhandledrejection yakalama, isConfigSupported sonucu. HEVC keyframe'lerin geldigi kanitliydi (seq=1,14,27,41 key=1 codec=1) — sorun codec degilmis, api erisimiydi.

**VIDEO UCTAN UCA KANITLI (2026-11-28, commit d5222e1)**: capture'da harness gradyani canvas'ta canli — wire tap → custom protocol (https) → WebCodecs HEVC decode → render zinciri tamamen calisiyor. `isConfigSupported hev1.1.6.L150.90 = true` — PC'de HEVC var, caps'e hevc bit'i geri eklendi. CLIPBOARD da kanitli: webui session acikken PC panosuna konan metin harness loguna ulasti (`riflo-webui-pano-testi-77`) — connect_shared icindeki ClipboardSync webui'de de aktif. Kalan dogrulanmamis: mouse/keyboard input (zincir statik tam — InputFwd→sendCmd→parse_input→input_tx, egui kanitli kanalla ayni; UIA mouse event uretemedigi icin gercek kullanici testi gerek) ve session toolbar aksiyonlari (session_quality/monitor/files/chat — backend stub, session kanalina bagli degil).

**SESSION TOOLBAR GERCEGE BAGLI (commit 0a3335e)**: chat (send_chat+set_chat_callback, panel+badge+bubble — capture'da "merhaba-windows-test" bubble'i kanitli), kalite popoveri (quality_set → send_quality_profile), monitor popoveri (monitor_set → select_monitor, monitors>1 ise connected payload'inda). files hala stub. UIA toolbar butonlari title attribute'undan isimli gorunuyor (Kalite/Monitor/Dosyalar/Sohbet/Ayarlar/Kapat). Frameless pencere eklendi: with_decorations(false) + traffic light'lar (sol ust macos stili) + drag region (window_drag/minimize/maximize/close IPC). DIKKAT: frameless resize kenarlari tao'da dogal degil — test et, calismaazsa custom resize gerek.

**Input injection sorunu (UIA ile bypass edildi)**: scheduled task (interactive) ile SetCursorPos+mouse_event/SendInput tıklamaları WebView2'ye ulaşmıyor. SetCursorPos probe self-consistent (500,400→500,400) ama tıklama hiçbir varyantta etki etmiyor (logical+fiziksel koordinat, mouse_event+SendInput). DPI: ekran fiziksel 1920x1080, logical 1536x864 (125%). Capture CopyFromScreen LOGICAL üretir. Koordinatlar esles_crop ile piksel-precise doğrulandı — sorun koordinat değil, click delivery. Muhtemel nedenler: scheduled task input desktop izolasyonu, WebView2 raw-input pipeline'ı.

**Elevated console penceresi**: kullanıcının Administrator PowerShell penceresi x~185-560 y~145-560 arasını kaplıyor, nav item'ları örtüyordu — çözüm: riflo'yu MoveWindow ile x=580'e taşımak (uiclick.ps1'de PrepareRiflo yapıyor). Elevated pencere non-elevated process'ten taşınamaz/kapatılamaz.

**Firewall dialogu**: zombie — kural var (Any profile, Any proto, Allow) ama dialog kapanmıyor, input injection'la da tıklanamıyor. Shell consent surface olabilir. Network akışını ENGELLEMİYOR. Kullanıcı bir kez "İzin ver" tıklamalı.

**Test için kullanıcıya kalan gerçek akış**: (1) firewall "İzin ver" tıkla, (2) riflo-e2e-adv pill'indeki Eşleş'e tıkla → harness PIN'i `/tmp/riflo-test-pin`'de (restart'ta değişir), (3) PIN gir → pair, (4) kart trusted olunca tıkla → connect → video session. Video pipeline (WebCodecs) bu akışla ilk kez doğrulanacak — loglar riflo-ui.log'da, JS console hataları görünmez (webview devtools yok — gerekirse with_devtools(true) eklenmeli).

**Bilinen risk**: HEVC WebCodecs Windows'ta HEVC HW decoder ister — testte çalışmazsa codec negotiation'dan h264 tercihi eklenmeli. wire codec: 1=hevc, 3=h264.

## Flutter pivot spike (2026-11-28, devam eden)

- Flutter SDK: `~/flutter-sdk` (3.50.1 stable, PATH'e eklenmeli)
- Spike konumu: `apps/flutter/riflo_ui` — rust bridge crate'i workspace üyesi (`apps/flutter/riflo_ui/rust`)
- FRB: flutter_rust_bridge 2.11.1, codegen `cargo install` ile kurulu, `flutter_rust_bridge_codegen generate` (rust_input: crate::api)
- Rust bridge API'si `rust/src/api/mod.rs`: `generate_peer_id_hex` + `test_endpoint_bind` (iroh+tokio spike testi)
- cargokit entegre — flutter build rust'u kendisi derler
- Kritik spike soruları: (1) iroh async tokio FRB ile çalışıyor mu — test_endpoint_bind kanıtlayacak, (2) Windows build PC'de Flutter+VS build tools ister (cross-compile YOK)

## Flutter spike Faz 1 — KANITLANDI (2026-11-28)

Uc kritik teknik soru da dogrulandi (screenshot: cihaz listesi canli):
1. iroh+QUIC+tokio async zinciri FRB ile calisiyor (endpoint bind OK)
2. mDNS discovery rust->dart stream akiyor (StreamSink + watch_devices)
3. Gercek cihaz kesfi: "Batuhan Mac mini" + harness UI'da listelendi

Bulunan tuzaklar (kritik):
- sync frb fn icinde tokio::spawn PANIKLER — frb sync fns'i tokio runtime'siz thread pool'da
  calistirir. Cozum: kendi static runtime'inizi kurun (spike_runtime pattern'i api/mod.rs'de)
- macOS sandbox: /tmp yazma ve network engellenir — DebugProfile'da sandbox false yapildi
  (spike icin); prod icin network.client+server entitlement + NSBonjourServices plist'te sart
- crate adi cargokit konvansiyonu: rust_lib_<appname> olmali
- SystemConfiguration.framework podspec'te declare edilmeli (iroh netdev bagimliligi)
- flutter build komutunu MUTLAKA riflo_ui/ icinden calistir (cd kalici degil)

ABR e2e — KANITLANDI: additive increase 8.5/9/9.5/10Mbps tam AIMD 500kbps/interval.
Onceki "bos log" test altyapisi hatasiydi (log loopback modunda, pc advertise'e baglaniyor).

PC flutter: zip indirme yavas (47MB+/1GB), rustup kurulu, VS2022 BuildTools+MSVC var,
git+cmake var. Windows flutter build dogrulamasi SONRAKI OTURUMDA — zip tamamlaninca:
C:\flutter-sdk\bin\flutter.bat + repo clone + flutter build windows.

## Windows servis durumu (PC'de e2e kanıtlı, 2026-11 devam oturumu)

- `--service-install/remove` SCM entegrasyonu çalışıyor (AUTO_START), `--service-run` watch-loop 5sn tur
- Kanıtlı davranışlar: agent zaten console session'da çalışıyorsa servis spawn ETMİYOR (Toolhelp32 process enum — mutex `Local\` session-local olduğundan servis göremez); agent ölünce console oturumuna yeniden spawn (`WTSGetActiveConsoleSessionId`+`CreateProcessAsUserW`, `winsta0\default`, Session 1'de webview2 canlı doğrulandı)
- Servis log'u `C:\Windows\Temp\riflo-service.log` — Türkçe karakterler SSH cat'te mojibake görünür, yanıltıcı olmasın
- Tuzak: `taskkill /F /IM riflo.exe` hem agent'ı HEM servisi öldürür (aynı exe adı) — watchdog testi `taskkill /PID` ile yapılmalı; servis böyle ölürse SCM exit 1067 gösterir, bug değil
- Tuzak: trust store'daki İLK kayıt PC değil iPhone Duo olabilir — harness `/tmp/riflo-harness-trust.store` kayıtları `<hex-peerid>\t<isim>\t<ts>\t<ts>` formatında; PC peer id'sini isimle (`BATU`) eşleştirmeden `RIFLO_CONNECT_PEER` filtresi yazma, yanlış prefix "host keşfedilemedi" yanılsaması yaratır (bir tur kaybedildi). PC peer id: trust store'da `BATU` satırı.
- Tuzak: servis-spawn agent test env'lerini taşımaz — ürün davranışı bu, bug değil
  (webui donemi notu: RIFLO_CDP/WEBVIEW2 ortam degiskenleri artik yok)
- GÜNCELLEME (FAZ5): servis komutları artık standalone `crates/riflo-winservice`
  (`riflo-service.exe`) binary'sinde — winapp'in gömülü servis kodu değil; agent
  olarak sibling `riflo.exe`'yi (flutter app) başlatır. Yukarıdaki davranış
  notları winapp agent döneminde kanıtlanmıştı; flutter agent ile servis e2e'si
  henüz tekrar doğrulanmadı.
- Kalan dilimler: UAC/kilit ekranı input piping (secure desktop'ta yalnız SYSTEM+UIAccess enjekte eder — agent input'u named pipe ile servise iletmeli), reboot persistence e2e (AUTO_START konfigürasyonu doğrulandı, donanım restart testi yapılmadı), no-console-session bekleme davranışı

