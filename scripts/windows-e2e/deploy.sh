#!/bin/bash
# Flutter Windows test PC deploy — mac'te cross-build YOK.
# Akis: HEAD tar archive + yalnizca bu script'in sahip oldugu windows/script
# yollarinin working-tree overlay'i -> PC'de temiz extract -> flutter build
# windows -> release/debug bundle'in tamami C:\Users\batuhan\riflo-flutter'a
# robocopy -> interactive scheduled task ile riflo.exe baslat.
# Multi-agent repo kurali: rust/, lib/, crates/ icin COMMITLENMEMIS degisiklikler
# kasitli deploy edilmez; onlari ancak HEAD'e girdikten sonra alirsiniz.
# kullanim: ./scripts/windows-e2e/deploy.sh [release|debug]
set -euo pipefail
cd "$(dirname "$0")/../.."

MODE="${1:-release}"
case "$MODE" in
  release|debug) ;;
  *) echo "kullanim: $0 [release|debug]" >&2; exit 2 ;;
esac
CONFIG=$([[ "$MODE" == "release" ]] && echo Release || echo Debug)

PC_HOST="${RIFLO_PC_HOST:-192.168.1.146}"
PC_USER="${RIFLO_PC_USER:-batuhan}"
PC_KEY="${RIFLO_PC_KEY:-$HOME/.ssh/riflo-pc-test}"
PC="$PC_USER@$PC_HOST"
SSH=(ssh -i "$PC_KEY" "$PC")
SCP=(scp -i "$PC_KEY")

TMPDIR_LOCAL=$(mktemp -d /tmp/riflo-win-deploy.XXXXXX)
trap 'rm -rf "$TMPDIR_LOCAL"' EXIT
ARCHIVE="$TMPDIR_LOCAL/riflo-flutter-src.tar"
MANIFEST="$TMPDIR_LOCAL/owned-files.list"
STAGE="$TMPDIR_LOCAL/src"
mkdir -p "$STAGE"

# Baseline mutlaka HEAD: parallel agent'larin dirty rust/lib/crates working-tree
# degisiklikleri deploy'a sizmasin. Sahip olunan yollar sonra working-tree'den
# overlay edilir; boylece bu task'in commit'siz dogrulama degisiklikleri yine
# PC'ye gider. --no-xattrs sart — yoksa Windows tar AppleDouble ._* uretir.
git archive HEAD | tar -xf - -C "$STAGE"
rm -rf "$STAGE/apps/flutter/riflo_ui/windows" \
  "$STAGE/scripts/windows-e2e" \
  "$STAGE/scripts/windows-installer.iss"
git ls-files -z --cached --others --exclude-standard -- \
  apps/flutter/riflo_ui/windows \
  scripts/windows-e2e \
  scripts/windows-installer.iss > "$MANIFEST"
COPYFILE_DISABLE=1 tar --no-xattrs --null -T "$MANIFEST" -cf - | tar -xf - -C "$STAGE"
(cd "$STAGE" && COPYFILE_DISABLE=1 tar --no-xattrs -cf "$ARCHIVE" .)
sha256=$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')
echo "source archive: $(du -h "$ARCHIVE" | awk '{print $1}') sha256=$sha256"

"${SCP[@]}" "$ARCHIVE" "$PC:riflo-flutter-src.tar" >/dev/null
"${SCP[@]}" scripts/windows-e2e/pc-deploy.ps1 "$PC:riflo-flutter-deploy.ps1" >/dev/null
"${SSH[@]}" "powershell -NoProfile -ExecutionPolicy Bypass -File C:\\Users\\batuhan\\riflo-flutter-deploy.ps1 -Configuration $CONFIG"
