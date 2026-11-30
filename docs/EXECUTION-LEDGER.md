# Execution Ledger — Flutter Pivot + Full Remediation Program

## Per-device consent and video startup

- Windows and macOS require host approval for paired devices by default.
  The host can explicitly allow one paired device to connect unattended.
  Denial or timeout ends the attempt without discarding the pairing.
- Clients separate connection approval from first-frame readiness.
  Missing video produces a bounded error with recovery guidance instead
  of a permanent loading state. The synthetic video test decoded all 60
  frames; the physical-device report was not reproduced end to end.
- A signed macOS test build and an unsigned Windows x64 Release were
  installed and launched, with rollback copies preserved. The Windows
  package matched the build SHA-256 locally and after transfer. ClamAV
  found no detections across the 20 files; no antivirus policy changed.

## Local discovery and bilingual device layout

- Replaced the timed library radar and empty-state result delay with a
  persistent Nearby devices panel on Windows and macOS. The status
  is distinct from the saved-device summary and does not depend on result
  count. New results appear without waiting for an animation.
- The Flutter bridge signals when the browser has started and the
  directory handles stream closure. macOS detects native browser startup
  success or failure. Saved devices
  and Connect by ID remain available when local discovery cannot start.

## Workspace redesign verification

- Windows and macOS now use a shared library hierarchy, graphite navigation
  and compact device cards. Connect and the secondary actions are separate
  controls; the saved-device filter no longer hides nearby devices. Native
  window controls and session ownership are unchanged.
- Windows approval blocks keyboard, pointer, and accessibility focus in
  the underlying workspace. Initial keyboard focus is on Deny.
- Flutter widget coverage includes 150% text scale in a narrow window,
  per-device access confirmation, and a connection with no first frame.

## Checkpoint — PC VALIDATION WAVE CLOSED (2026-11-30, commit eeb9da9)

PC erisim duzeltmesi: host **192.168.1.107** (.146 eski/kapali). ssh -i ~/.ssh/riflo-pc-test batuhan@192.168.1.107.

Wave-3 (fullscreen/viewport/reconnect/color) uctan uca PC-kanitli kapandi:

- **Fullscreen revert bug'i**: kok neden WindowsCaptionOverlay'in tree-shape degisimi —
  bare child <-> Stack>Padding>child gecisi Flutter reconciliation'da session page'i
  unmount ediyor, dispose exitFullscreen cagiriyordu (10-40ms revert). fsDebugLog
  enstrumantasyonuyla kanitlandi (5 dispose-exit/repro), fix sonrasi 12 enter/exit
  pair'de sifir reaktif exit. DERS: visibility degisimi agac seklini asla degistirmemeli.
- **Fullscreen state machine**: shared window-lifetime controller + serialized
  transition queue + execution-time target resolution. 5 alternating F11/toolbar
  cycle stabil, caption strip fullscreen'de pixel-verified gizli, 60fps sustained.
- **Reconnect storm**: FRB bridge ClientConnector bypass + non-terminal chains +
  overlapping attempts — 20k connect/3958 accept'ten tam 1 accept'e. Generation-gated
  single-flight connector + cancellation tokens + terminal chains. Fullscreen
  correlation da ayni unmount/mount cascade'mis — ayri video-pipeline bug'i yokmus.
- **BT.709 full-range**: wire format full-range (macOS host BiPlanarFullRange),
  client limited varsayiyordu. Fix pixel-proven: slope ratio 0.9998, flat-region exact.
  BORC: Windows host VideoProcessor nominal range'i dogrulanmadi — wire canonicalization
  (host-side normalize) ayri wave.
- **260/260 flutter test**, analyze temiz.
- TestFlight build 202611301137 yuklendi (permission strings + l10n + viewport dahil).
- macOS /Applications/Riflo.app permission-string'li taze build (notarize hala
  credential bekliyor: xcrun notarytool store-credentials riflo-notary --team-id 7YVWLQPCG4).
- Test infra notu: debug RifloE2EHarness 14fps uretir, release 60fps — fps validasyonu
  icin debug harness yaniltici.

Kalan bilinen borclar: offline cihaz platform ikonu (trust record'a platform alani —
core data-model isi), Windows host video range dogrulamasi, reconnect bottom card
overlap tasarimi, iOS ikon/launch polish, harness debug-build fps.


