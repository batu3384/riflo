#!/bin/bash
# Riflo macOS release pipeline — build → bundle → Developer ID imza → notarization → DMG.
#
# Kullanım:
#   scripts/macos-release.sh                  # tam release (notarization dahil)
#   scripts/macos-release.sh --no-notarize    # imzalı app + dmg üretir, Apple'a göndermez (yerel doğrulama)
#
# Gerekli ortam:
#   İmza:   CODESIGN_IDENTITY — yoksa keychain'deki ilk "Developer ID Application" otomatik seçilir.
#   Notary (öncelik sırasıyla):
#     1) APPLE_API_KEY (.p8 dosya yolu) + APPLE_API_KEY_ID + APPLE_API_ISSUER  — App Store Connect API key
#     2) APPLE_ID + AC_PASSWORD (veya APPLE_APP_SPECIFIC_PASSWORD) [+ APPLE_TEAM_ID]
#        → keychain profili otomatik kurulur/güncellenir, sonra profil kullanılır
#     3) elle tek seferlik kurulmuş keychain profili: RIFLO_NOTARY_PROFILE (varsayılan "riflo-notary")
#        kurulum: xcrun notarytool store-credentials riflo-notary --team-id 7YVWLQPCG4
#
# Sürüm:  RIFLO_VERSION (varsayılan 0.1.0), RIFLO_BUILD_NUMBER (varsayılan timestamp)
# Çıktı:  dist/Riflo.app (imzalı+staple'lı), dist/Riflo-<version>.dmg (imzalı+notarize+staple'lı)
#
# Akış iki aşamalı notarize eder: önce .app ziplenir → ticket app'e staple'lanır (offline Gatekeeper),
# sonra staple'lı app'ten DMG üretilir → DMG de notarize+staple'lanır (indirilen imajın kendisi de temiz).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

APP_DIR="$REPO_ROOT/dist/Riflo.app"
BINARY_NAME="Riflo"
TEAM_ID_DEFAULT="7YVWLQPCG4"
NOTARIZE=1

for arg in "$@"; do
    case "$arg" in
        --no-notarize) NOTARIZE=0 ;;
        *) echo "bilinmeyen argüman: $arg (tek desteklenen: --no-notarize)" >&2; exit 2 ;;
    esac
done

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
fail() { echo "HATA: $*" >&2; exit 1; }

# --- geçici dosyalar / temizlik ----------------------------------------------
WORK="$(mktemp -d)"
MNT=""
cleanup() {
    [ -n "$MNT" ] && hdiutil detach "$MNT" -force >/dev/null 2>&1 || true
    rm -rf "$WORK"
}
trap cleanup EXIT

# --- 0) önkoşullar -------------------------------------------------------------
step "0/8 önkoşullar"
for tool in cargo swift codesign xcrun hdiutil ditto sips iconutil python3; do
    command -v "$tool" >/dev/null || fail "$tool yok — Xcode + CLT + rust toolchain gerekli"
done
[ -f /opt/homebrew/lib/libx264.a ] || echo "uyarı: /opt/homebrew/lib/libx264.a yok — brew install x264 olmadan h264 encoder build'i kırılır"

IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
if [ -z "$IDENTITY" ]; then
    fail "Developer ID Application sertifikası bulunamadı. Xcode › Settings › Accounts ile takım oturumu açıp sertifikayı üretin (developer.apple.com/account/resources) ya da CODESIGN_IDENTITY verin."
fi
echo "imza kimliği: $IDENTITY"

VERSION="${RIFLO_VERSION:-0.1.0}"
BUILD_NUMBER="${RIFLO_BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
echo "sürüm: $VERSION ($BUILD_NUMBER)"

