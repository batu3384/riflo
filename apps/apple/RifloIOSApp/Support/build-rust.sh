#!/bin/bash
# riflo-ffi static library — iOS hedefleri için cargo derlemesi.
# Xcode build phase'den çağrılır; çıktı ${DERIVED_FILE_DIR}/rustlibs altında.
set -euo pipefail

# Xcode arayüzü betikleri kısıtlı PATH ile çalıştırır (yalnızca /usr/bin:/bin...);
# rustup/Homebrew kurulumlarındaki cargo bu yüzden bulunamıyordu.
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
if ! command -v cargo >/dev/null 2>&1; then
    echo "error: cargo bulunamadı. Rust'ı https://rustup.rs ile kurun." >&2
    exit 1
fi

REPO_ROOT="${PROJECT_DIR}/../../.."
OUT_DIR="${DERIVED_FILE_DIR}/rustlibs"
mkdir -p "$OUT_DIR"

# hedef seçimi: EFFECTIVE_PLATFORM_NAME SDKROOT'tan güvenilir — -iphonesimulator veya -iphoneos
# Apple Silicon'da simulator arm64'tür; x86_64 ios sim bu makinede gereksiz
if [[ "${EFFECTIVE_PLATFORM_NAME:-}" == *"simulator"* ]] || [[ "${SDKROOT}" == *"simulator"* ]]; then
    TARGETS=("aarch64-apple-ios-sim")
else
    TARGETS=("aarch64-apple-ios")
fi

cd "$REPO_ROOT"
for target in "${TARGETS[@]}"; do
    cargo build --release -p riflo-ffi --target "$target"
    cp "target/${target}/release/libriflo_ffi.a" "$OUT_DIR/libriflo_ffi-${target}.a"
done

# aktif hedef için ana isim — tek hedefli build'de doğrudan kullanılır
cp "$OUT_DIR/libriflo_ffi-${TARGETS[0]}.a" "$OUT_DIR/libriflo_ffi.a"
echo "rustlibs hazır: $OUT_DIR"
