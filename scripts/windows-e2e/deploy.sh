#!/bin/bash
# windows test pc'sine build+deploy+restart — cross-compile xwin ile.
# kullanim: ./scripts/windows-e2e/deploy.sh
# onkosul: ssh key ~/.ssh/riflo-pc-test, pc'de winrun.ps1 (scheduled task launcher)
set -e
cd "$(dirname "$0")/../.."
cargo xwin build --release -p riflo-winapp --bin riflo --target x86_64-pc-windows-msvc 2>&1 | grep -E "^error|Finished" | tail -1
# zombi webview2 süreçleri parent ölümünden sonra hayatta kalıp user-data-dir'i
# kilitli tutuyor — yeni instance CDP debug portunu açamıyor (9222 listening
# gelmiyor ya da kısa süre sonra kapanıyor). ikisi de öldürülmeli.
ssh -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146 "taskkill /F /IM riflo.exe 2>nul & taskkill /F /IM msedgewebview2.exe 2>nul & schtasks /End /TN riflo-test 2>nul" >/dev/null 2>&1 || true
sleep 2
scp -i ~/.ssh/riflo-pc-test target/x86_64-pc-windows-msvc/release/riflo.exe batuhan@192.168.1.146:riflo.exe >/dev/null
ssh -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146 "powershell -NoProfile -ExecutionPolicy Bypass -File C:\\Users\\batuhan\\winrun.ps1" 2>&1 | tail -1
echo "deployed — smoke icin: ssh -N -L 9222:localhost:9222 -i ~/.ssh/riflo-pc-test batuhan@192.168.1.146 & node scripts/windows-e2e/cdp-smoke.js"