## Decision frame (user-approved)
- Flutter pivot: YES — webui receives ZERO further investment, wholesale deletion at Flutter parity.
- Windows UI must be a replica of the macOS SwiftUI design language.
- UAC/secure-desktop input piping: post-FAZ5.
- Windows "Tumu" span capture: hidden in picker for now, implementation later if wanted.
- 4:4:4 sharp-text encoder: post-release quality mode.

## Rulings log
- Ruling: /tmp one-off diagnostic scripts are NOT imported into repo — canonical set already in scripts/windows-e2e/, importing ephemeral diagnostics would violate the no-junk rule. Cost if wrong: regenerate small scripts when needed.
- Ruling: webui-specific bugs (dead toggles, XSS in index.html, DOM chat panel, reconnect chain duplication) are intentionally NOT fixed — dead code walking. Cost if wrong: Windows users keep broken settings toggles until Flutter parity lands; accepted trade.
- Ruling: core/protocol/host-side bugs ARE fixed now because Flutter rides the same core.

## Batch plan
### Batch 1 (parallel, in flight)
- SA-rust-core (e783a1c9): session ack protocol + close-reason observability + trust determinism. Files: crates/riflo-protocol, riflo-net, riflo-crypto, riflo-ffi, riflo-winapp/src/host.rs, RifloE2EHarness/main.swift
- SA-swift-core (2724d869): monitor sentinel+stomp+reconnect restore, input race, zombie host, ABR config merge, decoder reconfigure+teardown. Files: RemoteSession, InputInjector, HostController, HostService, DecodeEngine, CaptureEngine
- SA-swift-ui (55907e8b): Enter key 0x28, focus steal, tap threshold, panel idle, l10n coverage, KeyBar sticky mods. Files: RemoteCanvas+iOS, SessionScreen+iOS, SessionChrome, FileBrowser, LibraryView, L10n, RifloIOSApp
- SA-flutter-theme (f9b84dd4): token extraction + Flutter theme replica. Files: apps/flutter/riflo_ui/lib/src/theme/**

### Batch 2 (after batch-1 reviews)
- Flutter shell + navigation replica + device library + pairing flow
- Windows host core hardening (encoder cache, annexb fallback, fps control, audio align, service races)
- macOS host hardening wave 2 (accept-loop spawn-per-conn, remoteSpeaker leak, context leaks)

### Batch 3
- Flutter session: video texture pipeline + input (normalized 0-65535 from day one) + multi-monitor + chat
- PC e2e session-drop closure proof

### Batch 4
- Flutter parity: files/settings/reconnect/cursor/WoL
- Connect-race attempt-token structural fix in Rust core

### Batch 5
- Webui execution: delete assets/webui, webview deps, IPC/frame ring chains
- Installer refresh, macOS notarization, production Mac pair dogfooding

## Checkpoint (batch-2 dispatch sonrasi)
- Batch-1 COMMITTED+PUSHED: c7980dd (protocol ack/trust/observability), 2ac658d (apple fixes), 1634f5c (flutter theme)
- Batch-2 in flight: e84f0f32 (flutter shell+library+pairing), fa37896f (windows host core), 9f2d2909 (macos host wave2 + riflo_host_shutdown FFI)
- BLOCKED: PC (batuhan@BATU) ssh timeout — kapali/uykuda. winapp compile verify + session-drop e2e kaniti PC donunce yapilacak. MAC adresi kayitli degil, WoL denenemedi.
- winapp RISK: host.rs degisiklikleri macOS'ta type-check edilemedi — PC'de ilk cargo build'de match borrow + deref coercion hatasi cikabilir (SA-rust-core uyarisi)
- TDD kaniti: ack testleri fail-first dogrulandi, 34 transport + 33 crypto + digerleri yesil
- Kullanici kararlari bekliyor (round font, span capture) ama blokleyici degil

## Checkpoint 2 (wave-2 commit sonrasi)
- 4918ee3 macos host wave-2 COMMITTED (riflo_host_shutdown, accept isolation, CallbackGate) — push edilmedi henuz
- HALA CALISIYOR: e84f0f32 (flutter shell+library+pairing), fa37896f (windows host core hardening)
- Ikisi de disjoint dosyalarda; completion'lar gelince review+commit+push, sonra FAZ3 (flutter session) dispatch
- PC hala offline — winapp compile + session-drop e2e beklemede

## Checkpoint 3 — PC E2E DEVAM EDIYOR (compaction hazirligi)
- COMMITS: 61fcb46 windows host core (push edilmedi!), 4918ee3 macos wave2 (push edilmedi!)
- PC DOGRU ERISIM: ssh -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146 (BATU hostname CALISMIYOR — timeout!)
- Deploy YAPILDI: xwin build release temiz (host.rs ack degisikleri compile dogrulandi), riflo.exe PC'de calisiyor
- Harness build TAMAM: apps/apple/RifloMac/.build/debug/RifloE2EHarness
- CDP tunnel KURULU: ssh -N -L 9222:localhost:9222 -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146 (arka planda)
- SIRADAKI ADIM: pairing (cdp-pair.js kalibi scripts/windows-e2e/) sonra harness --connect ile session-drop e2e:
  RIFLO_IDENTITY_FILE=/tmp/riflo-harness-identity.key RIFLO_TRUST_FILE=/tmp/riflo-harness-trust.txt ile.
  Yeni observability sayesinde close reason artik harness ciktisinda gorunecek — regression yeniden uretilirse SEBEBI okunacak.
  Dikkat: pairing-armed host untrusted client'i close'lar — once trust/pairing durumu netlestirilmeli.
- HALA CALISAN AGENT: e84f0f32 (flutter shell+library+pairing) — digerleri tamamlandi+commit'lendi

## Checkpoint 4 — SESSION-DROP KIRILIMI
- CANLI KANIT: harness connect artik sahte PASS basmiyor — typed hata: "host rejected session: untrusted"
  (yeni session ack protokolu PC uzerinde dogrulandi, regression'in kok mekanizmasi artik gorunur)
- PC host harness'i TANIMIYOR: trust store'da kayit yok (reverse asymmetry senaryosu canli)
- SIRADAKI: re-pair akisi — cdp-pair.js PC tarafini otomatize eder (scripts/windows-e2e/cdp-pair.js),
  harness pair mod + pin. Pairing sonrasi connect testi: CONNECT PASS + frame akisi + close YOK = FAZ0 KAPANISI
- Harness komutu: RIFLO_IDENTITY_FILE=/tmp/riflo-harness-identity.key RIFLO_TRUST_FILE=/tmp/riflo-harness-trust.txt
  RIFLO_CONNECT_PEER=afe70ae7 apps/apple/RifloMac/.build/debug/RifloE2EHarness --connect
- CDP tunnel aktif (127.0.0.1 explicit — localhost IPv6 tuzagi!)

## Checkpoint 5 — FAZ 0 KAPANDI (session-drop regression COZULDU, canli PC kaniti)
- CONNECT PASS artik gercek: "host oturum onayi alindi — BATU" sonrasi basiliyor
- 15 tick sustained: frames 24->442, decoded=frames, drop=0, audio kesintisiz
- pairing akisi: cdp pair_start -> pin /tmp/riflo-app-pin -> harness pair OK -> trusted connect
- /tmp/cdp-arm-pair.js pair otomasyonu (repo'ya tasinmali adayi)
- PC dogru erisim: ssh -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146
- KALAN BATCH-2 ISI: flutter shell test dogrulamasi + commit (flutter test kosuyor)
- SONRA: FAZ 3 dispatch — flutter session (video texture + normalized input + multi-monitor + chat)
Flutter SDK: /Users/batuhanyuksel/flutter-sdk/bin/flutter (PATHte degil — tam yol kullan)

## Checkpoint 6 — BATCH-2 TAMAM, FAZ 3 SIRADA
- TUM COMMITLER PUSH'LU: c7980dd, 2ac658d, 1634f5c, 4918ee3, 61fcb46, c54a418 (origin/master guncel)
- TAMAMLANAN FAZLAR: FAZ0 (session-drop CANLI KANITLI KAPANDI), FAZ1 (apple fixes), FAZ2 (flutter theme+shell+pairing), FAZ4a (win host core), FAZ4b (mac host wave2)
- FLUTTER SHELL NOTLARI: test 17/17 PASS; bilinen eksikler — host media yok (NoopEncoderControl), QR payload sadece id+pin, settings toggle'lar UI-state, integration test placeholder
- SONRAKI ADIM — FAZ 3 DISPATCH PLANI (3 paralel agent):
  1. SA-flutter-video: HEVC bitstream -> windows MFT decode -> flutter texture (spike 43fps kanitli, MethodChannel('riflo/video') mevcut session_page.dart'ta). Zero-copy texture hedefi. Dosyalar: apps/flutter/riflo_ui/{lib/src/app/session_page.dart, windows/, macos/ runner, rust video API}
  2. SA-flutter-input-chat: normalized 0-65535 input (WEBUI'NIN PIXEL BUG'INI TEKRARLAMA — monitor-rect aware), multi-monitor picker (sentinel-free, Tumu windows'ta gizli), chat cift yon (host tarafi core zincir fix dahil), clipboard. Dosyalar: apps/flutter/riflo_ui/lib + rust api
  3. SA-connect-race: Rust core attempt-token structural fix (crates/riflo-net/session.rs) — digerlerinden disjoint
- PC e2e dogrulama kalibritmi hazir: deploy.sh + cdp-arm-pair.js + harness --connect
- KULLANICI KARARI BEKLEYEN (bloklayici degil): rounded font, span capture

## Checkpoint 7 — FAZ 3 CORE TAMAM (push'lu: c5af008 net connect-race, 57a5cd5 flutter session core)
- Video e2e macOS'ta KANITLI: decoded==wire %100, 56-59fps, lat 1.5-2.4ms, reconf=1/20sn
- Input normalized dogru, monitor stomp-proof, chat+clipboard+chrome tamam — 127/127 flutter test
- Connect-race yapisal fix: ClientConnector generation model + cancellation-safe accept — 52/52 riflo-net
- WINDOWS C++ DECODER HIC DERLENMEDI — kritik risk, PC build dogrulamasi siradaki is
- PC build yolu: git bundle + scp, flutter C:\flutter-extract\flutter\bin\flutter.bat, e2e entrypoint /tmp path'leri unix-style (PC adaptasyonu gerek)
- SONRAKI BATCH: (1) PC flutter windows build iterate [SA], (2) FAZ4-d parity: file transfer/reconnect/cursor/WoL [SA]
- FAZ5 kaldi: webui infazi + installer + notarization + dogfooding

## Checkpoint 8 — FLUTTER SHELL GORSEL DOGRULAMA
- macOS debug build + canli screenshot: sidebar/brandmark/nav/device cards/filter chipler/remote entry dogru
- CANLI mDNS kesif kaniti: BATU (PC) "Found nearby" altinda Pair butonuyla gorunuyor — discovery zinciri flutter'da calisiyor
- Saved devices + offline merge calisiyor
- pencere capture kalibi: osascript activate + CGWindowList wid + screencapture -l (Quartz pyobjc yok, swift -e kullan)

## Checkpoint 9 — KULLANICI GERI BILDIRIMI (canli uygulama incelemesi)
- Kullanici flutter app'i macte acik gordu (debug build — ben verification icin acmistim, KAPATMADIM)
- SIKAYETLER: (1) app icon + in-app icon yanlis/default, (2) arayuz mac ile farkli (fidelity gap), (3) turkce dil secimi yok/calismiyor, (4) genel eksikler
- AKSIBLAR: icons agent dispatch (6fb2fedf) — macos+windows bundle iconlari + BrandMark fidelity
- L10N + FIDELITY PASS: parity agent (53bf276b) bitince siraya alinacak — dosya cakismasini onlemek icin sirali
- session_controller editleri agent'inmis, kullanici elle mudahale etmemis — conflict yok
- 9336a41 windows link fix commit'li (push edilmedi henuz)

## Checkpoint 10 — GECE OTONOMISI (kullanici yatty, tam yetki)
- Kullanici emri: sabaha kadar 3 uygulama da hazir — tam performans tam kalite. Soru sorma, onay bekleme.
- Webui infazi zaten onayli (daha once acikca emretti) — FAZ5'te uygulanacak
- GECE PLANI:
  1. parity (53bf276b) + icons (6fb2fedf) completion -> review+commit
  2. l10n TR/EN + replica fidelity pass [batch]
  3. flutter windows PC full session e2e (video+input+chat gercek oturum) — pairing CDP ile otomatize
  4. FAZ5: webui wholesale deletion + installer refresh + macos notarization pipeline (credentialsiz hazirlanabilen kisim)
  5. iOS/macOS polish bakiyesi (tap threshold, panel idle kalintilari, coklu dosya)
  6. AGENTS.md guncelleme + final smoke regresyonlari
- PC flutter build pipeline kanitli: bundle+scp+flutter build windows — 21sn incremental

## Checkpoint 11 — FAZ5 infaz envanteri (hazirlik, henuz infaz YOK)
- silinecekler: crates/riflo-winapp/src/webui.rs (1173 satir), assets/webui/index.html (2447 satir), wry+tao dependency zinciri
- ayristirma gerekenler: frameslot.rs/shared.rs/qrwindow.rs/shield.rs hangi parcalari webui'ye ozel — infaz agent'i ayiklayacak
- ONKOSUL: flutter windows'ta CANLI video session kanitlanmadan infaz yapilmaz (windows kullanilamaz hale gelir)
- SIRADAKI BAYRAK ISI: flutter macos client -> PC windows host canli session e2e (pairing CDP-arm + integration entrypoint)

## Checkpoint 12 — GECE YARISI DURUM (compaction hazirligi)
- PUSH'LU: c375005 notarization, cd562b7 l10n+fidelity, 3d7ea17 icons, be92103 parity, e3418a8 docs
- AMIRAL KANIT: flutter macos client -> PC windows host CANLI session — 1080p wire==decoded %100, lat 2ms, trust kalici
- ACIK ISLER:
  1. SA 407903c0: FRB stream cancel deadlock root fix (KRITIK — await sub.cancel() remote host'ta takiliyor; reconnect'i de vurabilir). Dognulama: e2e entrypoint await restore ile PC'de akici olmali
  2. SA 16f1e857: ios polish (cok uzun surdu — completion'da review+commit)
  3. FPS-30 SORUNU (atanmamis!): INITIAL_FPS=60 ama runtime'da "fps 30 encoder yeniden kuruldu" — bir sey host'u 30'a cekiyor (ABR feedback? quality default mapping? harness/flutter setQuality gondermiyor). kullanici tam performans istiyor — cozulmeli. baslangic ipucu: host.rs quality handler + ABR control yazanlar
  4. flutter e2e'de texture hang cozuldu ama pair "rejected" durumunda bile connect calisti (trust kalici — DOGRU davranis)
  5. PC'de riflo.exe bir kez olmussu bulundu — crash kaydi yok; supheli: kullanici pencereyi kapatti (webui-close-kills-host bilinen bug — webui infazinda moot)
- SONRAKI BATCH ADAYLARI: fps-30 fix, FAZ5 webui infazi (flutter PC session e2e tamamlaninca), windows installer refresh, PC'de flutter RELEASE build + gercek kullanici dogfooding hazirligi

## Checkpoint 13 — gece yarim sonrasi
- PUSH'LU: 4ae09c7 frb cancel deadlock root fix, 03910be fps pacing+poisoning, d09531a windows mft decoder+conversion, ios polish 2e50794, app names
- KANITLAR: windows native decode 56.8fps PASS (pc), mac client<-pc host 1080p %100, pacing fix 46-53fps vs 25-38 kontrollu olcum
- ACIK: SA e54afbe8 pc pure-harness final, SA 87bf3e62 flutter windows HOST media (son buyuk parity gap — NoopEncoderControl mod.rs:1278)
- SONRA: host media bitince -> windows flutter host e2e -> FAZ5 webui infazi -> installer -> dogfooding
## TEK KULLANICI-AKSIYONU (sabah icin): xcrun notarytool store-credentials riflo-notary --team-id 7YVWLQPCG4 — apple id app-specific password interaktif gerektirir, pipeline hazir (scripts/macos-release.sh)

## Checkpoint 14 — AMIRAL KANIT TAMAM (gece)
- PURE harness PASS windows'ta: await sub.cancel() dahil hic mudahalesiz texture+connect+video, sustained 57.8-59.9fps, wire=966 decoded=834, lat ~2ms. head 1c5cc65 her iki tarafta
- cancel deadlock root fix (4ae09c7) windows'ta da dogrulandi
- flutter windows CLIENT artik kanitli calisan urun — client parity tamam
- NOT: pc'de kullanicinin riflo.exe'si kapali gorunuyor (count=0) — host-media testleri icin gerekmez (flutter app host olacak)

## Checkpoint 15 — FAZ5 blueprint hazir, parity kapanisi yuruyor
- PUSH'LU: 2b14ea9 flutter windows HOST media (canli pc kanitli: 1081/1081 frame, audio, input pixel-accurate, mic, dosya byte-exact)
- FAZ5 BLUEPRINT (SA 47592ef5): winapp wholesale retirement; infaz sirasi, shield port tasarimi (dedicated thread, riflo-host-win'e), close-to-background+tray mimarisi, binary rename riflo.exe onerisi, KRITIK migration: flutter %APPDATA%\RifloFlutter vs legacy %APPDATA%\Riflo — migration yoksa tum pairing'ler kaybolur
- AKTIF: SA aeb261cb client-audio+host-chat, SA f1417d55 pc gercek-exe host e2e, SA 57e0ef3b winservice crate
- SERILEME: aeb261cb bitmeden rust/runner baska ise verilmez (ownership)
- KALAN PARITY LISTESI: lan_only+approval+settings persistence, shield port, tray/close-to-bg/autostart/single-instance, binary rename, identity migration, installer refresh, webui infazi

## Checkpoint 16 — FLUTTER WINDOWS HOST GERCEK-EXE E2E KANITLI
- ui sharing toggle (vm-service semantics ile otomasyon!) -> pairing -> harness connect: frames=939 decoded=939 dropped=0, audio 40sn, input cursor tam merkeze (960,540), pano byte-exact, monitor list, mic playback. winservice crate push'lu (9f64498)
- flutter windows artik host+client kanitli urun — FAZ5 teknik onkosullari buyuk olcude saglandi
- VM-SERVICE SEMANTICS = flutter ui otomasyon kanali (cdp yerine) — ext.flutter.accessibility.getSemanticsTree + koordinat click
- kalan: aeb261cb (client audio+chat), parity batch (lan_only/approval/persist/shield/tray/rename/migration), installer, infaz

## Checkpoint 17 — son parity batch yuruyor
- PUSH'LU: 20f462f client audio playback + host chat (mac'te canli kanitli, 171/171 test)
- AKTIF: SA e9e88134 (settings+approval+shield+migration — rust/lib/host-win), SA 2ef924a8 (tray/close-to-bg/rename riflo.exe/installer — windows runner+scripts)
- deadconst stray binary temizlendi
- sonraki: iki agent bitince integration + son pc smoke -> FAZ5 infaz commit'i -> dogfooding build
## checkpoint 17.5: parity batch-1 push lu 5e90fae (settings+approval+shield+migration+keep-awake). kalan: runner agent (tray/rename/installer) -> sonra FAZ5 infaz

## Checkpoint 18 — FAZ5 KAPANDI, PIVOT TAMAM (bfa0b38 push'lu)
- winapp+webui+cop sunculari TAMAMEN SILINDI: 56 dosya, ~10k satir, lock -1.7k satir
- final dogrulama: cargo workspace 170 test yesil, flutter 187/187, xwin windows green
- macos imzali release hazir: dist/Riflo.app + Riflo-0.1.0.dmg (notarize icin tek kullanici aksiyonu: xcrun notarytool store-credentials riflo-notary --team-id 7YVWLQPCG4)
- installer guncel payload ile derleniyor (28mb, pc'de); service riflo-service.exe ayri crate
- SABAHA KALAN dogrulamalar: gercek Inno install/upgrade testi, shield/autostart pc runtime, close sirasinda canli session continuity, windows audio playback kulak testi

## Checkpoint 19 — final pc runtime batch (SA 237ca91f)
- PASS: close-during-session continuity (frame'ler kesintisiz), autostart registry+is_enabled durustlugu, migration peer-continuity+idempotence (17 trust kaydi tasindi, afe70ae7 peer korundu)
- PASS-UYARILI: privacy shield dogru calisiyor AMA shield acikken video akisi duraksiyor (frames 38'de donuyor) — DXGI change-driven capture, shield her seyi ortunce dirty-frame uretimi duruyor OLABILIR; uzak masaustu guncellenmezse shield ozunde islevsiz — ARASTIRMA GEREK (anydesk/teamviewer display-driver blackout kullaniyor)
- FAIL-KRITIK: flutter windows CLIENT -> harness baglantisinda wire=0 audio=0 (30sn, video dahil). pair+connect basarili, host kabul ediyor ama client hic frame almiyor. integration_test entrypoint ile AYNI topoloji checkpoint 14'te PASS vermisti — production session path regresyonu suphesi (audio wiring/settings gate/clipboard provider?). INCELEME AKTIF
- BLOCKED: installer dongusu — service payload build'i eksikti

## Checkpoint 20 — KRITIK REGRESYON COZULDU, PIVOT TAMAM (663b3c8)
- kok neden: eprintln! windows gui process'te kapali stderr pipe'a yazarken PANIC — ClientSession::new'da unwind, frb unawaited executor'da gorunmez. wire=0/audio=0'un gercek sebebi media degil stdio'ymus
- fix: windows'ta stdio bir kez log dosyasina redirect (mod.rs:60-110). kanit: integration PASS 58.8fps + production autopair wire/audio akiyor, decodeErrors=0
- KALAN BORCLAR (oncelik sirali, hicbiri blocker degil):
  1. riflo-net eprintln! -> panic etmeyen writeln!.ok() hardening (stdio redirect zaten sistemik mitigasyon; savunma derinligi)
  2. shield-acikken video stall arastirmasi (DXGI occlusion/change-driven capture — anydesk display-driver blackout kullaniyor; deep item)
  3. installer gercek install/upgrade/uninstall dongusu (service payload hazir: dist/windows/riflo-service.exe)
  4. windows audio kulak testi + Inno dongusu sonrasi dogfooding
- FAZ0-5 TAMAMLANDI: protokol ack, apple fixes, flutter theme/shell/video/input/parity, host lifecycle+windows host core, connect-race, audio+chat, settings+approval+shield+migration, tray/close/rename/installer, webui infaz — 55+ commit tek gecede

## Checkpoint 21 — installer PASS + eprintln hardening
- installer: gercek install->run->watchdog respawn->uninstall dongusu PASS (9fe42dd uninstall fix'i ile). uninstall artik service stop+taskkill yapiyor. artifact PC'de: riflo-setup-0.1.0.exe 14.8MB
- eprintln hardening push'lu 028b1ab — 16 site non-panicking, workspace 171 test
- MIGRATION NUANSI: test pc'nin flutter identity'si migration logic'ten ONCE olusmustu — hic migrate olmadi (20214ba5 != legacy afe70ae7). dogru davranis (mevcut identity ezilmez) ama test pc artifact case. gercek kullanicilar winapp->flutter direkt upgrade'de dogru migrate olur. pc'de continuity istenirse: RifloFlutter identity.key+trusted.store sil -> migration tekrar ateslenir
- AKTIF: SA 9a830c9f shield stall, SA f7f092c8 windows custom titlebar+window sizing

## Checkpoint 22 — shield stall NOT-A-BUG (kapandi)
- A/B kanit: shield OFF idle masaustunde de acquire=0 (timeout=238-240); shield ON animasyonla acquire 49-53/2sn, frames=1005/1005. occlusion bug'i YOK — dxgi update-driven, idle desktop frame uretmez, tasarim geregi
- capture loop saglikli: shield altinda polling devam ediyor, input/click storm'da 27fps wire
- iyilestirme notu (dusuk pri): stats'ta 'capture no-update' durumunu ayri gostermek; flutter watchdog zaten keyframe istegiyle self-correct ediyor

## Checkpoint 23 — windows ui fidelity + l10n platform-awareness
- PUSH'LU: 2ea0b65 frameless custom caption (8/8 pc behavior kanitli: drag/resize/min-1120x720/maximize/dblclick/tray), 074bff9 windows'ta "Bu Bilgisayar" override'lari (12 key, tr suffix harmony, test hook'lu)
- kullanicinin powershell konsolu test sirasinda minimize olmustu — restore edildi (elevated task ile)
- snap-layout flyout descoped (transparent child window teknik notu win32_window.cpp:520-525'te)
- bilinen minik polish: restore sonrasi close hover state takili kalabiliyor (visual-only)
- AKTIF: SA dcec7990 son master pc deploy + gorsel dogrulama — sonrasinda dogfooding hazir

## Checkpoint 24 — wave2 ux overhaul push'lu (ce39fd2)
- status modeli + parity spec implemente: macos native (dc9ae63), apple l10n fix (26b2f46), flutter shell (ce39fd2)
- flutter tarafi ilk kez windows compile dogrulamasi bekliyor: tray_icon.cpp/resource.h/cfg(windows) rust mic+terminate-all
- ios sifir-degisiklik (shared riflokit mirasi) — dogru sonuc, TR+EN screenshot kanitli
- sonraki: pc compile+visual verify (SA a05c44a8), macos release rebuild, dogfooding

## Checkpoint 25 — wave2 pc compile+visual verify TAM PASS
- ce39fd2 pc'de derlendi: tray cpp/rc/ico + cfg(windows) rust (terminate-all, wasapi mic) ilk kez compile — hata yok
- gorsel: library dedupe/filter-hover/glass-circle, sidebar capsule+ikon ayrimi, caption tonal #0D0D0D, this-device hero windows glyph, tray menu TAM TURKCE + state icon, settings dropdown tonal — hepsi PASS
- bulunan kusurlar: (1) offline trusted cihaz platform ikonu generic — trust.rs'de platform alani persist edilmiyor (core data-model gap, backlog); (2)+(3) yalan yesil dot'lar — SA 386dd34b fix'te; (4) auto-hide jump-click race — kozmetik, not edildi
- macos release rebuild tamam (dist/Riflo.app taze) — notarization yine credential bekliyor (kullanici aksiyonu)

## Checkpoint 26 — wave2 KAPANDI, davranis kaniti tam
- offline cihaza connect: compact capsule amber pulse, full chrome YOK, yesil YOK (pixel-count kanitli); reconnect "Deneme N/4" amber; terminal failure kirmizi dot + "Tekrar dene" — status modeli canlida dogru
- ARASTIRMA BORCU: terminal failure sonrasi kendiliginden yeni reconnect zinciri gozlemlendi (close gecikmesi) — reconnect state machine'de failure terminalitesi supheli, sonraki oturumda incelenmeli
- backlog: trust kaydinda platform alani persist edilmiyor (offline cihaz ikonlari generic) — core data-model isi, tum platformlari etkiler
- pc'de guncel a92b324 calisiyor, dogfooding hazir

## Checkpoint 27 — dogfooding arastirmasi + fix wave-1 dispatch
- 4 paralel arastirma tamamlandi (hepsi kod-kanitli):
  1. monitor switching: client'lar temiz, wire testli — kok macos host span->single rebuild (try? yutma, kilitsiz, logsuz). protokolde ack yok
  2. fullscreen: windows'ta gercek fullscreen HIC yok (1280x800 default = 1080p video ekranin %44'u); zoom/pan/%100 hicbir platformda yok; ios pinch view-scale (cursor ayrismasi); macos ctrl+cmd+f input pipeline'da yutuluyor; renk tutarsizligi bt601 vs bt709
  3. apple l10n: 25 hardcoded TR + 21 reaktivite ihlali; ios'ta dil secimi current head'de VAR (kullanici eski build test etmis); permission string'ler tr
  4. shell: radar bos-liste kosuluna bagli (min-sure yok, 100-300ms flash); iki platform farkli radar; flutter hover delikli + material kalintilari + flat-vs-gradient; settings'te Unut ONAYSIZ (veri kaybi)
- wave-1 4 paralel implementer dispatch: flutter session (fullscreen+viewport+bt709), flutter shell (radar+hover+material+onay), macos host monitor fix (canli 2-ekran validasyonu), apple l10n hotfix
- wave-2 sirada: apple viewport/zoom (metalrenderer paylasimli, wave-1 ile cakismasin diye), mac-tarafi radar/polish

## Checkpoint 28 — gun sonu durumu (wave-1 kismen push'lu)
- PUSH'LU: a95a516 macos monitor fix (canli kanitli), 3918d1e flutter shell quality (252/252), 4919e52 apple l10n hotfix, hostservice unknown-device l10n
- UÇAKTA (agac yazili, commit'siz, agent'lar calisiyor):
  - SA 9d97e9e9 flutter session: fullscreen win32 + viewport model (fit/100/zoom/pan) + bt709 + session input letterbox fix — en buyuk is
  - SA 7ef5fd79 apple viewport: metalrenderer crop-zoom + ios cursor desync + pan
  - SA e9c73a03 apple radar/library polish
- DIKKAT: bu uc isin calismasi working tree'de — session kapanirsa dosyalar diskte kalir ama commit'sizdir; once commit'lenmeli
- YARIN: agent completion'larini commit'le, pc deploy + gorsel dogrulama, sonra F4 kalanlari (mac content-transition, permission strings)

## Checkpoint 29 — wave-1+2 TAMAMLANDI (agac temiz, hepsi push'lu)
- c7d28ea flutter session: gercek borderless fullscreen (f11/ctrl+alt+enter), canonical viewport (fit/100/stretch+zoom/pan), bt709, letterbox click-leak fix, 254/254
- 6976d61 apple viewport: metal crop-zoom (uiview hack olu), ios cursor desync fix, pan jestleri, macos viewport menu+trackpad pinch, riflomedia 24/24
- a6b808f apple radar gate + library polish
- YARIN KALAN: (1) pc deploy + windows fullscreen/bt709/runner compile dogrulamasi — KRITIK, c++ hic derlenmedi; (2) macos release rebuild (dist icin); (3) ios fiziksel cihaz dogrulamasi; (4) kucuk borclar: permission strings, monitor 0ms-race (ffi registration), ayri-oturum-penceresi karari