# Notary kimlik doğrulamasını çöz — notarytool'a verilecek argüman dizisi
NOTARY_ARGS=()
NOTARY_PROFILE="${RIFLO_NOTARY_PROFILE:-riflo-notary}"
if [ "$NOTARIZE" = 1 ]; then
    if [ -n "${APPLE_API_KEY:-}" ] && [ -n "${APPLE_API_KEY_ID:-}" ]; then
        [ -f "$APPLE_API_KEY" ] || fail "APPLE_API_KEY dosyası yok: $APPLE_API_KEY"
        # issuer bireysel anahtarlarda gereksiz; takım anahtarında zorunlu — verildiyse ekle
        NOTARY_ARGS=(--key "$APPLE_API_KEY" --key-id "$APPLE_API_KEY_ID")
        [ -n "${APPLE_API_ISSUER:-}" ] && NOTARY_ARGS+=(--issuer "$APPLE_API_ISSUER")
        echo "notary: App Store Connect API key ($APPLE_API_KEY_ID)"
    elif [ -n "${APPLE_ID:-}" ] && [ -n "${AC_PASSWORD:-${APPLE_APP_SPECIFIC_PASSWORD:-}}" ]; then
        # app-specific şifreyi ps'e uzun süre maruz bırakmamak için tek seferde keychain profiline çevir
        PASS="${AC_PASSWORD:-${APPLE_APP_SPECIFIC_PASSWORD:-}}"
        TEAM="${APPLE_TEAM_ID:-$TEAM_ID_DEFAULT}"
        echo "notary: '$NOTARY_PROFILE' keychain profili APPLE_ID ile kuruluyor/güncelleniyor"
        xcrun notarytool store-credentials "$NOTARY_PROFILE" \
            --apple-id "$APPLE_ID" --password "$PASS" --team-id "$TEAM" \
            || fail "store-credentials reddetti — APPLE_ID/şifre/team-id yanlış olabilir"
        NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
    else
        # birincil yol: elle kurulmuş keychain profili (bkz. docs/RELEASE-MACOS.md)
        NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
        echo "notary: keychain profili '$NOTARY_PROFILE' (kurulu değilse submit adımı net hata verir)"
    fi
fi

# --- 1) build + bundle (mevcut paketleyici; buradaki imza geçici, yeniden imzalanacak) ---
step "1/8 build + bundle (package-macos-app.sh release)"
export RIFLO_SIGN_IDENTITY="$IDENTITY"   # paketleyicinin ara imzası da aynı kimlikle olsun
"$REPO_ROOT/scripts/package-macos-app.sh" release
[ -x "$APP_DIR/Contents/MacOS/$BINARY_NAME" ] || fail "bundle binary eksik"

# --- 2) Info.plist rafineleri (imzadan önce — imza mühürü sonra atılır) --------
step "2/8 Info.plist: sürüm"
# usage stringleri artık package-macos-app.sh'te tek kaynak (ham tr fallback +
# tr/en.lproj InfoPlist.strings) — burada yalnızca sürüm damgalanır.
# PlistBuddy Türkçe apostrofda ("Mac'in") sessiz parse error verip exit 0 dönüyor — plistlib kullanılır
PLIST="$APP_DIR/Contents/Info.plist" python3 - "$VERSION" "$BUILD_NUMBER" <<'PYEOF'
import os, plistlib, sys
path = os.environ["PLIST"]
with open(path, "rb") as f:
    p = plistlib.load(f)
p["CFBundleShortVersionString"] = sys.argv[1]
p["CFBundleVersion"] = sys.argv[2]
if "NSScreenCaptureUsageDescription" not in p:
    sys.exit("hata: NSScreenCaptureUsageDescription paketleyicide eksik — imza öncesi dur")
with open(path, "wb") as f:
    plistlib.dump(p, f)
PYEOF
echo "CFBundleShortVersionString=$VERSION CFBundleVersion=$BUILD_NUMBER"

# --- 3) release imzası: hardened runtime + secure timestamp, içten dışa --------
step "3/8 Developer ID imzası (hardened runtime, secure timestamp)"
# not: --timestamp=none OLMAMALI — notarization secure timestamp'siz imzayı reddeder.
# --deep kullanılmıyor: tek binary'li bundle, içten dışa imza doğru pratik.
codesign --force --options runtime --timestamp --sign "$IDENTITY" \
    "$APP_DIR/Contents/MacOS/$BINARY_NAME"
codesign --force --options runtime --timestamp --sign "$IDENTITY" \
    "$APP_DIR"
