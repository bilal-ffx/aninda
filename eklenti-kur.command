#!/bin/bash
# Anında Relink — yalnızca eklentiyi kurar/günceller (Premiere Pro + After Effects).
# Anında uygulamasını yeniden derlemez; Tam Disk Erişimi izni etkilenmez.
cd "$(dirname "$0")"
EXT="$HOME/Library/Application Support/Adobe/CEP/extensions/com.xbearmedia.aninda.relink"
mkdir -p "$(dirname "$EXT")"
rm -rf "$EXT"
ditto PremierePanel "$EXT"
for v in 9 10 11 12 13 14 15; do defaults write com.adobe.CSXS.$v PlayerDebugMode 1; done
echo ""
echo "✅ Anında Relink güncellendi."
echo "   Premiere Pro ve/veya After Effects'i kapatıp yeniden açın:"
echo "   Pencere › Uzantılar › Anında Relink"
echo ""
read -n1 -r -p "Kapatmak için bir tuşa basın…"
