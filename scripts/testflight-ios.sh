#!/bin/bash
# Riflo iOS → TestFlight. Release arşivi alır, App Store imzasıyla dışa aktarır.
# Kullanım:
#   scripts/testflight-ios.sh          # yalnızca .ipa üretir (dist/ios/Riflo.ipa)
#   scripts/testflight-ios.sh upload   # App Store Connect'e yükler (TestFlight)
# Önkoşul: App Store Connect'te com.batuhanyuksel.riflo kimlikli uygulama kaydı,
# Xcode › Settings › Accounts'ta takım 7YVWLQPCG4 oturumu.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$REPO_ROOT/apps/apple/RifloIOSApp"
OUT="$REPO_ROOT/dist/ios"
ARCHIVE="$OUT/Riflo.xcarchive"
DESTINATION="${1:-export}"
[ "$DESTINATION" = "upload" ] || DESTINATION="export"

# her yükleme benzersiz build numarası ister: zaman damgası
BUILD_NUMBER="${RIFLO_BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"

mkdir -p "$OUT"
cd "$PROJECT_DIR"
command -v xcodegen >/dev/null && xcodegen generate -q

xcodebuild -project RifloIOSApp.xcodeproj -scheme RifloIOSApp -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
    -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$BUILD_NUMBER" archive

cat > "$OUT/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>app-store-connect</string>
    <key>destination</key><string>$DESTINATION</string>
    <key>teamID</key><string>7YVWLQPCG4</string>
    <key>signingStyle</key><string>automatic</string>
    <key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST

xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT" \
    -exportOptionsPlist "$OUT/export.plist" -allowProvisioningUpdates

echo "OK: build $BUILD_NUMBER ($DESTINATION) → $OUT"