codesign --verify --deep --strict --verbose=2 "$APP_DIR" 2>&1 | sed 's/^/  /'
# hardened runtime flag'i gerçekten gömüldü mü + zincir doğru mu
# (grep -q erken çıkıp codesign'i SIGPIPE'la öldürmesin diye önce değişkene — pipefail tuzağı)
SIGINFO="$(codesign -dv "$APP_DIR" 2>&1)"
echo "$SIGINFO" | grep -q "flags=0x10000(runtime)" || fail "hardened runtime flag gömülmedi"
echo "$SIGINFO" | grep -q "^Timestamp=" || fail "secure timestamp eksik — notarization reddeder"
echo "$SIGINFO" | grep -q "TeamIdentifier=7YVWLQPCG4" \
    || echo "uyarı: TeamIdentifier 7YVWLQPCG4 değil — yanlış sertifikaya işaret ediyor olabilir"
echo "imza tamam (notarize öncesi spctl 'Unnotarized Developer ID' der — beklenen durum)"

# --- 4) .app notarization (zip) + staple ---------------------------------------
submit_and_wait() { # $1: artifact — çıktı: stdout'a submission json yolu
    local artifact="$1" json="$WORK/notary-$(basename "$artifact").json"
    echo "gönderiliyor: $(basename "$artifact")"
    if ! xcrun notarytool submit "$artifact" "${NOTARY_ARGS[@]}" --wait --output-format json >"$json" 2>"$json.err"; then
        cat "$json.err" >&2
        fail "notarytool submit çalışamadı (kimlik/ağ?). Kimlik profili kurulumu: docs/RELEASE-MACOS.md"
    fi
    local status sid
    # --wait çıktısı tek json dökümanı olmayabiliyor (ilerleme satırları) — regex ile toleranslı parse
    status=$(python3 - "$json" <<'PYEOF'
import re, sys
text = open(sys.argv[1]).read()
m = re.findall(r'"status"\s*:\s*"([^"]+)"', text)
print(m[-1] if m else "")
PYEOF
)
    sid=$(python3 - "$json" <<'PYEOF'
import re, sys
text = open(sys.argv[1]).read()
m = re.search(r'"id"\s*:\s*"([^"]+)"', text)
print(m.group(1) if m else "")
PYEOF
)
    if [ "$status" != "Accepted" ]; then
        echo "notarization durumu: '$status' (submission $sid) — detay log çekiliyor:" >&2
        xcrun notarytool log "$sid" "${NOTARY_ARGS[@]}" 2>/dev/null | head -40 >&2 || true
        fail "notarization reddedildi — yukarıdaki log'daki issue'ları giderin"
    fi
    echo "notarize edildi ($sid)"
}

if [ "$NOTARIZE" = 1 ]; then
    step "4/8 .app notarization"
    ZIP="$WORK/Riflo-app.zip"
    # ditto şart: zip(1) imza kaynaklarını/boş dizinleri bozabilir
    ditto -c -k --keepParent "$APP_DIR" "$ZIP"
    submit_and_wait "$ZIP"
    xcrun stapler staple "$APP_DIR"
    xcrun stapler validate "$APP_DIR" 2>&1 | sed 's/^/  /'
else
    step "4/8 .app notarization — ATLANDI (--no-notarize)"
fi

# --- 5) DMG üretimi (sürükle-bırak yerleşimli) -----------------------------------
step "5/8 DMG üretimi"
DMG="$REPO_ROOT/dist/Riflo-$VERSION.dmg"
rm -f "$DMG"
STAGING="$WORK/dmg-staging"
mkdir -p "$STAGING"
cp -R "$APP_DIR" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

RW="$WORK/riflo-rw.dmg"
hdiutil create -volname "Riflo" -srcfolder "$STAGING" -fs HFS+ -format UDRW -ov "$RW" >/dev/null
# Özel mountpoint kullanılmamalı: Finder yalnızca /Volumes altındaki diski ismiyle çözebiliyor
# (hata -1728). Mount noktası attach çıktısından okunur (3. kolon ve sonrası — boşluklu olabilir).
ATTACH_OUT="$(hdiutil attach -readwrite -noverify "$RW" 2>/dev/null)"
# ilk /dev satırı GUID_partition_scheme olup mountpoint'sizdir — mountpoint'li (NF>=3) ilk satır alınır
MNT="$(echo "$ATTACH_OUT" | awk '/^\/dev\// && NF>=3 {for(i=3;i<=NF;i++) printf "%s%s",$i,(i<NF?OFS:""); exit}')"
[ -n "$MNT" ] && [ -d "$MNT" ] || fail "rw imaj mount edilemedi"
echo "rw imaj mount: $MNT"
COSMETIC_OK=1
if [ "$MNT" != "/Volumes/Riflo" ]; then
    # açık bir "Riflo" imajı çakışması var — kozmetik yanlış diske gitmesin diye atlanır
    echo "uyarı: mount noktası /Volumes/Riflo değil ($MNT) — açık eski imaj var, kozmetik atlanıyor"
    COSMETIC_OK=0
