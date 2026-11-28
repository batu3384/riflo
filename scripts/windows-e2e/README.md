# Windows e2e test altyapısı

Flutter Windows uygulamasının gerçek PC doğrulama zinciri. Legacy winapp/webui
CDP sürücüleri (cdp-*.js, pc-motion-test.sh) FAZ5 ile silindi — flutter'da
WebView2/DOM yok; UI otomasyon kanalı flutter vm-service semantics'tir
(`ext.flutter.accessibility.getSemanticsTree` + koordinat click).

## Bileşenler

- `deploy.sh` — HEAD tar archive + bu script'in sahip olduğu yolların
  working-tree overlay'i → PC'de temiz extract → `flutter build windows` →
  release/debug bundle `C:\Users\batuhan\riflo-flutter`'a robocopy →
  interactive scheduled task ile riflo.exe başlat. GUI session şart:
  SSH'den direkt başlatma invisible-session tuzağına düşer (bkz AGENTS.md).
- `pc-deploy.ps1` — deploy.sh'in PC tarafı (extract, build, robocopy, task).
  Tek başına çalıştırılmaz; deploy.sh scp ile gönderip invoke eder.
- `harness-restart.sh` — Mac harness'ı kalıcı kimlikle temiz restart eder
  (RIFLO_IDENTITY_FILE + RIFLO_TRUST_FILE — restart'ta peer id korunur,
  reconnect testleri bunu gerektirir).

## Önkoşullar

1. Test PC: ssh erişimi (`~/.ssh/riflo-pc-test`, host deploy.sh içinde
   `RIFLO_PC_HOST` ile override edilebilir), flutter toolchain
   `C:\flutter-extract\flutter` altında.
2. Harness Mac'te canlı: `./scripts/windows-e2e/harness-restart.sh`
   (PIN `/tmp/riflo-test-pin`'de).

## Çalıştırma

```
./scripts/windows-e2e/deploy.sh           # release (default)
./scripts/windows-e2e/deploy.sh debug
```

Doğrulama: harness `--connect` modu PC'deki flutter host'a client olarak
bağlanır; frame/ses/input/pano sayaçları harness stdout'unda ve PC tarafında
harness input log'unda okunur. Flutter UI otomasyonu vm-service üzerinden
yapılır (cdp yok) — UI testlerinin çoğu `apps/flutter/riflo_ui/test/` altında
host'ta koşan widget/unit testleridir (flutter test).

## Bilinen sınırlar

- PC ip'si varsayılanı ev ağıdır (192.168.1.146) — env ile parametrik.
- Deploy baseline'ı HEAD'dir: rust/, lib/, crates/ altındaki COMMITLENMEMİŞ
  değişiklikler bilinçli deploy edilmez (multi-agent repo kuralı).
- Öldürülen harness ~2dk online görünebilir (Bonjour TTL).
