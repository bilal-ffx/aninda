#!/bin/bash
# Anında — derleme ve kurulum betiği
set -e
cd "$(dirname "$0")"
ARCH=$(uname -m)
APP="build/Anında.app"
echo "▶ Premiere eklentisi kuruluyor…"
EXT="$HOME/Library/Application Support/Adobe/CEP/extensions/com.xbearmedia.aninda.relink"
mkdir -p "$(dirname "$EXT")"
rm -rf "$EXT"
ditto PremierePanel "$EXT"
for v in 9 10 11 12 13 14 15; do defaults write com.adobe.CSXS.$v PlayerDebugMode 1; done
echo "▶ Derleniyor ($ARCH)…"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target "$ARCH-apple-macos12.0" \
  -framework AppKit -framework Quartz -framework Carbon -framework CoreServices -framework NetFS \
  -framework UniformTypeIdentifiers \
  Sources/*.swift -o "$APP/Contents/MacOS/Aninda" 2>&1 | tee derleme.log
if [ "${PIPESTATUS[0]}" -ne 0 ]; then
  echo "❌ Derleme hatası. Ayrıntılar 'derleme.log' dosyasında."
  exit 1
fi
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --deep -s - "$APP" >/dev/null 2>&1 || true
echo "▶ Uygulamalar klasörüne kopyalanıyor…"
pkill -x Aninda 2>/dev/null || true
sleep 0.5
if [ -w /Applications ]; then DEST="/Applications"; else DEST="$HOME/Applications"; mkdir -p "$DEST"; fi
rm -rf "$DEST/Anında.app"
ditto "$APP" "$DEST/Anında.app"
echo "✅ Hazır: $DEST/Anında.app"
open "$DEST/Anında.app"