fi

# Finder pencere kozmetiği — en iyi çaba: TCC otomasyon izni ilk seferde sorabilir,
# osascript takılırsa watchdog keser ve sade dmg'ye düşülür (release'i asla bloklamaz)
if [ "$COSMETIC_OK" = 1 ]; then
osascript >/dev/null 2>&1 <<'APPLESCRIPT' &
tell application "Finder"
    tell disk "Riflo"
        open
        delay 1
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set bounds of container window to {100, 100, 640, 420}
        set theViewOptions to icon view options of container window
        set arrangement of theViewOptions to not arranged
        set icon size of theViewOptions to 96
        set position of item "Riflo.app" of container window to {130, 150}
        set position of item "Applications" of container window to {390, 150}
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
OSA_PID=$!
for _ in $(seq 1 25); do kill -0 "$OSA_PID" 2>/dev/null || break; sleep 1; done
if kill -0 "$OSA_PID" 2>/dev/null; then
    kill "$OSA_PID" 2>/dev/null
    echo "dmg kozmetiği zaman aşımı (Finder otomasyon izni?) — sade dmg ile devam"
fi
wait "$OSA_PID" 2>/dev/null || true
sync
fi

# Finder/indexer artıkları final imaja girmesin (dmg mount'ları noowners — kullanıcı silebilir)
rm -rf "$MNT/.fseventsd" "$MNT/.Trashes" "$MNT/.Spotlight-V100" 2>/dev/null || true

hdiutil detach "$MNT" >/dev/null 2>&1 || { sleep 2; hdiutil detach "$MNT" -force >/dev/null; }
MNT=""
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
[ -f "$DMG" ] || fail "dmg üretilemedi"
echo "dmg: $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"

# --- 6) DMG imza ---------------------------------------------------------------
step "6/8 DMG imzası"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
codesign --verify --verbose=1 "$DMG" 2>&1 | sed 's/^/  /'

# --- 7) DMG notarization + staple ------------------------------------------------
if [ "$NOTARIZE" = 1 ]; then
    step "7/8 DMG notarization"
    submit_and_wait "$DMG"
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG" 2>&1 | sed 's/^/  /'
else
    step "7/8 DMG notarization — ATLANDI (--no-notarize)"
fi

# --- 8) final doğrulama ----------------------------------------------------------
step "8/8 doğrulama"
if [ "$NOTARIZE" = 1 ]; then
    # staple'lı + notarize app: Gatekeeper kabul etmeli
    spctl --assess --type execute --verbose=4 "$APP_DIR" >"$WORK/spctl.out" 2>&1 || true
    cat "$WORK/spctl.out" | sed 's/^/  /'
    if grep -q accepted "$WORK/spctl.out"; then
        echo "spctl: accepted — $(grep source= "$WORK/spctl.out" | head -1 | tr -d ' ')"
    else
        fail "spctl reddetti — staple/notarize zincirinde sorun var"
    fi
else
    # notarize'sız Developer ID: spctl "Unnotarized" reddi BEKLENEN durumdur, imza geçerliliği ayrıca gösterilir
    spctl --assess --type execute --verbose=4 "$APP_DIR" 2>&1 | sed 's/^/  /' || true
    echo "  (notarize edilmemiş imzada yukarıdaki red beklenen durumdur — full çalıştırmada accepted olmalı)"
fi

cat <<EOF

TAMAM — artefaktlar:
  app: $APP_DIR
  dmg: $DMG
  sürüm: $VERSION ($BUILD_NUMBER), notarization: $([ "$NOTARIZE" = 1 ] && echo "evet" || echo "HAYIR (--no-notarize)")
EOF
