# Windows e2e test altyapısı

macOS tarafındaki XCUITest'in Windows karşılığı — kanıtlar ephemeral değil, repo'da.

## Bileşenler

- `deploy.sh` — xwin cross-build + scp + scheduled-task restart (GUI session'da başlatır;
  SSH'den direkt başlatma invisible-session tuzağına düşer, bak AGENTS.md)
- `cdp-smoke.js` — WebView2 CDP üzerinden smoke: cihaz render, connect, video decode
  sürekliliği, toolbar auto-hide, stats, dil değişimi. Exit code 0/1 — CI'da gate olabilir.

## Önkoşullar

1. Test PC: `RIFLO_CDP=1` env ile başlayan riflo.exe (winrun.ps1 bunu ayarlıyor)
2. Harness Mac'te canlı: `RIFLO_IDENTITY_MEMORY=1 .build/debug/RifloE2EHarness --advertise`
   (PIN `/tmp/riflo-test-pin`'de; peer id değişirse yeniden pair gerekir)
3. ssh tunnel: `ssh -N -L 9222:localhost:9222 -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146 &`

## Çalıştırma

```
./scripts/windows-e2e/deploy.sh
node scripts/windows-e2e/cdp-smoke.js        # varsayılan peer prefix 99d5048f
node scripts/windows-e2e/cdp-smoke.js ab12cd # farklı harness peer'ı
```

## Bilinen sınırlar

- PC ip'si hardcoded (192.168.1.146) — ev ağı; parametrikleştirilebilir
- Input testleri (UIA Invoke) henüz script'e taşınmadı — `/tmp` artefaktlarında
- Mac harness restart edilirse peer id değişir (RIFLO_IDENTITY_MEMORY kimliği persist ETMEZ —
  her restart yeni kimlik). Yeniden pair gerekir; pair otomasyonu henüz script'te yok.
  Karttaki eski kayıtlar "unut" ile temizlenmeli. Öldürülen harness ~2dk online görünebilir
  (Bonjour TTL) — dinamik peer seçimi bazen ölü harness'ı yakalayabilir
