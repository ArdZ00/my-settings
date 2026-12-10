#!/bin/bash
# Kullanım:
#   ./build.sh           -> "build/My Settings.app" oluşturur
#   ./build.sh install   -> derler, ~/Applications'a kurar ve başlatır
set -euo pipefail
cd "$(dirname "$0")"

APP="My Settings"
EXEC=MySettings
BUNDLE_ID=local.mysettings

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

OUT="build/$APP.app"
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN_DIR/$EXEC" "$OUT/Contents/MacOS/$EXEC"
cp Resources/Info.plist "$OUT/Contents/Info.plist"
# NashiCore'un kaynak paketi (dil dosyaları) ve motorun Bundle.main'de aradığı yardımcılar
for bundle in "$BIN_DIR"/*.bundle; do ditto "$bundle" "$OUT/Contents/Resources/$(basename "$bundle")"; done
cp Resources/Nashi/*.js "$OUT/Contents/Resources/"
mkdir -p "$OUT/Contents/Resources/licenses"
cp Resources/Nashi/Nashi-LICENSE.txt Resources/Nashi/THIRD-PARTY-NOTICES.txt "$OUT/Contents/Resources/licenses/"
ditto Resources/Sounds "$OUT/Contents/Resources/Sounds"
# PDFium (BSD-3/Apache-2.0): PDF Merkezi'nin içerik motoru
mkdir -p "$OUT/Contents/Frameworks" "$OUT/Contents/Resources/licenses/PDFium"
cp Vendor/PDFium/lib/libpdfium.dylib "$OUT/Contents/Frameworks/"
cp Vendor/PDFium/LICENSE "$OUT/Contents/Resources/licenses/PDFium/LICENSE"
cp Vendor/PDFium/licenses/* "$OUT/Contents/Resources/licenses/PDFium/"
# Görsel dönüşümlerinde meta verileri korumak için (Nashi.app'ten alındı, kendi lisansıyla)
ditto Resources/Tools/ExifTool "$OUT/Contents/Resources/Tools/ExifTool"
# Derleme klasörüne işaret eden yerel rpath'i kaldır (yalnızca test/geliştirme için gerekli).
# (Klasör adındaki Türkçe harflerin Unicode biçimi farklı olabileceği için yol ikili dosyadan okunur.)
otool -l "$OUT/Contents/MacOS/$EXEC" | awk '/LC_RPATH/{r=1} r&&/ path /{sub(/^ *path /,""); sub(/ \(offset.*$/,""); print; r=0}' \
    | grep "Vendor/PDFium/lib" | while IFS= read -r rp; do
        install_name_tool -delete_rpath "$rp" "$OUT/Contents/MacOS/$EXEC"
    done
codesign --force --deep --sign - "$OUT"
echo "Oluşturuldu: $OUT"

if [[ "${1:-}" == "install" ]]; then
    DEST="$HOME/Applications/$APP.app"
    pkill -x "$EXEC" 2>/dev/null || true
    # Eski adla (ScrollSplit) kurulmuş sürümü kaldır.
    if [[ -d "$HOME/Applications/ScrollSplit.app" ]]; then
        pkill -x ScrollSplit 2>/dev/null || true
        tccutil reset Accessibility local.scrollsplit >/dev/null 2>&1 || true
        rm -rf "$HOME/Applications/ScrollSplit.app"
        echo "Eski ScrollSplit.app kaldırıldı."
    fi
    if [[ -d "$DEST" ]]; then
        # Ad-hoc imza her derlemede değişir; eski Erişilebilirlik kaydı geçersiz
        # kalacağı için sıfırlanır, izin yeniden verilmelidir.
        tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
        rm -rf "$DEST"
    fi
    mkdir -p "$HOME/Applications"
    ditto "$OUT" "$DEST"
    open "$DEST"
    echo "Kuruldu ve başlatıldı: $DEST"
fi
