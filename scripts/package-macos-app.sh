#!/bin/bash
# Riflo.app (macOS) bundle üretimi — SwiftPM executable, Rust FFI statik linkli.
# Kullanım: scripts/package-macos-app.sh [release|debug]  (varsayılan release)
# Çıktı: dist/Riflo.app — Developer ID varsa onunla, yoksa ad-hoc imzalı (dağıtım için ayrıca notarization gerekir)
set -euo pipefail

PROFILE="${1:-release}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$REPO_ROOT/dist/Riflo.app"
BINARY_NAME="Riflo"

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

# 4b) uygulama ikonu — depo kökündeki icon.jpeg'den .icns
if [ -f "$REPO_ROOT/icon.jpeg" ]; then
    ICONSET="$(mktemp -d)/Riflo.iconset"
    mkdir -p "$ICONSET"
    for size in 16 32 128 256 512; do
        sips -s format png -z $size $size "$REPO_ROOT/icon.jpeg" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
        sips -s format png -z $((size * 2)) $((size * 2)) "$REPO_ROOT/icon.jpeg" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$APP_DIR/Contents/Resources/Riflo.icns"
fi

# 5) Info.plist
cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>tr</string>
    <key>CFBundleDisplayName</key><string>Riflo</string>
    <key>CFBundleExecutable</key><string>Riflo</string>
    <key>CFBundleIdentifier</key><string>com.batuhanyuksel.riflo.mac</string>
    <key>CFBundleIconFile</key><string>Riflo</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Riflo</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSLocalNetworkUsageDescription</key><string>Riflo, aynı ağdaki cihazlarınızı bulmak ve onlarla bağlantı kurmak için yerel ağı kullanır.</string>
    <key>NSMicrophoneUsageDescription</key><string>Karşı bilgisayarın hoparlöründen konuşmak için mikrofon kullanılır.</string>
    <key>NSScreenCaptureUsageDescription</key><string>Uzak masaüstü paylaşımı için bu Mac'in ekranı yayınlanır.</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
    <key>NSBonjourServices</key>
    <array>
        <string>_riflo._udp</string>
    </array>
</dict>
</plist>
PLIST

# 5b) InfoPlist.strings — sistem izin diyalogları SİSTEM locale'ini takip eder
# (uygulama içi dil tercihi değil). Info.plist'teki ham Türkçe değerler geliştirme
# dili (CFBundleDevelopmentRegion=tr) fallback'idir; tr.lproj bunlarla birebir aynı
# tutulmalı. eşleşmeyen dillerde (de, fr...) fallback tr'ye düşer — bilinçli karar:
# authored dil Türkçe, in-app L10n fallback'i de Türkçe.
mkdir -p "$APP_DIR/Contents/Resources/tr.lproj" "$APP_DIR/Contents/Resources/en.lproj"

cat > "$APP_DIR/Contents/Resources/tr.lproj/InfoPlist.strings" <<'STRINGS'
"NSLocalNetworkUsageDescription" = "Riflo, aynı ağdaki cihazlarınızı bulmak ve onlarla bağlantı kurmak için yerel ağı kullanır.";
"NSMicrophoneUsageDescription" = "Karşı bilgisayarın hoparlöründen konuşmak için mikrofon kullanılır.";
"NSScreenCaptureUsageDescription" = "Uzak masaüstü paylaşımı için bu Mac'in ekranı yayınlanır.";
STRINGS

cat > "$APP_DIR/Contents/Resources/en.lproj/InfoPlist.strings" <<'STRINGS'
"NSLocalNetworkUsageDescription" = "Riflo uses the local network to find and connect to your devices.";
"NSMicrophoneUsageDescription" = "Riflo uses the microphone to talk through the remote computer's speakers.";
"NSScreenCaptureUsageDescription" = "Riflo shares this Mac's screen for remote desktop access.";
STRINGS

# 6) imza — Developer ID varsa onunla: kimlik sabit kalır, anahtar zinciri ve
# Ekran Kaydı / Erişilebilirlik izinleri her build'de yeniden sorulmaz.
# Yoksa ad-hoc (Apple Silicon'da zorunlu en düşük imza).
SIGN_IDENTITY="${RIFLO_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
if [ -n "$SIGN_IDENTITY" ]; then
    codesign --force --deep --options runtime --timestamp=none --sign "$SIGN_IDENTITY" "$APP_DIR"
    echo "imza: $SIGN_IDENTITY"
else
    codesign --force --deep --sign - "$APP_DIR"
    echo "imza: ad-hoc"
fi

echo "OK: $APP_DIR"
echo "riflo_ffi statik linkli"
