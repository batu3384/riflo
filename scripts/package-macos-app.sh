#!/bin/bash
# RifloMac.app bundle üretimi — SwiftPM executable + libriflo_ffi.dylib gömülü.
# Kullanım: scripts/package-macos-app.sh [release|debug]  (varsayılan release)
# Çıktı: dist/RifloMac.app — ad-hoc imzalı (yerel kullanım; dağıtım için Developer ID + notarization gerekir)
set -euo pipefail

PROFILE="${1:-release}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$REPO_ROOT/dist/RifloMac.app"
BINARY_NAME="RifloMac"

cd "$REPO_ROOT"

# 1) Rust FFI dylib
if [ "$PROFILE" = "release" ]; then
    cargo build --release -p riflo-ffi
    RUST_PROFILE_DIR="release"
else
    cargo build -p riflo-ffi
    RUST_PROFILE_DIR="debug"
fi

# 2) Swift executable
SWIFT_BUILD_FLAG=$([ "$PROFILE" = "release" ] && echo "-c release" || echo "")
cd apps/apple/RifloMac
swift build $SWIFT_BUILD_FLAG
cd "$REPO_ROOT"

BIN_PATH=$(cd apps/apple/RifloMac && swift build $SWIFT_BUILD_FLAG --show-bin-path)
BINARY="$BIN_PATH/$BINARY_NAME"
[ -f "$BINARY" ] || { echo "binary yok: $BINARY"; exit 1; }

# 3) .app iskeleti — hedef sadece kendi ürettiğimiz bundle
if [ -d "$APP_DIR" ]; then
    rm -rf "$APP_DIR/Contents"
fi
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Frameworks" "$APP_DIR/Contents/Resources"
cp "$BINARY" "$APP_DIR/Contents/MacOS/$BINARY_NAME"
cp "target/$RUST_PROFILE_DIR/libriflo_ffi.dylib" "$APP_DIR/Contents/Frameworks/"

# 4) dylib referansını bundle-içi path'e çevir
install_name_tool -id "@rpath/libriflo_ffi.dylib" "$APP_DIR/Contents/Frameworks/libriflo_ffi.dylib"
EXISTING_REF=$(otool -L "$APP_DIR/Contents/MacOS/$BINARY_NAME" | grep riflo_ffi | awk '{print $1}' | head -1)
if [ -n "$EXISTING_REF" ]; then
    install_name_tool -change "$EXISTING_REF" "@rpath/libriflo_ffi.dylib" "$APP_DIR/Contents/MacOS/$BINARY_NAME"
fi
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_DIR/Contents/MacOS/$BINARY_NAME" 2>/dev/null || true

# 5) Info.plist
cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>RifloMac</string>
    <key>CFBundleIdentifier</key><string>dev.riflo.mac</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Riflo</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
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
otool -L "$APP_DIR/Contents/MacOS/$BINARY_NAME" | grep riflo_ffi
