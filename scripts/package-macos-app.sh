#!/bin/bash
# RifloMac.app bundle üretimi — SwiftPM executable, Rust FFI statik linkli.
# Kullanım: scripts/package-macos-app.sh [release|debug]  (varsayılan release)
# Çıktı: dist/RifloMac.app — ad-hoc imzalı (yerel kullanım; dağıtım için Developer ID + notarization gerekir)
set -euo pipefail

PROFILE="${1:-release}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$REPO_ROOT/dist/RifloMac.app"
BINARY_NAME="RifloMac"

cd "$REPO_ROOT"

# C/asm object'lerin macOS deployment target'i host SDK'ya değil uygulama hedefine sabitlenir.
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-26.0}"

# 1) Rust FFI staticlib
if [ "$PROFILE" = "release" ]; then
    cargo build --release -p riflo-ffi
    RUST_PROFILE_DIR="release"
else
    cargo build -p riflo-ffi
    RUST_PROFILE_DIR="debug"
fi

# 2) Swift executable — RIFLO_RUST_PROFILE doğru staticlib arama yolunu seçer
SWIFT_BUILD_FLAG=$([ "$PROFILE" = "release" ] && echo "-c release" || echo "")
cd apps/apple/RifloMac
RIFLO_RUST_PROFILE="$RUST_PROFILE_DIR" swift build $SWIFT_BUILD_FLAG
cd "$REPO_ROOT"

BIN_PATH=$(cd apps/apple/RifloMac && RIFLO_RUST_PROFILE="$RUST_PROFILE_DIR" swift build $SWIFT_BUILD_FLAG --show-bin-path)
BINARY="$BIN_PATH/$BINARY_NAME"
[ -f "$BINARY" ] || { echo "binary yok: $BINARY"; exit 1; }

# 3) .app iskeleti — hedef sadece kendi ürettiğimiz bundle
if [ -d "$APP_DIR" ]; then
    rm -rf "$APP_DIR/Contents"
fi
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BINARY" "$APP_DIR/Contents/MacOS/$BINARY_NAME"

# 4) static-link doğrulaması — dylib referansı kalmamalı
if otool -L "$APP_DIR/Contents/MacOS/$BINARY_NAME" | grep -q riflo_ffi; then
    echo "hata: binary hâlâ dinamik riflo_ffi referansı taşıyor" >&2
    exit 1
fi

# 5) Info.plist
cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>tr</string>
    <key>CFBundleDisplayName</key><string>Riflo</string>
    <key>CFBundleExecutable</key><string>RifloMac</string>
    <key>CFBundleIdentifier</key><string>dev.riflo.mac</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Riflo</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSLocalNetworkUsageDescription</key><string>Riflo, aynı ağdaki cihazlarınızı bulmak ve onlarla bağlantı kurmak için yerel ağı kullanır.</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
    <key>NSBonjourServices</key>
    <array>
        <string>_riflo._udp</string>
    </array>
</dict>
</plist>
PLIST

# 6) ad-hoc imza — Apple Silicon'da zorunlu; dağıtım için Developer ID gerekir
codesign --force --deep --sign - "$APP_DIR"

echo "OK: $APP_DIR"
echo "riflo_ffi statik linkli"
